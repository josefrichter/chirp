defmodule Chirp.Identity do
  @moduledoc """
  Throwaway identity so the demo needs no login. A random handle is minted once
  and stored in a cookie, then rendered into a hidden form field. Both demos
  send that field with each chirp (the SSE demo over HTTP, the WS demo over the
  socket), so the same mechanism works for both.
  """

  @adjectives ~w(quick lazy brave clever calm sly bold keen wary jolly)
  @animals ~w(otter koala raven lynx finch heron tapir gecko bison moth)

  @doc "Return `{conn, handle}`, setting a `handle` cookie the first time."
  @spec ensure(Plug.Conn.t()) :: {Plug.Conn.t(), String.t()}
  def ensure(conn) do
    conn = Plug.Conn.fetch_cookies(conn)

    case conn.cookies["handle"] do
      nil ->
        handle = random()
        {Plug.Conn.put_resp_cookie(conn, "handle", handle, max_age: 86_400), handle}

      handle ->
        {conn, handle}
    end
  end

  defp random do
    "#{Enum.random(@adjectives)}#{Enum.random(@animals)}#{:rand.uniform(99)}"
  end
end
