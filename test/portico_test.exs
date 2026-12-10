defmodule PorticoTest do
  use ExUnit.Case
  doctest Portico

  setup do
    {:ok, dir} = Briefly.create(type: :directory)
    %{dir: dir}
  end

  defp write!(dir, name, content) do
    path = Path.join(dir, name)
    File.write!(path, content)
    path
  end

  describe "parse!/1" do
    test "parses an OpenAPI 3 spec", %{dir: dir} do
      path = write!(dir, "spec.json", ~s({"openapi": "3.1.0", "info": {}, "paths": {}}))
      assert %Portico.Spec{version: "3.1.0", paths: []} = Portico.parse!(path)
    end

    test "records the SHA-256 of the spec's raw content", %{dir: dir} do
      content = ~s({"openapi": "3.1.0", "info": {}, "paths": {}})
      path = write!(dir, "spec.json", content)
      sha256 = :sha256 |> :crypto.hash(content) |> Base.encode16(case: :lower)

      assert %Portico.Spec{sha256: ^sha256} = Portico.parse!(path)
    end

    test "rejects content that isn't a spec, like a 404 page parsed as YAML", %{dir: dir} do
      path = write!(dir, "spec.yaml", "404: Not Found")

      assert_raise RuntimeError, ~r/doesn't look like an OpenAPI spec.*Not Found/, fn ->
        Portico.parse!(path)
      end
    end

    test "rejects Swagger 2.0", %{dir: dir} do
      path = write!(dir, "spec.json", ~s({"swagger": "2.0", "paths": {}}))

      assert_raise RuntimeError, ~r/Swagger 2.0 specs aren't supported/, fn ->
        Portico.parse!(path)
      end
    end

    test "rejects other OpenAPI versions", %{dir: dir} do
      path = write!(dir, "spec.json", ~s({"openapi": "4.0.0", "paths": {}}))
      assert_raise RuntimeError, ~r/Only OpenAPI 3 specs/, fn -> Portico.parse!(path) end
    end

    test "rejects a spec with no paths", %{dir: dir} do
      path = write!(dir, "spec.json", ~s({"openapi": "3.0.0", "info": {}}))
      assert_raise RuntimeError, ~r/no paths/, fn -> Portico.parse!(path) end
    end

    test "rejects YAML whose aliases expand to too many nodes", %{dir: dir} do
      # Each anchor lists the previous one ten times, so a few hundred bytes
      # expand to over a million nodes
      anchors =
        for level <- 1..5 do
          "  l#{level}: &l#{level}\n" <> String.duplicate("    - *l#{level - 1}\n", 10)
        end

      yaml =
        "openapi: 3.0.0\npaths: {}\nx-anchors:\n  l0: &l0\n" <>
          String.duplicate("    - x\n", 10) <> Enum.join(anchors)

      path = write!(dir, "spec.yaml", yaml)

      error = assert_raise YamlElixir.ParsingError, fn -> Portico.parse!(path) end
      assert error.type == :max_nodes_exceeded
    end
  end

  describe "Fetch.fetch/2" do
    defp respond(status, body, headers \\ []) do
      fn request ->
        response = Req.Response.new(status: status, body: body)

        {request,
         Enum.reduce(headers, response, fn {k, v}, r -> Req.Response.put_header(r, k, v) end)}
      end
    end

    test "raises on a non-2xx status" do
      assert_raise RuntimeError,
                   ~r{Could not fetch the spec from https://x.test/spec: HTTP 404},
                   fn ->
                     Portico.Fetch.fetch("https://x.test/spec",
                       adapter: respond(404, "404: Not Found")
                     )
                   end
    end

    test "warns when the spec is fetched over plain HTTP, including after a redirect" do
      # Only the warning lines, not the stacktraces Req prints with its own
      http_warnings = fn url, options ->
        ExUnit.CaptureIO.capture_io(:stderr, fn -> Portico.Fetch.fetch(url, options) end)
        |> String.split("\n")
        |> Enum.filter(&(&1 =~ ~r/^warning: .*plain HTTP/))
      end

      assert http_warnings.("https://x.test/spec", adapter: respond(200, "{}")) == []
      assert [warning] = http_warnings.("http://x.test/spec", adapter: respond(200, "{}"))
      assert warning =~ "http://x.test/spec"

      assert [warning] =
               http_warnings.("/spec", base_url: "http://x.test", adapter: respond(200, "{}"))

      assert warning =~ "http://x.test/spec"

      downgrade = fn
        %{url: %URI{scheme: "https"}} = request ->
          respond(302, "", [{"location", "http://y.test/spec"}]).(request)

        request ->
          respond(200, "{}").(request)
      end

      assert [warning] = http_warnings.("https://x.test/spec", adapter: downgrade)
      assert warning =~ "http://y.test/spec"
    end

    # Streams `chunks` into the request's `into` callback, as Req's adapters do
    defp stream(status, chunks, headers \\ []) do
      fn request ->
        {request, response} = respond(status, "", headers).(request)
        Enum.reduce_while(chunks, {request, response}, &request.into.({:data, &1}, &2))
      end
    end

    test "stops reading a body once it's larger than :max_body_size" do
      chunks =
        Stream.map(1..100, fn n ->
          Process.put(:chunks_read, n)
          String.duplicate("a", 1_000)
        end)

      assert_raise RuntimeError, ~r/larger than 2500 bytes/, fn ->
        Portico.Fetch.fetch("https://x.test/spec",
          adapter: stream(200, chunks),
          max_body_size: 2_500
        )
      end

      assert Process.get(:chunks_read) == 3
    end

    test "stops at an oversized response without following its redirect" do
      adapter = fn
        %{url: %URI{path: "/spec"}} = request ->
          stream(302, [String.duplicate("a", 3_000)], [{"location", "/moved"}]).(request)

        request ->
          respond(200, "{}").(request)
      end

      assert_raise RuntimeError, ~r/larger than 2500 bytes/, fn ->
        Portico.Fetch.fetch("https://x.test/spec", adapter: adapter, max_body_size: 2_500)
      end
    end

    test "checks a body Req loads from its cache on a 304", %{dir: dir} do
      options = [cache: true, cache_dir: dir]

      # Req warns that its cache step is deprecated
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        Portico.Fetch.fetch("https://x.test/spec", [adapter: respond(200, "{}")] ++ options)

        assert_raise RuntimeError, ~r/larger than 1 bytes/, fn ->
          Portico.Fetch.fetch(
            "https://x.test/spec",
            [adapter: respond(304, ""), max_body_size: 1] ++ options
          )
        end
      end)
    end

    test "accepts a body up to :max_body_size" do
      assert {"{}", :json} =
               Portico.Fetch.fetch("https://x.test/spec",
                 adapter: respond(200, "{}"),
                 max_body_size: 2
               )

      assert_raise RuntimeError, ~r/larger than 1 bytes/, fn ->
        Portico.Fetch.fetch("https://x.test/spec", adapter: respond(200, "{}"), max_body_size: 1)
      end

      for size <- [nil, "2", -1] do
        assert_raise ArgumentError, ~r/max_body_size/, fn ->
          Portico.Fetch.fetch("https://x.test/spec",
            adapter: respond(200, "{}"),
            max_body_size: size
          )
        end
      end
    end

    test "leaves a URL's query and userinfo out of its warning and errors" do
      stderr =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          for url <- ["http://x.test/spec?token=hush", "http://user:hush@/spec"] do
            error =
              assert_raise RuntimeError, fn ->
                Portico.Fetch.fetch(url, adapter: respond(200, "{}"), max_body_size: 1)
              end

            refute Exception.message(error) =~ "hush"
          end
        end)

      refute stderr =~ "hush"
    end

    test "asks for an uncompressed body and rejects a compressed one" do
      adapter = fn request ->
        send(self(), {:accept_encoding, Req.Request.get_header(request, "accept-encoding")})
        respond(200, :zlib.gzip("{}"), [{"content-encoding", "gzip"}]).(request)
      end

      assert_raise RuntimeError, ~r/content-encoding: gzip/, fn ->
        Portico.Fetch.fetch("https://x.test/spec",
          adapter: adapter,
          headers: [{"accept-encoding", "gzip"}],
          compressed: true
        )
      end

      assert_received {:accept_encoding, ["identity"]}

      identity = respond(200, "{}", [{"content-encoding", "Identity"}])
      assert {"{}", :json} = Portico.Fetch.fetch("https://x.test/spec", adapter: identity)

      json = respond(200, "{}", [{"content-type", "application/json"}])

      assert {"{}", :json} =
               Portico.Fetch.fetch("https://x.test/spec", adapter: json, decode_body: true)
    end

    test "keeps Req's checksum option working, streamed or not, across a redirect" do
      checksum = "sha256:" <> Base.encode16(:crypto.hash(:sha256, "{}"), case: :lower)

      for body <- [stream(200, ["{", "}"]), respond(200, "{}")] do
        adapter = fn
          %{url: %URI{path: "/spec"}} = request ->
            respond(302, "", [{"location", "/moved"}]).(request)

          request ->
            body.(request)
        end

        assert {"{}", :json} =
                 Portico.Fetch.fetch("https://x.test/spec", adapter: adapter, checksum: checksum)
      end
    end

    test "detects the content type from the header or the body" do
      yaml = "openapi: 3.0.0"

      assert {^yaml, :yaml} =
               Portico.Fetch.fetch("https://x.test/spec",
                 adapter: respond(200, yaml, [{"content-type", "application/yaml"}])
               )

      assert {_, :json} = Portico.Fetch.fetch("https://x.test/spec", adapter: respond(200, "{}"))
    end
  end
end
