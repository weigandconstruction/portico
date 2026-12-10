defmodule Portico.MixProject do
  use Mix.Project

  def project do
    [
      app: :portico,
      version: "0.2.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:req, "~> 0.6.1 or ~> 0.7.2"},
      # Not used directly. Before 1.9.1 Mint buffers a whole HTTP/1 chunk, which
      # gets around the spec fetch size cap, and 1.10.2 has its later fixes.
      {:mint, "~> 1.10 and >= 1.10.2"},
      {:jason, "~> 1.4"},
      {:yaml_elixir, "~> 2.13"},
      {:briefly, "~> 0.3", only: :test}
    ]
  end
end
