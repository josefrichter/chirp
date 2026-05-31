defmodule Chirp.Guard do
  @moduledoc """
  Light **guardrails** for the public, anonymous, in-memory feed. Three small,
  stdlib-only protections that keep the shared demo usable without dragging in
  Phoenix, plugs, or any new dependency:

    1. **Rate limit** — a per-key fixed-window counter in ETS, so one client
       can't flood the feed. See `check_rate/1` / `allow?/1`.
    2. **Length cap** — server-side text validation (`<= 280` chars, non-blank),
       so we don't trust the browser's `maxlength`. See `valid_text?/1` and
       `normalize/1`.
    3. **Auto-clear** — a periodic process that trims/resets the feed on a
       schedule, so the demo doesn't accrue stale or abusive content forever.
       See `Chirp.Guard.Sweeper`.

  Everything here is *advisory* and *self-contained*: this module owns its own
  ETS table (created lazily on first use, so there is nothing to supervise for
  the rate limiter) and exposes pure helpers the transports can call inline. The
  only piece that needs the supervisor is the optional `Sweeper` child.

  ## Rate limit

  Fixed-window token bucket keyed by a caller-chosen string (we recommend the
  **client IP**; see "Choosing a key" below). Each window of
  `#{:timer.seconds(10) |> div(1000)}s` allows up to `5` posts. The window is
  derived from wall-clock time (`div(now_ms, window_ms)`), so there is no
  per-key timer to manage — stale rows are overwritten on the key's next hit and
  otherwise just sit harmlessly in ETS (bounded by the number of distinct
  clients in a demo).

      iex> Chirp.Guard.check_rate("203.0.113.7")
      :ok
      # ...after 5 calls inside the same 10s window...
      iex> Chirp.Guard.check_rate("203.0.113.7")
      {:error, :rate_limited}

  ### Choosing a key

  We rate-limit **per IP**, not per handle: the handle lives in a client-set
  cookie/hidden field and is trivially forgeable (a flooder can mint a fresh
  handle per request), whereas the peer IP is observed by the server. Pass the
  remote IP as the key. The throwaway handle is fine for display, not for trust.

  ## Length cap

  `normalize/1` trims surrounding whitespace and returns `{:ok, text}` for
  non-blank text of `<= #{280}` characters, or `{:error, reason}` otherwise.
  `valid_text?/1` is the boolean form. Enforce this on the server because the
  HTML `maxlength` attribute is a client-side hint only.

  ## Auto-clear

  `Chirp.Guard.Sweeper` is a tiny `GenServer` that calls a 0-arity clear
  function every `@clear_interval` (default: 6 hours). It does NOT reach into
  `Timeline` directly — you hand it the clear function as `:clear_fun`, so this
  module stays decoupled from the state layer. `Chirp.Timeline` has no public
  "clear" today; the integration checklist below shows the one-line helper to
  add there (or you can point the sweeper at any function that empties the feed).

  ## Integration points (for the integrator — this module wires nothing itself)

    * **POST ingest** (`Chirp.SiteWeb` `post("/chirps", ...)`):
      gate on `check_rate/1` keyed by the peer IP, and validate via
      `normalize/1` before calling `Timeline.post/2`.

    * **WS inbound** (`Chirp.SiteWeb` `ws("/socket", ...)` `{:received, raw}`):
      same two checks before `Chirp.Timeline.post/2`. Use the socket's peer IP
      as the key.

    * **Supervisor** (`Chirp.Application`): add `Chirp.Guard.Sweeper` (optionally
      with a `:clear_fun`) as a child if you want scheduled auto-clear. The rate
      limiter needs NO child — its table is created lazily.

  See the bottom of this file's `Sweeper` for its `child_spec`, and the module's
  own integration checklist returned to the integrator.
  """

  # ── Rate limit config ──────────────────────────────────────────────────────
  @table __MODULE__.RateLimit
  @max_posts 5
  @window_ms :timer.seconds(10)

  # ── Length cap config ──────────────────────────────────────────────────────
  @max_len 280

  @doc false
  def max_posts, do: @max_posts
  @doc false
  def window_ms, do: @window_ms
  @doc false
  def max_len, do: @max_len

  # ── Rate limiting ───────────────────────────────────────────────────────────

  @doc """
  Fixed-window rate check for `key` (recommended: the client IP as a string).

  Returns `:ok` while the key is under `#{@max_posts}` posts in the current
  `#{div(@window_ms, 1000)}s` window, otherwise `{:error, :rate_limited}`.

  Side-effecting: a successful `:ok` consumes one slot. Safe to call from any
  process — the ETS table is created lazily and counters are bumped atomically.
  """
  @spec check_rate(term()) :: :ok | {:error, :rate_limited}
  def check_rate(key) do
    ensure_table()
    window = div(System.system_time(:millisecond), @window_ms)
    # One atomic counter per {key, window}. update_counter with a default tuple
    # inserts {entry, 0} then adds 1 in a single, race-free ETS operation.
    count = :ets.update_counter(@table, {key, window}, {2, 1}, {{key, window}, 0})

    if count <= @max_posts, do: :ok, else: {:error, :rate_limited}
  end

  @doc "Boolean convenience around `check_rate/1`. Consumes a slot on `true`."
  @spec allow?(term()) :: boolean()
  def allow?(key), do: check_rate(key) == :ok

  @doc """
  Drop expired rate-limit rows (any window older than the current one). Optional
  housekeeping — the table is tiny for a demo, but the `Sweeper` calls this on
  its tick so distinct-client rows don't accumulate unbounded over a long run.
  """
  @spec sweep_rate_table() :: non_neg_integer()
  def sweep_rate_table do
    ensure_table()
    current = div(System.system_time(:millisecond), @window_ms)
    # match_delete every {{_key, window}, _count} whose window < current.
    :ets.select_delete(@table, [
      {{{:_, :"$1"}, :_}, [{:<, :"$1", current}], [true]}
    ])
  end

  @doc """
  Ensure the named rate-limit ETS table exists. Public/named so any caller
  process can bump counters; the race between two creators is resolved by the
  rescue (whoever loses the create still sees a usable table).

  IMPORTANT — table ownership: an ETS table dies with the process that created
  it. If the table is first created inside an ephemeral web-request process, it
  vanishes the moment that request finishes, so the counter never accumulates
  across requests. `Chirp.Guard.Sweeper` therefore calls this from its `init/1`,
  so the long-lived sweeper process owns the table for the life of the app. The
  lazy path here remains as a safety net (e.g. if no Sweeper is supervised, or a
  caller races ahead of it).
  """
  @spec ensure_table() :: :ok
  def ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [
            :named_table,
            :set,
            :public,
            write_concurrency: true,
            read_concurrency: true
          ])
        rescue
          ArgumentError -> :ok
        end

        :ok

      _tid ->
        :ok
    end
  end

  # ── Length cap / text validation ─────────────────────────────────────────────

  @doc """
  Server-side text validation. Trims surrounding whitespace and enforces a
  non-blank body of at most `#{@max_len}` characters (counted in graphemes, so
  emoji/combining marks aren't over-charged).

  Returns `{:ok, trimmed}` or `{:error, :blank | :too_long}`.
  """
  @spec normalize(String.t() | nil) :: {:ok, String.t()} | {:error, :blank | :too_long}
  def normalize(text) do
    trimmed = String.trim(text || "")

    cond do
      trimmed == "" -> {:error, :blank}
      String.length(trimmed) > @max_len -> {:error, :too_long}
      true -> {:ok, trimmed}
    end
  end

  @doc "Boolean form of `normalize/1`: is this text postable as-is?"
  @spec valid_text?(String.t() | nil) :: boolean()
  def valid_text?(text), do: match?({:ok, _}, normalize(text))

  # ── Auto-clear: periodic feed reset ───────────────────────────────────────────

  defmodule Sweeper do
    @moduledoc """
    Periodic guardrail process. On a fixed interval it (a) calls the configured
    feed-clear function and (b) sweeps the rate-limit table. Drop it in the
    supervision tree to keep the public feed from accruing stale/abusive content.

    ## Options (all optional)

      * `:interval` — ms between sweeps. Default `#{:timer.hours(6)}` (6 hours).
      * `:clear_fun` — 0-arity fun that empties the feed. Default is a no-op that
        only sweeps the rate table, so adding the child is safe even before
        `Timeline` gains a clear function. Point it at your clear helper, e.g.
        `clear_fun: &Chirp.Timeline.clear/0`.

    ## Wiring

        # in Chirp.Application children, after Chirp.Timeline:
        {Chirp.Guard.Sweeper, clear_fun: &Chirp.Timeline.clear/0}

    Omit `:clear_fun` to run as rate-table housekeeping only.
    """
    use GenServer
    require Logger

    @default_interval :timer.hours(6)

    @spec start_link(keyword()) :: GenServer.on_start()
    def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

    @impl true
    def init(opts) do
      interval = Keyword.get(opts, :interval, @default_interval)
      clear_fun = Keyword.get(opts, :clear_fun, fn -> :ok end)
      # Own the rate-limit table from this long-lived process so it survives
      # across short-lived web-request processes (an ETS table dies with its
      # creator). Without this, the table would be re-created and lost per
      # request and the rate counter would never accumulate.
      Chirp.Guard.ensure_table()
      schedule(interval)
      {:ok, %{interval: interval, clear_fun: clear_fun}}
    end

    @impl true
    def handle_info(:sweep, %{interval: interval, clear_fun: clear_fun} = state) do
      safe_clear(clear_fun)
      Chirp.Guard.sweep_rate_table()
      schedule(interval)
      {:noreply, state}
    end

    # A bad clear_fun must not crash the sweeper (and trip the supervisor).
    defp safe_clear(fun) do
      fun.()
    rescue
      e -> Logger.warning("Chirp.Guard.Sweeper clear failed: #{Exception.message(e)}")
    end

    defp schedule(interval), do: Process.send_after(self(), :sweep, interval)
  end
end
