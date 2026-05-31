defmodule Chirp do
  @moduledoc """
  A tiny real-time chat on the BEAM, in one file — Elixir + Francis + htmx, no
  Phoenix, no database, no Redis.

  This module is the whole web app: it serves the page, owns the `/socket`
  WebSocket (chirps travel both ways over it), and renders a chirp to HTML via
  `li/1`. Two BEAM built-ins do the heavy lifting — a `Registry` for pub/sub
  (who's connected) and the `Chirp.Timeline` GenServer for state (what's been
  said).

  This is the simple version the step-by-step tutorial builds. The `full` branch
  grows it into the full app: a second transport (SSE + POST), ETS + dump-file
  persistence, throwaway identity, and the concerns split into modules.
  """
  use Francis

  # `use Francis` made this module an OTP application booting Bandit. We override
  # start/2 to also supervise a Registry (pub/sub) and the Timeline (state).
  def start(_type, _args) do
    children = [
      {Registry, keys: :duplicate, name: Chirp.PubSub},
      Chirp.Timeline,
      {Bandit, plug: __MODULE__}
    ]

    Supervisor.start_link(children, strategy: :one_for_one)
  end

  get "/", fn _conn ->
    """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <title>chirp</title>
      <script src="https://unpkg.com/htmx.org@2.0.4"></script>
      <script src="https://unpkg.com/htmx-ext-ws@2.0.2/ws.js"></script>
    </head>
    <body>
      <h1>chirp</h1>
      <div hx-ext="ws" ws-connect="/socket">
        <form ws-send>
          <input name="chirp" autocomplete="off" placeholder="say something">
          <button type="submit">chirp</button>
        </form>
        <ul id="feed"></ul>
      </div>
    </body>
    </html>
    """
  end

  ws "/socket", fn
    :join, _socket ->
      # this socket's process joins the "chirps" topic; on disconnect the process
      # dies and Registry drops it automatically — no cleanup needed.
      Registry.register(Chirp.PubSub, :chirps, nil)
      # catch the newcomer up: re-render every stored chirp just for this socket.
      for text <- Chirp.Timeline.list(), do: send(self(), Chirp.li(text))
      :noreply

    {:received, raw}, _socket ->
      # htmx's ws-send delivers the form fields as JSON.
      text = Jason.decode!(raw)["chirp"]
      html = Chirp.li(text)
      Chirp.Timeline.post(text)

      # send the finished HTML to every subscriber's process; Francis pushes any
      # message sent to a socket's process straight down that socket as a frame.
      Registry.dispatch(Chirp.PubSub, :chirps, fn subscribers ->
        for {pid, _value} <- subscribers, do: send(pid, html)
      end)

      :noreply

    {:close, _reason}, _socket ->
      :ok
  end

  unmatched fn _ -> "not found" end

  # The "component": one chirp's text -> escaped HTML, built fresh each time it's
  # shown. Public (def) so the relocated ws handler can call it fully-qualified.
  def li(text) do
    ~s(<div hx-swap-oob="beforeend:#feed"><li>#{esc(text)}</li></div>)
  end

  defp esc(value), do: Plug.HTML.html_escape(value)
end
