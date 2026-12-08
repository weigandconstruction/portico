defmodule Portico.Fetch do
  @moduledoc """
  Handles fetching OpenAPI specifications from remote URLs.

  Automatically follows redirects and detects content type from
  the final response headers.
  """

  @type content_type :: :json | :yaml | :unknown

  # The largest spec this project handles today is about 45 MB
  @max_body_size 100_000_000

  @doc """
  Fetches content from a URL and returns the body with detected content type.

  Returns `{content, content_type}` where content_type is `:json`, `:yaml`, or `:unknown`.
  Raises if the server doesn't respond with a 2xx status. Other options are
  passed to `Req.get!/2`.

  Warns on stderr for each request made over plain `http://`, including
  after a redirect, since anyone on the network path could change the spec
  and with it the generated code.

  Asks for an uncompressed body and raises if the server compresses it
  anyway, since its size can't be checked before it's decompressed. The
  body is always read through Req's `:into` option, so passing `:into`
  has no effect.

  ## Options

    * `:max_body_size` - the largest body to accept, in bytes. Reading stops
      and this raises as soon as a body grows past it. Defaults to 100 MB.

  """
  @spec fetch(String.t(), keyword()) :: {String.t(), content_type()}
  def fetch(url, options \\ []) do
    {max_body_size, req_options} = Keyword.pop(options, :max_body_size, @max_body_size)

    unless is_integer(max_body_size) and max_body_size >= 0 do
      raise ArgumentError,
            ":max_body_size must be a non-negative integer, got: #{inspect(max_body_size)}"
    end

    # Set up in steps rather than options so every request, redirects and
    # retries included, gets them. The first clears the previous request's
    # collector, so Req's checksum step hashes the body rather than wrapping
    # it. The last runs once the URL is final.
    response =
      req_options
      |> Keyword.merge(url: url, decode_body: false, compressed: false)
      |> Req.new()
      |> Req.Request.put_header("accept-encoding", "identity")
      |> Req.Request.prepend_request_steps(portico_reset: &%{&1 | into: nil})
      |> Req.Request.append_request_steps(portico_fetch: &prepare_request(&1, max_body_size))
      |> Req.get!()

    unless response.status in 200..299 do
      raise "Could not fetch the spec from #{url}: HTTP #{response.status}"
    end

    # Again, since Req's cache step can swap in a stored body after a 304
    if problem = body_problem(response, max_body_size) do
      raise spec_error(URI.parse(url), problem)
    end

    content_type = detect_content_type(response)
    {response.body, content_type}
  end

  defp prepare_request(request, max_body_size) do
    # First of the response steps, ahead of ones Req's own request steps
    # added, so an oversized response stops before Req redirects, retries,
    # or caches it
    response_steps = Keyword.delete(request.response_steps, :portico_fetch)

    %{request | into: &collect_body(&1, &2, max_body_size), response_steps: response_steps}
    |> Req.Request.prepend_response_steps(portico_fetch: &check_response(&1, max_body_size))
  end

  defp collect_body({:data, data}, {request, response}, max_body_size) do
    response = %{response | body: response.body <> data}

    if byte_size(response.body) > max_body_size,
      do: {:halt, {request, response}},
      else: {:cont, {request, response}}
  end

  # The warning is here rather than in a request step because Req 0.6 doesn't
  # run request steps again for a redirect, and a response step sees every
  # request's final URL on both. Not IO.warn/2, which becomes a compiler
  # diagnostic when this runs while compiling and can be collected instead
  # of printed.
  defp check_response({request, response}, max_body_size) do
    if request.url.scheme == "http" do
      IO.puts(
        :stderr,
        "warning: Fetched the spec from #{display_url(request.url)} over plain HTTP. " <>
          "Anyone on the network path can change it, and with it the generated code and " <>
          "where that code sends credentials. Use https:// or a local file."
      )
    end

    case body_problem(response, max_body_size) do
      nil -> {request, response}
      problem -> Req.Request.halt(request, spec_error(request.url, problem))
    end
  end

  defp body_problem(response, max_body_size) do
    encoding = Req.Response.get_header(response, "content-encoding")

    compressed? =
      encoding
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.any?(&(String.downcase(String.trim(&1)) not in ["", "identity"]))

    cond do
      byte_size(response.body) > max_body_size ->
        "is larger than #{max_body_size} bytes (:max_body_size)"

      response.status in 200..299 and compressed? ->
        "came compressed (content-encoding: #{Enum.join(encoding, ", ")})"

      true ->
        nil
    end
  end

  defp spec_error(url, problem) do
    RuntimeError.exception(
      "The spec at #{display_url(url)} #{problem}. Download it and pass the file path instead."
    )
  end

  # Query strings and userinfo can hold credentials. URI.to_string/1 falls
  # back to the raw authority, userinfo and all, when there's no host.
  defp display_url(url),
    do: URI.to_string(%{url | userinfo: nil, authority: nil, query: nil, fragment: nil})

  defp detect_content_type(response) do
    case Req.Response.get_header(response, "content-type") do
      [content_type | _] ->
        cond do
          String.contains?(content_type, "json") -> :json
          String.contains?(content_type, "yaml") -> :yaml
          String.contains?(content_type, "yml") -> :yaml
          true -> guess_from_body(response.body)
        end

      [] ->
        guess_from_body(response.body)
    end
  end

  defp guess_from_body(body) do
    # Try to parse as JSON first, as it's more common for APIs
    case Jason.decode(body) do
      {:ok, _} ->
        :json

      {:error, _} ->
        # Try to parse as YAML
        case YamlElixir.read_from_string(body) do
          {:ok, _} -> :yaml
          {:error, _} -> :unknown
        end
    end
  end
end
