defmodule Mix.Tasks.Portico.StartAppsTest do
  # Stops applications that other tests rely on
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  @moduletag :capture_log

  @spec_json ~s({"openapi": "3.0.0", "info": {"title": "Served API"}, "paths": {"/users": {"get": {"tags": ["users"], "responses": {"200": {"description": "OK"}}}}}})

  # A project that depends on Portico with `runtime: false` doesn't start it
  # in app.start, so Portico and Req are loaded but not running. Req keeps
  # its connection pool in its own application.
  setup do
    {:ok, dir} = Briefly.create(type: :directory)
    url = serve_once(@spec_json)

    :ok = Application.stop(:portico)
    :ok = Application.stop(:req)
    on_exit(fn -> {:ok, _} = Application.ensure_all_started(:portico) end)

    %{dir: dir, url: url}
  end

  test "portico.config fetches a spec from a URL", %{dir: dir, url: url} do
    File.cd!(dir, fn ->
      capture_io(fn -> Mix.Tasks.Portico.Config.run(["--spec", url]) end)
      assert File.exists?("portico.config.json")
    end)
  end

  test "portico.generate fetches a spec from a URL", %{dir: dir, url: url} do
    File.cd!(dir, fn ->
      capture_io(fn ->
        Mix.Tasks.Portico.Generate.run(["--module", "Served", "--spec", url, "--quiet"])
      end)

      assert File.exists?("lib/served/client.ex")
    end)
  end

  # Answers one request over a real socket, so the request goes through Req's
  # connection pool rather than a test adapter
  defp serve_once(body) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)

    start_supervised!(
      {Task,
       fn ->
         with {:ok, socket} <- :gen_tcp.accept(listen),
              {:ok, _request} <- :gen_tcp.recv(socket, 0) do
           :gen_tcp.send(socket, [
             "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n",
             "content-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n",
             body
           ])

           :gen_tcp.close(socket)
         end
       end}
    )

    "http://127.0.0.1:#{port}/openapi.json"
  end
end
