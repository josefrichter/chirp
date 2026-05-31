defmodule Chirp.Timeline do
  @moduledoc """
  The store: a GenServer that holds every chirp in memory.

  It has two halves. The **client API** (`post/1`, `list/0`) runs in the caller's
  process and just sends a message. The **server callbacks** (`init`,
  `handle_cast`, `handle_call`) run inside this process and own the state — you
  never call them directly; OTP invokes them when a message arrives. Because all
  access funnels through one process handling one message at a time, the state
  has a single owner: no locks, no races.

  State is in memory only, so a restart forgets everything. The `full` branch
  adds ETS + a dump file to survive restarts.
  """
  use GenServer

  # --- client API (runs in the caller's process; just sends a message) ---
  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)
  def post(chirp), do: GenServer.cast(__MODULE__, {:post, chirp})
  def list, do: GenServer.call(__MODULE__, :list)

  # --- server callbacks (run inside the GenServer's process; own the state) ---
  def init(_), do: {:ok, []}

  # [chirp | chirps] is Elixir's cons syntax: build a NEW list with chirp on the
  # front. Data is immutable, so we return a new list as the next state. O(1).
  def handle_cast({:post, chirp}, chirps), do: {:noreply, [chirp | chirps]}

  # Reverse on read so callers get oldest-first (we stored newest-first).
  def handle_call(:list, _from, chirps), do: {:reply, Enum.reverse(chirps), chirps}
end
