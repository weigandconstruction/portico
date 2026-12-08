defmodule Portico.Helpers do
  @moduledoc """
  A collection of helper functions for working with paths and operations in Portico.
  """

  alias Portico.Spec.{Operation, Parameter, Path}

  @doc """
  Converts a path string into a more human-readable format by replacing
  certain characters with underscores and removing braces. This is useful for
  generating friendly names for paths that can be used in filename creation.

  ## Example:

      iex> Portico.Helpers.friendly_name("/rest/v1.0/bim_files/{id}")
      "rest_v1_0_bim_files_id"

  """
  @spec friendly_name(String.t()) :: String.t()
  def friendly_name(path) when is_binary(path) do
    path
    |> Macro.underscore()
    |> String.replace(~r/[{}]/, "")
    |> String.replace(~r/[()='"",\[\]]/, "")
    |> String.replace(~r/\//, "_")
    |> String.replace(~r/[-:]/, "_")
    |> String.replace("$", "")
    |> String.replace(~r/[^\p{L}\p{N}_]+/u, "_")
    |> String.trim_leading("_")
    |> String.trim_trailing("_")
  end

  @doc """
  Converts a path string into a module name by transforming it into CamelCase.
  This is useful for generating module names from paths, ensuring that the
  resulting name is valid in Elixir. The root path becomes `Root`, and a
  leading digit gets an `N` prefix.

  ## Example:

      iex> Portico.Helpers.module_name("/rest/v1.0/bim_files/{id}")
      "RestV10BimFilesId"

      iex> Portico.Helpers.module_name("/")
      "Root"

      iex> Portico.Helpers.module_name("/2fa/setup")
      "N2faSetup"

  """
  @spec module_name(String.t()) :: String.t()
  def module_name(path) do
    case path |> friendly_name() |> Macro.camelize() do
      "" -> "Root"
      <<digit, _::binary>> = name when digit in ?0..?9 -> "N" <> name
      name -> name
    end
  end

  @doc """
  Converts a module name to a string suitable for Application.get_env/3.
  Handles dotted module names by converting to snake_case with underscores.

  ## Examples:

      iex> Portico.Helpers.module_to_config_key("Example.Procore")
      "example_procore"

      iex> Portico.Helpers.module_to_config_key("MyAPI")
      "my_api"

  """
  @spec module_to_config_key(String.t()) :: String.t()
  def module_to_config_key(module_name) when is_binary(module_name) do
    module_name
    |> Macro.underscore()
    |> String.replace("/", "_")
  end

  @doc """
  A warning for a base URL that a generated client shouldn't default to, or
  nil when it's an absolute `https://` URL. Local and test servers are fine to
  use, so this is a warning and not an error.

  ## Examples:

      iex> Portico.Helpers.base_url_warning("https://api.example.com/v1")
      nil

      iex> Portico.Helpers.base_url_warning("http://api.example.com") =~ "clear text"
      true

      iex> Portico.Helpers.base_url_warning("http://alice:secret@api.example.com") =~ "secret"
      false

  """
  @spec base_url_warning(String.t() | nil) :: String.t() | nil
  def base_url_warning(url) when is_binary(url) do
    uri = URI.parse(url)

    problem =
      cond do
        String.contains?(url, "{") ->
          "has server variables that aren't filled in, so it can't be used as is"

        uri.scheme == "http" ->
          "uses http://, so requests and their credentials are sent in clear text"

        uri.scheme != "https" or uri.host in [nil, ""] ->
          "isn't an absolute https:// URL, so it can't be used as is"

        true ->
          nil
      end

    # Userinfo is a credential, and this goes to the terminal and CI logs
    shown = if uri.userinfo, do: URI.to_string(%{uri | userinfo: "***"}), else: url

    if problem do
      "The default base URL #{inspect(shown)} #{problem}. " <>
        "Pass base_url: to Client.new/1 to use a different one."
    end
  end

  def base_url_warning(_url), do: nil

  @doc """
  Converts a tag string into a module name by transforming it into CamelCase.
  Handles hierarchical tags (separated by / or -) and creates a valid Elixir module name.
  Removes special characters that are not valid in module names.
  Prefixes with "N" if the result would start with a number.

  ## Examples:

      iex> Portico.Helpers.tag_to_module_name("Core/Workflows/workflow-tools")
      "CoreWorkflowsWorkflowTools"

      iex> Portico.Helpers.tag_to_module_name("user-management")
      "UserManagement"

      iex> Portico.Helpers.tag_to_module_name("Quality & Safety/punch-list")
      "QualitySafetyPunchList"

      iex> Portico.Helpers.tag_to_module_name("1-Click Applications")
      "N1ClickApplications"

  """
  @spec tag_to_module_name(String.t()) :: String.t()
  def tag_to_module_name(tag) when is_binary(tag) do
    module_name =
      tag
      |> String.replace(~r/[\/\-_&\s]+/, " ")
      |> String.replace(".", " ")
      |> String.replace(~r/[^a-zA-Z0-9\s]/, "")
      |> String.split()
      |> Enum.map(&Macro.camelize/1)
      |> Enum.join()

    # If the module name starts with a number, prefix it with "N"
    if Regex.match?(~r/^\d/, module_name) do
      "N" <> module_name
    else
      module_name
    end
  end

  @doc """
  Converts a tag string into a friendly filename by transforming it into snake_case.
  Similar to tag_to_module_name but for file naming.
  Removes special characters that are not valid in filenames.
  Prefixes with "n" if the result would start with a number.

  ## Examples:

      iex> Portico.Helpers.tag_to_filename("Core/Workflows/workflow-tools")
      "core_workflows_workflow_tools"

      iex> Portico.Helpers.tag_to_filename("Quality & Safety/punch-list")
      "quality_safety_punch_list"

      iex> Portico.Helpers.tag_to_filename("1-Click Applications")
      "n1_click_applications"

  """
  @spec tag_to_filename(String.t()) :: String.t()
  def tag_to_filename(tag) when is_binary(tag) do
    filename =
      tag
      # First handle camelCase by inserting underscores before capital letters
      |> String.replace(~r/([a-z])([A-Z])/, "\\1_\\2")
      # Also handle number followed by capital letter (e.g., "oauth2Permission")
      |> String.replace(~r/(\d)([A-Z])/, "\\1_\\2")
      # Replace dots, slashes, dashes, and other separators with underscores
      |> String.replace(~r/[\.\/\-_&\s]+/, "_")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_]/, "")
      |> String.replace(~r/_+/, "_")
      |> String.trim_leading("_")
      |> String.trim_trailing("_")

    # If the filename starts with a number, prefix it with "n"
    if Regex.match?(~r/^\d/, filename) do
      "n" <> filename
    else
      filename
    end
  end

  @doc """
  Interpolates path parameters in a string to use Elixir's string interpolation syntax.
  This is useful for generating function names or paths that include dynamic segments.

  ## Example:

      iex> Portico.Helpers.interpolated_path("/rest/v1.0/bim_files/{id}")
      "/rest/v1.0/bim_files/\\\#{id}"

  """
  @spec interpolated_path(String.t()) :: String.t()
  def interpolated_path(path) when is_binary(path) do
    path
    |> String.replace(~r/\{(\w+)\}/, "\#{\\g{1}}")
  end

  @doc """
  Interpolates path parameters in a string using the internal parameter names.
  This ensures that the generated URLs use the snake_case parameter names from the function.

  ## Example:

      iex> path = "/assets/{assetId}/history-services/{historyServiceId}"
      iex> params = [
      ...>   %Portico.Spec.Parameter{name: "assetId", internal_name: "asset_id", in: "path"},
      ...>   %Portico.Spec.Parameter{name: "historyServiceId", internal_name: "history_service_id", in: "path"}
      ...> ]
      iex> Portico.Helpers.interpolated_path_with_params(path, params)
      "/assets/\\\#{asset_id}/history-services/\\\#{history_service_id}"

  """
  @spec interpolated_path_with_params(String.t(), [Parameter.t()]) :: String.t()
  def interpolated_path_with_params(path, parameters)
      when is_binary(path) and is_list(parameters) do
    interpolate_path(path, parameters, & &1)
  end

  @doc """
  The URL path for a generated request. Like `interpolated_path_with_params/2`,
  but each value goes through the generated client's `encode_path/1` so it
  stays one path segment.

  ## Example:

      iex> params = [%Portico.Spec.Parameter{name: "userId", internal_name: "user_id", in: "path"}]
      iex> Portico.Helpers.request_path("/users/{userId}", params)
      "/users/\\\#{encode_path(user_id)}"

  """
  @spec request_path(String.t(), [Parameter.t()]) :: String.t()
  def request_path(path, parameters) when is_binary(path) and is_list(parameters) do
    interpolate_path(path, parameters, &"encode_path(#{&1})")
  end

  @doc """
  Whether any generated request in a module interpolates a path parameter,
  meaning the module needs `encode_path/1`.
  """
  @spec uses_path_parameters?([{Path.t(), Operation.t()}]) :: boolean()
  def uses_path_parameters?(path_operations) do
    Enum.any?(path_operations, fn {path, operation} ->
      path
      |> function_parameters(operation)
      |> Enum.any?(&(&1.in == "path" and String.contains?(path.path, "{#{&1.name}}")))
    end)
  end

  @doc """
  Whether a query parameter's list value is sent comma-separated
  (`ids=1,2`) instead of repeated (`ids=1&ids=2`).
  """
  @spec comma_separated?(Parameter.t()) :: boolean()
  def comma_separated?(%Parameter{} = param) do
    match?(%{"type" => "array"}, param.schema) and param.style in [nil, "form"] and
      not param.explode
  end

  # One pass over the spec's path that escapes the text between placeholders,
  # so a name with " or \ in it still matches and a later name can't match an
  # interpolation that's already been put in. The first parameter with a name
  # wins, and of placeholders starting at the same place, the longest.
  defp interpolate_path(path, parameters, wrap) do
    interpolations =
      parameters
      |> Enum.filter(&(&1.in == "path"))
      |> Enum.reverse()
      |> Map.new(&{"{#{&1.name}}", "\#{#{wrap.(&1.internal_name)}}"})

    matches =
      if interpolations == %{}, do: [], else: :binary.matches(path, Map.keys(interpolations))

    {parts, from} =
      Enum.map_reduce(matches, 0, fn {start, length}, from ->
        text = binary_part(path, from, start - from)
        {[escape_string(text), interpolations[binary_part(path, start, length)]], start + length}
      end)

    IO.iodata_to_binary([parts, escape_string(binary_part(path, from, byte_size(path) - from))])
  end

  @doc """
  Escapes spec text for use inside a generated `\"""` heredoc, such as a `@doc`,
  so it isn't interpolated and can't end the heredoc early.
  """
  @spec escape_doc(String.t() | nil) :: String.t()
  def escape_doc(nil), do: ""

  def escape_doc(text) when is_binary(text) do
    text
    |> escape_backslashes_and_interpolation()
    |> String.replace(~s("""), ~s(\\"""))
  end

  # Escapes spec text for use inside a generated double-quoted string literal
  defp escape_string(text) do
    text
    |> escape_backslashes_and_interpolation()
    |> String.replace(~s("), ~s(\\"))
  end

  defp escape_backslashes_and_interpolation(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("\#{", "\\\#{")
  end

  @doc """
  Returns all unique parameters for a given path and operation combination.
  Combines path-level and operation-level parameters. An operation-level
  parameter with the same name and location replaces the path-level one (as
  OpenAPI specifies) but keeps its position, and anything left with a
  duplicate internal_name is dropped. A required parameter named like one of
  the generated function's own arguments (`client`, `body`, `opts`) gets a
  `_` suffix on its internal_name.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: [%Portico.Spec.Parameter{name: "company_id", internal_name: "company_id", in: "path", required: true, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}]}
      iex> operation = %Portico.Spec.Operation{parameters: [%Portico.Spec.Parameter{name: "limit", internal_name: "limit", in: "query", required: false, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}], method: "get", responses: %{}, security: %{}, tags: [], request_body: nil}
      iex> Portico.Helpers.function_parameters(path, operation) |> length()
      2

  """
  @spec function_parameters(Path.t(), Operation.t()) :: [Parameter.t()]
  def function_parameters(%Path{} = path, %Operation{} = operation) do
    overrides = Map.new(operation.parameters, &{{&1.name, &1.in}, &1})

    path.parameters
    |> Enum.map(&Map.get(overrides, {&1.name, &1.in}, &1))
    |> Kernel.++(operation.parameters)
    |> Enum.uniq_by(& &1.internal_name)
    |> rename_argument_clashes(operation)
  end

  # Required parameters are positional arguments next to client, body, and
  # opts. Optional ones are read from opts by name, so they can't clash.
  defp rename_argument_clashes(params, operation) do
    arguments =
      ["client"] ++
        if(has_request_body?(operation), do: ["body"], else: []) ++
        if(Enum.any?(params, &(not &1.required)), do: ["opts"], else: [])

    taken = MapSet.new(arguments ++ Enum.map(params, & &1.internal_name))

    Enum.map(params, fn param ->
      if param.required and param.internal_name in arguments do
        %{param | internal_name: free_argument_name(param.internal_name <> "_", taken)}
      else
        param
      end
    end)
  end

  defp free_argument_name(name, taken) do
    if MapSet.member?(taken, name), do: free_argument_name(name <> "_", taken), else: name
  end

  @doc """
  Returns only the query parameters from a path and operation combination.
  Filters the combined parameters to only include those with `in: "query"`.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: [%Portico.Spec.Parameter{name: "company_id", internal_name: "company_id", in: "path", required: true, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}]}
      iex> operation = %Portico.Spec.Operation{parameters: [%Portico.Spec.Parameter{name: "limit", internal_name: "limit", in: "query", required: false, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}], method: "get", responses: %{}, security: %{}, tags: [], request_body: nil}
      iex> Portico.Helpers.query_parameters(path, operation) |> length()
      1

  """
  @spec query_parameters(Path.t(), Operation.t()) :: [Parameter.t()]
  def query_parameters(%Path{} = path, %Operation{} = operation) do
    function_parameters(path, operation)
    |> Enum.filter(&(&1.in == "query"))
  end

  @doc """
  Returns only the header parameters from a path and operation combination.
  Filters the combined parameters to only include those with `in: "header"`.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: [%Portico.Spec.Parameter{name: "Authorization", internal_name: "authorization", in: "header", required: true, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}]}
      iex> operation = %Portico.Spec.Operation{parameters: [%Portico.Spec.Parameter{name: "limit", internal_name: "limit", in: "query", required: false, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}], method: "get", responses: %{}, security: %{}, tags: [], request_body: nil}
      iex> Portico.Helpers.header_parameters(path, operation) |> length()
      1

  """
  @spec header_parameters(Path.t(), Operation.t()) :: [Parameter.t()]
  def header_parameters(%Path{} = path, %Operation{} = operation) do
    function_parameters(path, operation)
    |> Enum.filter(&(&1.in == "header"))
  end

  @doc """
  Returns only the required parameters from a path and operation combination.
  Filters the combined parameters to only include those with `required: true`.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: [%Portico.Spec.Parameter{name: "company_id", internal_name: "company_id", in: "path", required: true, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}]}
      iex> operation = %Portico.Spec.Operation{parameters: [%Portico.Spec.Parameter{name: "limit", internal_name: "limit", in: "query", required: false, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}], method: "get", responses: %{}, security: %{}, tags: [], request_body: nil}
      iex> Portico.Helpers.required_parameters(path, operation) |> length()
      1

  """
  @spec required_parameters(Path.t(), Operation.t()) :: [Parameter.t()]
  def required_parameters(%Path{} = path, %Operation{} = operation) do
    function_parameters(path, operation)
    |> Enum.filter(& &1.required)
  end

  @doc """
  Returns only the optional parameters from a path and operation combination.
  Filters the combined parameters to only include those with `required: false`.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: [%Portico.Spec.Parameter{name: "company_id", internal_name: "company_id", in: "path", required: true, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}]}
      iex> operation = %Portico.Spec.Operation{parameters: [%Portico.Spec.Parameter{name: "limit", internal_name: "limit", in: "query", required: false, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: []}], method: "get", responses: %{}, security: %{}, tags: [], request_body: nil}
      iex> Portico.Helpers.optional_parameters(path, operation) |> length()
      1

  """
  @spec optional_parameters(Path.t(), Operation.t()) :: [Parameter.t()]
  def optional_parameters(%Path{} = path, %Operation{} = operation) do
    function_parameters(path, operation)
    |> Enum.filter(&(not &1.required))
  end

  @doc """
  Checks if an operation has a request body defined.

  ## Examples:

      iex> operation = %Portico.Spec.Operation{request_body: %{"content" => %{}}, method: "post", parameters: [], responses: %{}, security: %{}, tags: []}
      iex> Portico.Helpers.has_request_body?(operation)
      true

      iex> operation = %Portico.Spec.Operation{request_body: nil, method: "get", parameters: [], responses: %{}, security: %{}, tags: []}
      iex> Portico.Helpers.has_request_body?(operation)
      false

  """
  @spec has_request_body?(Operation.t()) :: boolean()
  def has_request_body?(%Operation{} = operation) do
    !is_nil(operation.request_body)
  end

  @doc """
  The content type an operation's request body is sent as. When the spec
  declares several, JSON wins, then form, then multipart, then anything else.

  ## Examples:

      iex> content = %{"multipart/form-data" => %{}, "application/json" => %{}}
      iex> Portico.Helpers.request_body_content_type(%Portico.Spec.Operation{request_body: %{"content" => content}})
      "application/json"

      iex> Portico.Helpers.request_body_content_type(%Portico.Spec.Operation{request_body: nil})
      nil

  """
  @spec request_body_content_type(Operation.t()) :: String.t() | nil
  def request_body_content_type(%Operation{request_body: %{"content" => content}})
      when is_map(content) and map_size(content) > 0 do
    content
    |> Map.keys()
    |> Enum.min_by(&{body_option_rank(body_option_for(&1)), &1})
  end

  def request_body_content_type(%Operation{}), do: nil

  @doc """
  The Req option that sends an operation's request body in its content type:
  `:json`, `:form`, `:form_multipart`, or `:body` for anything else. Defaults
  to `:json` when the spec doesn't say.

  ## Examples:

      iex> content = %{"application/x-www-form-urlencoded" => %{}}
      iex> Portico.Helpers.request_body_option(%Portico.Spec.Operation{request_body: %{"content" => content}})
      :form

  """
  @spec request_body_option(Operation.t()) :: :json | :form | :form_multipart | :body
  def request_body_option(%Operation{} = operation) do
    case request_body_content_type(operation) do
      nil -> :json
      type -> body_option_for(type)
    end
  end

  @doc """
  The content-type header to send with a request body, when the Req option
  doesn't set the right one itself (e.g. `application/vnd.api+json`, or any
  type sent as a raw `:body`).

  ## Examples:

      iex> content = %{"application/octet-stream" => %{}}
      iex> Portico.Helpers.request_body_content_type_header(%Portico.Spec.Operation{request_body: %{"content" => content}})
      "application/octet-stream"

      iex> content = %{"application/json" => %{}}
      iex> Portico.Helpers.request_body_content_type_header(%Portico.Spec.Operation{request_body: %{"content" => content}})
      nil

  """
  @spec request_body_content_type_header(Operation.t()) :: String.t() | nil
  def request_body_content_type_header(%Operation{} = operation) do
    type = request_body_content_type(operation)

    case request_body_option(operation) do
      :json -> if media_type(type) in [nil, "application/json", "*/*"], do: nil, else: type
      :body -> type
      _form -> nil
    end
  end

  defp body_option_for(type) do
    media = media_type(type)

    cond do
      media in ["application/json", "*/*"] or String.ends_with?(media, "+json") -> :json
      media == "application/x-www-form-urlencoded" -> :form
      media == "multipart/form-data" -> :form_multipart
      true -> :body
    end
  end

  defp body_option_rank(option),
    do: Enum.find_index([:json, :form, :form_multipart, :body], &(&1 == option))

  defp media_type(nil), do: nil

  defp media_type(type),
    do: type |> String.split(";") |> hd() |> String.trim() |> String.downcase()

  @doc """
  Extracts body parameters from an operation's request body schema.
  Returns a list of parameter maps with name, type, description, and required status.
  Required parameters are sorted to the top.

  ## Examples:

      iex> request_body = %{"content" => %{"application/json" => %{"schema" => %{"type" => "object", "properties" => %{"name" => %{"type" => "string", "description" => "User name"}, "age" => %{"type" => "integer"}}, "required" => ["name"]}}}}
      iex> operation = %Portico.Spec.Operation{request_body: request_body, method: "post", parameters: [], responses: %{}, security: %{}, tags: []}
      iex> Portico.Helpers.request_body_parameters(operation) |> length()
      2

  """
  @spec request_body_parameters(Operation.t()) :: [map()]
  def request_body_parameters(%Operation{} = operation) do
    case operation.request_body do
      %{"content" => content} when is_map(content) ->
        content
        |> Map.get(request_body_content_type(operation))
        |> case do
          %{"schema" => schema} -> extract_schema_parameters(schema)
          _ -> []
        end

      _ ->
        []
    end
    |> Enum.sort_by(& &1.required, :desc)
  end

  defp extract_schema_parameters(%{"type" => "object", "properties" => properties} = schema)
       when is_map(properties) do
    required_fields = Map.get(schema, "required", [])

    properties
    |> Enum.map(fn {name, prop} ->
      %{
        name: name,
        type: Map.get(prop, "type", "unknown"),
        description: Map.get(prop, "description"),
        required: name in required_fields
      }
    end)
  end

  defp extract_schema_parameters(_), do: []

  @doc """
  Gets all function parameters formatted for documentation.
  Combines path, query, and header parameters, plus body parameters if present.
  Required parameters are sorted to the top, and optional parameters are documented as being passed via opts.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: [%Portico.Spec.Parameter{name: "company_id", internal_name: "company_id", in: "path", required: true, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: [], schema: %{"type" => "string"}, description: "Company ID"}]}
      iex> operation = %Portico.Spec.Operation{parameters: [%Portico.Spec.Parameter{name: "limit", internal_name: "limit", in: "query", required: false, deprecated: false, explode: false, allow_reserved: false, allow_empty_value: false, examples: [], schema: %{"type" => "integer"}, description: "Maximum results"}], method: "get", responses: %{}, security: %{}, tags: [], request_body: nil}
      iex> Portico.Helpers.all_parameters_for_docs(path, operation) |> length()
      2

  """
  @spec all_parameters_for_docs(Path.t(), Operation.t()) :: [map()]
  def all_parameters_for_docs(%Path{} = path, %Operation{} = operation) do
    # Get required function parameters
    required_params =
      required_parameters(path, operation)
      |> Enum.map(&format_parameter_for_docs/1)

    # Add body parameter if present
    body_param =
      if has_request_body?(operation) do
        body_params = request_body_parameters(operation)

        [
          %{
            name: "body",
            type: if(request_body_option(operation) == :body, do: "binary", else: "object"),
            description: "Request body parameters",
            required: true,
            nested_params: body_params
          }
        ]
      else
        []
      end

    # Add opts parameter if there are optional parameters
    opts_param =
      if !Enum.empty?(optional_parameters(path, operation)) do
        optional_params =
          optional_parameters(path, operation)
          |> Enum.map(&format_parameter_for_docs/1)

        [
          %{
            name: "opts",
            type: "keyword",
            description: "Optional parameters as keyword list",
            required: false,
            nested_params: optional_params
          }
        ]
      else
        []
      end

    # Combine all parameters
    required_params ++ body_param ++ opts_param
  end

  defp format_parameter_for_docs(%Parameter{} = param) do
    type =
      case param.schema do
        %{"type" => "array", "items" => %{"type" => "integer"}} ->
          "[integer()]"

        %{"type" => "array", "items" => %{"type" => item_type}} ->
          "[#{item_type}]"

        %{"type" => "array"} ->
          "list()"

        %{"type" => type} ->
          type

        _ ->
          "string"
      end

    %{
      name: param.internal_name,
      original_name: param.name,
      type: type,
      description: param.description,
      required: param.required
    }
  end

  @doc """
  Groups operations by their tags. If an operation has multiple tags, it will appear
  under all of its tags. If an operation has no tags, it falls back to using the 
  path as the grouping key.
  Returns a map where keys are tag names and values are lists of {path, operation} tuples.

  ## Examples:

      iex> paths = [%Portico.Spec.Path{path: "/users", operations: [%Portico.Spec.Operation{tags: ["user-management"], method: "get"}]}]
      iex> Portico.Helpers.group_operations_by_tag(paths) |> Map.keys()
      ["user-management"]

  """
  @spec group_operations_by_tag([Path.t()]) :: %{String.t() => [{Path.t(), Operation.t()}]}
  def group_operations_by_tag(paths) when is_list(paths) do
    paths
    |> Enum.flat_map(fn path ->
      Enum.flat_map(path.operations, fn operation ->
        case operation.tags do
          [] ->
            # Fallback to path when no tags
            [{path.path, {path, operation}}]

          tags ->
            # Create an entry for each tag
            Enum.map(tags, fn tag ->
              {tag, {path, operation}}
            end)
        end
      end)
    end)
    |> Enum.group_by(fn {tag, _} -> tag end, fn {_, path_operation} -> path_operation end)
  end

  @doc """
  Generates a unique function name for an operation within a tag-based module.
  Combines the HTTP method with a path-based identifier to avoid naming conflicts.

  ## Examples:

      iex> path = %Portico.Spec.Path{path: "/rest/v1.0/users/{id}"}
      iex> operation = %Portico.Spec.Operation{method: "get"}
      iex> Portico.Helpers.function_name_for_operation(path, operation)
      "get_rest_v1_0_users_id"

  """
  @spec function_name_for_operation(Path.t(), Operation.t()) :: String.t()
  def function_name_for_operation(%Path{} = path, %Operation{} = operation) do
    path_part = friendly_name(path.path)
    "#{operation.method}_#{path_part}"
  end

  @doc """
  Function names for every operation in one generated module, keyed by
  `{path, method}`.

  Different paths can map to the same name (`/time-off` and `/time_off` both
  become `time_off`). When they do, the path with the fewest hyphens keeps the
  plain name and the rest get the smallest of `_2`, `_3`, and so on, in path
  order, that no other operation's name uses (so `/time-off` skips
  `get_time_off_2` when `/time_off_2` exists).

  ## Examples:

      iex> get = %Portico.Spec.Operation{method: "get"}
      iex> paths = [%Portico.Spec.Path{path: "/time-off"}, %Portico.Spec.Path{path: "/time_off"}]
      iex> Portico.Helpers.function_names(Enum.map(paths, &{&1, get}))
      %{{"/time-off", "get"} => "get_time_off_2", {"/time_off", "get"} => "get_time_off"}

      iex> get = %Portico.Spec.Operation{method: "get"}
      iex> paths = Enum.map(["/time_off", "/time-off", "/time_off_2"], &%Portico.Spec.Path{path: &1})
      iex> Portico.Helpers.function_names(Enum.map(paths, &{&1, get}))
      %{
        {"/time-off", "get"} => "get_time_off_3",
        {"/time_off", "get"} => "get_time_off",
        {"/time_off_2", "get"} => "get_time_off_2"
      }

  """
  @spec function_names([{Path.t(), Operation.t()}]) :: %{{String.t(), String.t()} => String.t()}
  def function_names(path_operations) when is_list(path_operations) do
    groups =
      path_operations
      |> Enum.group_by(fn {path, operation} -> function_name_for_operation(path, operation) end)
      |> Enum.sort_by(fn {name, _} -> name end)

    # Every plain name is taken up front, so a suffix never lands on one
    reserved = MapSet.new(groups, fn {name, _} -> name end)

    {names, _taken} = Enum.flat_map_reduce(groups, reserved, &assign_function_names/2)
    Map.new(names)
  end

  defp assign_function_names({name, colliding}, taken) do
    [{path, operation} | rest] =
      Enum.sort_by(colliding, fn {path, _} ->
        {length(String.split(path.path, "-")), path.path}
      end)

    {suffixed, taken} =
      Enum.map_reduce(rest, taken, fn {path, operation}, taken ->
        suffixed_name = next_free_name(name, 2, taken)
        {{{path.path, operation.method}, suffixed_name}, MapSet.put(taken, suffixed_name)}
      end)

    {[{{path.path, operation.method}, name} | suffixed], taken}
  end

  defp next_free_name(name, n, taken) do
    candidate = "#{name}_#{n}"
    if MapSet.member?(taken, candidate), do: next_free_name(name, n + 1, taken), else: candidate
  end

  @doc """
  Converts a JSON schema type to an Elixir type specification string.

  ## Examples:

      iex> Portico.Helpers.schema_to_typespec(%{"type" => "string"})
      "String.t()"

      iex> Portico.Helpers.schema_to_typespec(%{"type" => "integer"})
      "integer()"

  """
  @spec schema_to_typespec(map() | nil) :: String.t()
  def schema_to_typespec(nil), do: "any()"
  def schema_to_typespec(%{"type" => "string"}), do: "String.t()"
  def schema_to_typespec(%{"type" => "integer"}), do: "integer()"
  def schema_to_typespec(%{"type" => "number"}), do: "number()"
  def schema_to_typespec(%{"type" => "boolean"}), do: "boolean()"
  def schema_to_typespec(%{"type" => "array"}), do: "list()"
  def schema_to_typespec(%{"type" => "object"}), do: "map()"
  def schema_to_typespec(_), do: "any()"

  @doc """
  Generates the typespec for an API function based on its parameters and operation.

  ## Examples:

      iex> path = %Portico.Spec.Path{parameters: []}
      iex> operation = %Portico.Spec.Operation{parameters: [], method: "get", request_body: nil}
      iex> Portico.Helpers.function_typespec("get_users", path, operation)
      "@spec get_users(Req.Request.t()) :: {:ok, any()} | {:error, Exception.t()}"

  """
  @spec function_typespec(String.t(), Path.t(), Operation.t()) :: String.t()
  def function_typespec(function_name, %Path{} = path, %Operation{} = operation) do
    required_params = required_parameters(path, operation)
    optional_params = optional_parameters(path, operation)
    has_body = has_request_body?(operation)

    # Build parameter types list
    param_types = ["Req.Request.t()"]

    # Add required parameter types
    param_types =
      param_types ++
        Enum.map(required_params, fn param ->
          schema_to_typespec(param.schema)
        end)

    # Add body parameter if present
    param_types =
      if has_body do
        param_types ++ [body_typespec(operation)]
      else
        param_types
      end

    # Add opts parameter if there are optional parameters
    param_types =
      if !Enum.empty?(optional_params) do
        param_types ++ ["keyword()"]
      else
        param_types
      end

    param_list = Enum.join(param_types, ", ")
    "@spec #{function_name}(#{param_list}) :: {:ok, any()} | {:error, Exception.t()}"
  end

  defp body_typespec(operation) do
    case request_body_option(operation) do
      :json -> "map()"
      :body -> "iodata()"
      _form -> "map() | keyword()"
    end
  end
end
