defmodule Chirp.PubSub do
  @moduledoc """
  Pub/sub fan-out built on `Registry` — Elixir's standard library, no Phoenix,
  no Redis. The *broadcaster*: it doesn't store chirps (that's `Chirp.Timeline`),
  it pushes them out. Every connected client (an SSE stream or a WebSocket) is
  one BEAM process that `subscribe/1`s here; `broadcast/1` fans a new chirp to
  all of them.

  The two transports differ in HOW the push reaches the client, and that
  difference is baked into Francis itself:

    * WebSocket: `send(socket.transport, msg)` BYPASSES the handler and is
      forwarded straight to the browser. So we send WS subscribers the final
      HTML (out-of-band wrapped) and htmx's ws extension swaps it in.

    * SSE: `send(socket.transport, msg)` ROUTES THROUGH the handler's
      `{:received, msg}` clause. So we send SSE subscribers the plain `%Chirp{}`
      and let their handler turn it into an `event: chirp` frame.
  """

  alias Chirp.Render

  @registry __MODULE__

  @doc "Called by a transport process (in its `:join` clause) to subscribe."
  @spec subscribe(:ws | :sse) :: {:ok, pid()} | {:error, term()}
  def subscribe(kind) when kind in [:ws, :sse], do: Registry.register(@registry, kind, nil)

  @doc "Fan a new chirp out to every connected client of either transport."
  @spec broadcast(Chirp.Chirp.t()) :: :ok
  def broadcast(chirp) do
    # WS: deliver finished HTML directly to the socket (bypasses the handler).
    Registry.dispatch(@registry, :ws, fn subscribers ->
      html = Render.oob(chirp)
      for {pid, _} <- subscribers, do: send(pid, html)
    end)

    # SSE: deliver the struct; the handler renders + frames it as an event.
    Registry.dispatch(@registry, :sse, fn subscribers ->
      for {pid, _} <- subscribers, do: send(pid, {:chirp, chirp})
    end)

    :ok
  end
end
