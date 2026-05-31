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
    # `use Francis` makes Chirp an OTP application; mod: points Mix at it so
    # `mix run` / `iex -S mix` boot the supervision tree (Registry + Timeline +
    # Bandit). `mix francis.server` works too.
    [
      extra_applications: [:logger],
      mod: {Chirp, []}
    ]
  end

  defp deps do
    [
      {:francis, "~> 0.3"},
      {:bandit, "~> 1.0"},
      {:jason, "~> 1.4"}
    ]
  end
end
