defmodule Chirp.MixProject do
  use Mix.Project

  def project do
    [
      app: :chirp,
      version: "0.1.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Chirp.Application, []}
    ]
  end

  defp deps do
    [
      {:francis, "~> 0.3"},
      {:francis_htmx, "~> 0.2"},
      {:bandit, "~> 1.0"},
      {:jason, "~> 1.4"}
    ]
  end
end
