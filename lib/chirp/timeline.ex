defmodule Chirp.Timeline do
  @moduledoc """
  The whole "database": the most recent chirps, kept hot in an **ETS** table and
  periodically **dumped** to a single file so they survive a restart. No Ecto,
  no Postgres — `mix run` and the feed is live *and* durable.

  The ETS-as-working-set, file-as-backup pattern, split by concern:

    * **ETS** holds the live feed. Reads (`list/0`) hit the table directly from
      the *caller's* process — backlog replay for every new SSE/WS client no
      longer queues behind this GenServer's mailbox. The table is `:protected`,
      so only this process (the owner) writes; everyone else reads concurrently.
      Writes (`post/2`) still serialize through this GenServer's `handle_call`,
      so there is exactly one writer and reads never see a torn list.

    * **The dump file** is pure persistence, never on the hot path. We load it
      once on boot to warm ETS, then flush ETS → disk on a timer (and once more
      on graceful shutdown). `:erlang.term_to_binary/1` of the capped list is
      all it takes.

  ## Why not just ETS?

  ETS is *volatile*: the table dies with its owner process and with the VM, so
  the feed would evaporate on any restart. The file dump is what makes it durable.

  ## Why not DETS (or another disk store)?

  DETS is the obvious "ETS but on disk" answer, but it would put I/O on the read
  path and buy us problems we don't have here:

    * **Disk latency on the hot path.** Every `list/0` would touch disk. Our
      reads happen on *every* new client connect (backlog replay); we want them
      to stay in-memory fast.
    * **Weaker concurrency.** DETS has no `read_concurrency`-style parallel reads
      the way ETS does.
    * **2 GB file cap.** DETS tables are limited to ~2 GB.
    * **Dirty-file repair.** A DETS file not closed cleanly must be auto-repaired
      on open — a slow, scary boot. Our dump is a single `term_to_binary` blob:
      if it is corrupt we just start empty, no repair dance.

  Keeping ETS for reads and a plain dump file for persistence gives us in-memory
  speed *and* survive-a-restart durability, with no DETS ceremony.

  ## The durability flow

    1. **Load on boot** — `init/1` reads the dump file (if any) and warms ETS.
    2. **Flush on a timer** — every `@flush_interval` we write ETS → disk.
    3. **Flush on terminate** — `terminate/2` does one final write on clean exit.

  The trade-off is the **durability window**: a crash loses whatever was written
  since the last flush (up to `@flush_interval`). `terminate/2` closes the gap on
  a clean shutdown, but it is best-effort — a hard kill skips it, which is why
  the periodic flush, not `terminate/2`, is the real safety net.
  """
  use GenServer

  alias Chirp.{Chirp, PubSub}

  @table __MODULE__
  @key :chirps
  @max_chirps 100
  @flush_interval :timer.seconds(10)

  # The dump file location is configurable so a deploy can point it at a mounted
  # volume (e.g. Fly) via CHIRP_DUMP_PATH in runtime.exs. Defaults to priv.
  defp dump_path, do: Application.get_env(:chirp, :dump_path, "priv/chirps.dump")

  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @doc "Newest-first list of recent chirps. Reads ETS directly — no GenServer call."
  @spec list() :: [Chirp.t()]
  def list do
    case :ets.lookup(@table, @key) do
      [{@key, chirps}] -> chirps
      [] -> []
    end
  end

  @doc """
  Record a chirp and broadcast it to all connected clients. Returns the chirp,
  or `:ignore` for blank text.
  """
  @spec post(String.t(), String.t()) :: Chirp.t() | :ignore
  def post(handle, text) do
    case String.trim(text || "") do
      "" -> :ignore
      text -> GenServer.call(__MODULE__, {:post, handle, text})
    end
  end

  @doc """
  Empty the feed. Goes through the GenServer so the single-writer invariant on
  the `:protected` ETS table is preserved. Used by `Chirp.Guard.Sweeper` for the
  scheduled auto-clear.
  """
  @spec clear() :: :ok
  def clear, do: GenServer.call(__MODULE__, :clear)

  @impl true
  def init(_) do
    # Trap exits so the supervisor's shutdown reaches terminate/2 for a final flush.
    # Without this, a :shutdown would kill us before we can write the dump.
    Process.flag(:trap_exit, true)
    # :protected — only the owner (us) writes; any process may read concurrently.
    # :named_table — readers find the table by name without holding a reference.
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
    # Warm ETS from the on-disk dump so a restart doesn't start with an empty feed.
    :ets.insert(@table, {@key, load_dump()})
    schedule_flush()
    {:ok, %{}}
  end

  @impl true
  def handle_call({:post, handle, text}, _from, state) do
    # Writes serialize here: this is the single ETS writer, so prepend-and-cap
    # is race-free even though reads happen concurrently in other processes.
    chirp = Chirp.new(handle, text)
    :ets.insert(@table, {@key, Enum.take([chirp | list()], @max_chirps)})
    PubSub.broadcast(chirp)
    {:reply, chirp, state}
  end

  @impl true
  def handle_call(:clear, _from, state) do
    # Single-writer reset: keep the table shape ({@key, list}) so list/0 still
    # returns [] rather than crashing on a missing row.
    :ets.insert(@table, {@key, []})
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:flush, state) do
    # The real safety net: a periodic flush bounds data loss to one interval,
    # regardless of how the VM goes down.
    dump(list())
    schedule_flush()
    {:noreply, state}
  end

  @impl true
  # Best-effort final flush on a *clean* shutdown. A hard kill (SIGKILL, power
  # loss) skips this entirely — which is why the timer above is what we rely on.
  def terminate(_reason, _state), do: dump(list())

  # --- Persistence: ETS is the working set, this file is the backup ---

  defp schedule_flush, do: Process.send_after(self(), :flush, @flush_interval)

  defp dump(chirps), do: File.write(dump_path(), :erlang.term_to_binary(chirps))

  # The dump is a file we wrote ourselves, so plain binary_to_term is fine here.
  defp load_dump do
    case File.read(dump_path()) do
      {:ok, bin} -> :erlang.binary_to_term(bin)
      {:error, _} -> []
    end
  end
end
