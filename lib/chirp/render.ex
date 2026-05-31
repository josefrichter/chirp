defmodule Chirp.Render do
  @moduledoc """
  One chirp's HTML, via `francis_htmx`'s `~E` sigil. Like `~H`, `~E`
  auto-escapes interpolations, so `@handle`/`@text` are safe without manual
  escaping — do NOT also call `Francis.HTML.escape/1` or you double-escape.

  Two variants of the same markup:

    * `li/1`  — bare `<li>`, used as the SSE event payload. The SSE container
      has `sse-swap="chirp" hx-swap="afterbegin"`, so it's prepended for us.

    * `oob/1` — the same `<li>` wrapped in a throwaway `<div>` carrier that
      holds `hx-swap-oob="afterbegin:#feed"`, so htmx's ws extension knows
      where to drop a message that arrives unsolicited over the socket. The
      `swapStyle:selector` form of an OOB swap prepends the carrier's
      *children* into the target and discards the carrier itself — so the
      attribute must live on a wrapper, NOT on the `<li>`. Putting it on the
      `<li>` directly drops the `<li>` and prepends only the bare spans, which
      lose the `.chirp` row styling. The attribute is written literally (not
      interpolated) so `~E` won't escape it.

  Output is collapsed to a single line: SSE frames data line-by-line, so a
  newline would split the frame.
  """
  import FrancisHtmx

  alias Chirp.Chirp

  @spec li(Chirp.t()) :: binary()
  def li(chirp) do
    assigns = %{handle: chirp.handle, text: chirp.text}

    ~E"""
    <li class="chirp"><span class="handle">@<%= @handle %></span> <span class="text"><%= @text %></span></li>
    """
    |> flatten()
  end

  @spec oob(Chirp.t()) :: binary()
  def oob(chirp) do
    assigns = %{handle: chirp.handle, text: chirp.text}

    ~E"""
    <div hx-swap-oob="afterbegin:#feed"><li class="chirp"><span class="handle">@<%= @handle %></span> <span class="text"><%= @text %></span></li></div>
    """
    |> flatten()
  end

  defp flatten(rendered), do: rendered |> IO.iodata_to_binary() |> String.trim()
end
