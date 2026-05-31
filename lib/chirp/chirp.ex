defmodule Chirp.Chirp do
  @moduledoc "A single chirp. Plain data — no persistence, lives only in the Timeline GenServer."

  @enforce_keys [:id, :handle, :text, :at]
  defstruct [:id, :handle, :text, :at]

  @type t :: %__MODULE__{
          id: String.t(),
          handle: String.t(),
          text: String.t(),
          at: integer()
        }

  @spec new(String.t(), String.t()) :: t()
  def new(handle, text) do
    %__MODULE__{
      id: 8 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower),
      handle: handle,
      text: text,
      at: System.system_time(:second)
    }
  end
end
