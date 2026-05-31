defmodule Chirp.SiteWeb do
  @moduledoc """
  The Francis app: one module, one Bandit listener, one port. It offers BOTH
  realtime approaches over the same core (the `Timeline` store, the `PubSub`
  broadcaster, the `Render` view):

    * `POST "/chirps"` + `GET "/stream"` — **approach 1: SSE + POST.** A chirp goes
      up over an ordinary HTTP POST; the feed streams back over Server-Sent Events.
    * `WS "/socket"` — **approach 2: a single WebSocket** carrying chirps both ways.

  A real app would pick one; this keeps both so you can compare them. `GET "/"`
  serves a small chat page wired to the WebSocket. Both write paths run light
  guardrails (`Chirp.Guard`) — a per-IP/handle rate limit and a length/blank
  check — since this is a public demo.
  """
  use Francis

  alias Chirp.{Identity, Timeline}

  # The chat page. Identity is read/minted here (same cookie mechanism both
  # transports use), then embedded in a hidden field so each chirp carries it.
  get("/", fn conn ->
    {conn, handle} = Identity.ensure(conn)

    conn
    |> Plug.Conn.put_resp_content_type("text/html")
    |> Plug.Conn.send_resp(200, page(handle))
  end)

  # --- SSE transport ---

  # Ingest only — the SSE stream is what actually paints the chirp.
  post("/chirps", fn conn ->
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()

    with :ok <- Chirp.Guard.check_rate(ip),
         {:ok, text} <- Chirp.Guard.normalize(conn.params["chirp"]) do
      Timeline.post(conn.params["handle"] || "anon", text)
    end

    ""
  end)

  # NOTE: sse/2 relocates this fn into a generated module, so aliases don't
  # reach here — call the Chirp.* modules fully-qualified.
  sse("/stream", fn
    :join, _socket ->
      Chirp.PubSub.subscribe(:sse)
      Chirp.Timeline.list() |> Enum.reverse() |> Enum.each(&send(self(), {:chirp, &1}))
      :noreply

    {:received, {:chirp, chirp}}, _socket ->
      {:reply, %{event: "chirp", data: Chirp.Render.li(chirp)}}

    {:close, _reason}, _socket ->
      :ok
  end)

  # --- WebSocket transport ---

  # NOTE: ws/2 relocates this fn into a generated module, so aliases don't reach
  # here — call the Chirp.* modules fully-qualified.
  ws("/socket", fn
    :join, _socket ->
      Chirp.PubSub.subscribe(:ws)
      # Replay backlog: send finished HTML straight to the client (bypasses us).
      Chirp.Timeline.list() |> Enum.reverse() |> Enum.each(&send(self(), Chirp.Render.oob(&1)))
      :noreply

    {:received, raw}, _socket ->
      # htmx's ws-send delivers the form fields as JSON (plus a HEADERS key).
      msg = Jason.decode!(raw)
      handle = msg["handle"] || "anon"

      # The Francis socket doesn't expose the peer IP, so per Guard's documented
      # fallback we key the rate limit per handle here.
      with :ok <- Chirp.Guard.check_rate(handle),
           {:ok, text} <- Chirp.Guard.normalize(msg["chirp"]) do
        Chirp.Timeline.post(handle, text)
      end

      :noreply

    {:close, _reason}, _socket ->
      :ok
  end)

  # The chat page, wired to the WebSocket. The hidden `handle` field rides up
  # with every chirp. `Chirp.Render.oob/1` sends back finished `<li>` rows that
  # htmx swaps into `#feed` out-of-band.
  defp page(handle) do
    handle = Plug.HTML.html_escape(handle)

    """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <title>Chirp</title>
      <script src="https://unpkg.com/htmx.org@2.0.4"></script>
      <script src="https://unpkg.com/htmx-ext-ws@2.0.2/ws.js"></script>
      <style>
        body { font-family: system-ui, sans-serif; max-width: 38rem; margin: 2rem auto; padding: 0 1rem; }
        h1 { font-size: 1.4rem; }
        form { display: flex; gap: .5rem; margin-bottom: 1rem; }
        input[name=chirp] { flex: 1; padding: .5rem; }
        button { padding: .5rem 1rem; }
        #feed { list-style: none; padding: 0; }
        .chirp { padding: .45rem 0; border-bottom: 1px solid #eee; }
        .handle { font-weight: 600; color: #1d9bf0; margin-right: .4rem; }
      </style>
    </head>
    <body>
      <h1>Chirp</h1>
      <div hx-ext="ws" ws-connect="/socket">
        <form ws-send>
          <input type="hidden" name="handle" value="#{handle}">
          <input name="chirp" autocomplete="off" placeholder="What's happening?" required>
          <button type="submit">Chirp</button>
        </form>
        <ul id="feed"></ul>
      </div>
    </body>
    </html>
    """
  end
end
