defmodule Chirp.Application do
  @moduledoc false
  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    # ONE listener, ONE port: SSE, WS, and the page all under a single origin.
    port =
      Application.get_env(:chirp, :port) || String.to_integer(System.get_env("PORT") || "4000")

    children = [
      # Pub/sub registry: connected clients subscribe, Timeline dispatches.
      {Registry, keys: :duplicate, name: Chirp.PubSub},
      # The in-memory feed (ETS working set + file dump).
      Chirp.Timeline,
      # Guardrails housekeeping: periodically clears the public feed and sweeps
      # expired rate-limit windows. The per-IP rate limiter itself needs no child
      # (its ETS table is created lazily on first use).
      {Chirp.Guard.Sweeper, clear_fun: &Chirp.Timeline.clear/0},
      # The Francis app: one plug carrying every route.
      {Bandit, plug: Chirp.SiteWeb, scheme: :http, port: port}
    ]

    # The bind is on all interfaces, so don't claim "localhost" in prod; the dev
    # hint is parenthetical.
    Logger.info("Chirp listening on port #{port} (http://localhost:#{port} in dev)")

    Supervisor.start_link(children, strategy: :one_for_one, name: Chirp.Supervisor)
  end
end
