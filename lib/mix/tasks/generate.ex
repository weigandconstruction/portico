defmodule Mix.Tasks.Portico.Generate do
  @shortdoc "Generate APIs from an OpenAPI spec"
  @moduledoc """
  Generate APIs from an OpenAPI spec.

  ## Options

    * `--config` - Path to a Portico config file (when used, no other options are allowed)
    * `--module` - The name of the API client module (required when not using --config)
    * `--spec` - The URL or file path to the OpenAPI specification (required when not using --config)
    * `--tag` - Generate APIs only for operations with this specific tag
    * `--force` - Overwrite changed files without asking
    * `--quiet` - Don't print each file as it's written

  Files that come out identical are left alone without asking, so `--force`
  only matters for files whose contents changed.

  ## Examples

      # Generate using a config file
      mix portico.generate --config portico.config.json

      # Generate all APIs without config
      mix portico.generate --module MyAPI --spec https://api.example.com/openapi.json

      # Generate APIs only for operations tagged with "users"
      mix portico.generate --module MyAPI --spec spec.json --tag users

      # Regenerate from a config, overwriting changed files without prompts
      mix portico.generate --config portico.config.json --force --quiet

  ## Config File Format

  When using --config, the file should contain:

      {
        "spec_info": {
          "source": "https://api.example.com/openapi.json",
          "title": "My API",
          "module": "MyAPI"
        },
        "tags": ["users", "posts", "comments"]
      }

  The config file provides the module name and spec source, so --module and --spec
  options are not allowed when using --config.

  """

  use Mix.Task
  import Mix.Generator

  @impl Mix.Task
  def run(args) do
    # Start dependencies required for HTTP requests. app.start skips Portico
    # and its dependencies when a project lists it with `runtime: false`.
    Mix.Task.run("app.start")

    case Application.ensure_all_started(:portico) do
      {:ok, _} -> :ok
      {:error, {app, reason}} -> Mix.raise("Could not start #{app}: #{inspect(reason)}")
    end

    {opts, _, _} =
      OptionParser.parse(args,
        switches: [
          module: :string,
          spec: :string,
          tag: :string,
          config: :string,
          force: :boolean,
          quiet: :boolean
        ]
      )

    # Process options based on whether config is provided
    opts = process_options(opts)
    generate(opts)
  end

  defp process_options(opts) do
    if opts[:config] do
      # When using config, validate no other options are provided
      validate_config_usage(opts)

      # Load config and extract module/spec info
      config = load_full_config(opts[:config])
      validate_module_name!(config["spec_info"]["module"], "spec_info.module in #{opts[:config]}")

      if warning = Portico.Helpers.base_url_warning(config["base_url"]) do
        Mix.shell().error(warning)
      end

      opts
      |> Keyword.put(:module, config["spec_info"]["module"])
      |> Keyword.put(:spec, config["spec_info"]["source"])
      |> Keyword.put(:name, Macro.underscore(config["spec_info"]["module"]))
      |> Keyword.put(:tags, config["tags"])
      |> Keyword.put(:base_url, config["base_url"])
    else
      # Traditional usage - require module and spec
      opts[:module] || raise "You must provide a name for the API client using --module"
      opts[:spec] || raise "You must provide a spec using --spec"
      validate_module_name!(opts[:module], "--module")

      Keyword.put(opts, :name, Macro.underscore(opts[:module]))
    end
  end

  # The name goes into generated code and the output path, so anything but a
  # plain alias could inject code or write outside lib/
  defp validate_module_name!(module, source) do
    unless is_binary(module) and module =~ ~r/\A[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*\z/ do
      Mix.raise(
        "#{source} must be an Elixir module name like MyAPI or MyApp.API, got: #{inspect(module)}"
      )
    end
  end

  defp validate_config_usage(opts) do
    invalid_opts = []

    invalid_opts = if opts[:module], do: ["--module" | invalid_opts], else: invalid_opts
    invalid_opts = if opts[:spec], do: ["--spec" | invalid_opts], else: invalid_opts
    invalid_opts = if opts[:tag], do: ["--tag" | invalid_opts], else: invalid_opts

    unless Enum.empty?(invalid_opts) do
      raise "When using --config, the following options are not allowed: #{Enum.join(invalid_opts, ", ")}"
    end
  end

  defp generate(opts) do
    spec = Portico.parse!(opts[:spec])

    # Parse tag filters from CLI options or config file
    tag_filters = parse_tag_filters(opts)

    # Generation details only go into the client, so regenerating an unchanged
    # spec doesn't touch every API module
    client_opts =
      opts
      |> Keyword.put(:spec_info, spec.info || %{})
      |> Keyword.put(:spec_sha256, spec.sha256)
      |> Keyword.put(:portico_ref, portico_ref())
      |> Keyword.put(:generated_on, Date.to_iso8601(Date.utc_today()))

    create_directory("lib/#{opts[:name]}", generator_opts(opts))
    copy_client(client_opts)
    generate_api_modules(spec, opts, tag_filters)
  end

  # Commit of the Portico checkout running the task, or the app version when
  # Portico isn't a git dependency (e.g. running inside Portico itself)
  defp portico_ref do
    path = Mix.Project.deps_paths()[:portico]

    with true <- is_binary(path) and File.dir?(Path.join(path, ".git")),
         git when is_binary(git) <- System.find_executable("git"),
         {sha, 0} <- System.cmd(git, ["rev-parse", "--short", "HEAD"], cd: path) do
      String.trim(sha)
    else
      _ -> to_string(Application.spec(:portico, :vsn))
    end
  end

  defp copy_client(opts) do
    source_path = Path.join(:code.priv_dir(:portico), "templates/client.ex.eex")

    if File.exists?(source_path) do
      # Ensure base_url is always present in opts (even if nil)
      opts = Keyword.put_new(opts, :base_url, nil)

      write_template(source_path, "lib/#{opts[:name]}/client.ex", opts)
    end
  end

  defp generate_api_modules(spec, opts, tag_filters) do
    # Group operations by tags
    grouped_operations = Portico.Helpers.group_operations_by_tag(spec.paths)
    # Named from the whole spec, so generating only some tags writes the same files
    module_files = module_files(Map.keys(grouped_operations))

    # Filter operations by tags if filters are provided
    filtered_operations =
      if tag_filters do
        warn_about_missing_tags(grouped_operations, tag_filters)
        filter_operations_by_tags(grouped_operations, tag_filters)
      else
        grouped_operations
      end

    filtered_operations
    |> Enum.group_by(fn {tag, _} -> Map.fetch!(module_files, tag) end)
    |> Enum.sort()
    |> Enum.each(fn {{filename, module_name}, tag_groups} ->
      generate_api_module(filename, module_name, tag_groups, opts)
    end)
  end

  # Tags that only differ by case or punctuation map to the same file, so
  # their operations go into one module instead of overwriting each other
  defp generate_api_module(filename, module_name, tag_groups, opts) do
    tags = tag_groups |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    report_renamed(tags, module_name)

    if length(tags) > 1 do
      Mix.shell().info(
        "Merging tags #{Enum.map_join(tags, ", ", &inspect/1)} into #{module_name}"
      )
    end

    path_operations =
      tag_groups
      |> Enum.sort()
      |> Enum.flat_map(&elem(&1, 1))
      |> Enum.uniq_by(fn {path, operation} -> {path.path, operation.method} end)

    opts =
      opts
      |> Keyword.put(:local_module, module_name)
      |> Keyword.put(:tag, Enum.join(tags, ", "))
      |> Keyword.put(:path_operations, path_operations)

    source_path = Path.join(:code.priv_dir(:portico), "templates/api.ex.eex")

    if File.exists?(source_path) do
      write_template(source_path, "lib/#{opts[:name]}/api/#{filename}.ex", opts)
    end
  end

  # {filename, module name} for a tag, or for a path when operations have no tags
  defp module_file("/" <> _ = path) do
    filename =
      case Portico.Helpers.friendly_name(path) do
        "" -> "root"
        name -> name
      end

    {filename, Portico.Helpers.module_name(path)}
  end

  defp module_file(tag) do
    {Portico.Helpers.tag_to_filename(tag), Portico.Helpers.tag_to_module_name(tag)}
  end

  # {filename, module name} for each tag (or untagged path). <Module>.Client is
  # the generated client, and an alias has to be ASCII and start with a letter,
  # so a tag whose module name is Client or isn't an alias gets a module and
  # file name nothing else uses: ClientApi, or one derived from the tag, so
  # different tags don't end up in one module. Names are handed out in sorted
  # order, so they don't depend on map order.
  defp module_files(keys) do
    {usable, unusable} =
      keys
      |> Enum.map(&{&1, module_file(&1)})
      |> Enum.split_with(fn {_, {_, module}} -> usable_module?(module) end)

    taken = MapSet.new(Enum.flat_map(usable, fn {_, {file, module}} -> [file, module] end))

    {renamed, _taken} =
      unusable
      |> Enum.group_by(
        fn
          {_, {_, "Client"}} -> {"ClientApi", :client}
          {key, _} -> {fallback_module_name(key), key}
        end,
        &elem(&1, 0)
      )
      |> Enum.sort()
      |> Enum.flat_map_reduce(taken, fn {{name, _}, keys}, taken ->
        module = free_module_name(name, taken)
        file = Macro.underscore(module)
        {Enum.map(keys, &{&1, {file, module}}), taken |> MapSet.put(file) |> MapSet.put(module)}
      end)

    Map.new(usable ++ renamed)
  end

  defp report_renamed([tag | _] = tags, module_name) do
    reason =
      case module_file(tag) do
        {_, ^module_name} -> nil
        {_, "Client"} -> "would clash with the generated Client module"
        _ -> "can't be used as a module name"
      end

    if reason do
      Mix.shell().info(
        "#{Enum.map_join(tags, ", ", &inspect/1)} #{reason}, so it's generated as #{module_name}"
      )
    end
  end

  defp usable_module?(module), do: module != "Client" and module =~ ~r/\A[A-Z][A-Za-z0-9_]*\z/

  defp fallback_module_name("/" <> _ = path), do: "Path" <> short_hash(path)
  defp fallback_module_name(tag), do: "Tag" <> short_hash(tag)

  defp short_hash(text),
    do: Base.encode16(<<:erlang.phash2(text, 4_294_967_296)::32>>, case: :lower)

  defp free_module_name(name, taken, n \\ 1) do
    candidate = if n == 1, do: name, else: "#{name}#{n}"

    if MapSet.member?(taken, candidate) or MapSet.member?(taken, Macro.underscore(candidate)),
      do: free_module_name(name, taken, n + 1),
      else: candidate
  end

  defp generator_opts(opts), do: [force: opts[:force] == true, quiet: opts[:quiet] == true]

  # Formats before handing off to create_file, which compares what it's given
  # against the file on disk. With copy_template's format_elixir option it
  # compared unformatted output, so unchanged files always prompted, and
  # format_elixir doesn't exist before Elixir 1.18.
  #
  # create_file skips that comparison when forced, so only force files whose
  # contents changed; identical files are then left untouched.
  defp write_template(source, target, opts) do
    contents = source |> EEx.eval_file(assigns: opts) |> Code.format_string!()
    contents = IO.iodata_to_binary([contents, ?\n])
    force = opts[:force] == true and File.read(target) != {:ok, contents}
    create_file(target, contents, Keyword.put(generator_opts(opts), :force, force))
  end

  defp parse_tag_filters(opts) do
    cond do
      # Single tag from CLI
      opts[:tag] ->
        [opts[:tag]]

      # Tags from processed config
      opts[:tags] ->
        opts[:tags]

      # No filters
      true ->
        nil
    end
  end

  defp load_full_config(config_path) do
    case File.read(config_path) do
      {:ok, content} ->
        case Jason.decode(content) do
          {:ok, config} ->
            validate_config_structure(config)
            config

          {:error, reason} ->
            raise "Failed to parse config file as JSON: #{inspect(reason)}"
        end

      {:error, reason} ->
        raise "Failed to read config file: #{inspect(reason)}"
    end
  end

  defp validate_config_structure(config) do
    unless Map.has_key?(config, "spec_info") do
      raise "Config file must contain a 'spec_info' field"
    end

    spec_info = config["spec_info"]

    unless is_map(spec_info) and Map.has_key?(spec_info, "source") and
             Map.has_key?(spec_info, "module") do
      raise "Config 'spec_info' must contain 'source' and 'module' fields"
    end

    unless Map.has_key?(config, "tags") and is_list(config["tags"]) do
      raise "Config file must contain a 'tags' field with a list of tag names"
    end
  end

  # Upstream specs rename tags, and a renamed tag silently generated nothing
  defp warn_about_missing_tags(grouped_operations, tag_filters) do
    case Enum.reject(tag_filters, &Map.has_key?(grouped_operations, &1)) do
      [] ->
        :ok

      missing ->
        Mix.shell().error(
          "These tags aren't in the spec, so nothing was generated for them:\n" <>
            Enum.map_join(missing, "\n", &"  * #{&1}")
        )
    end
  end

  defp filter_operations_by_tags(grouped_operations, tag_filters) do
    Enum.filter(grouped_operations, fn {tag, _path_operations} ->
      # Include if tag is in the filter list, or if it's a path fallback and no matching tags exist
      tag in tag_filters or
        (String.starts_with?(tag, "/") and
           no_matching_tags_exist?(grouped_operations, tag_filters))
    end)
  end

  defp no_matching_tags_exist?(grouped_operations, tag_filters) do
    tag_keys = Map.keys(grouped_operations) |> Enum.reject(&String.starts_with?(&1, "/"))
    Enum.empty?(Enum.filter(tag_keys, &(&1 in tag_filters)))
  end
end
