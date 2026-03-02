defmodule Termite.Terminal do
  @moduledoc """
  This module provides an interface for interacting with the terminal specified.
  """
  defstruct [:adapter, :reader, :size]

  @doc """
  Start the terminal.

  ## Options

   * `:adapter` - determines the adapter to use. Defaults to `Termite.Terminal.PrimTTY`
     on OTP 27 and below. On OTP 28 and above, defaults to `Termite.Terminal.DirectTTY`
     on Unix and falls back to `Termite.Terminal.Shell` if unavailable or elsewhere.

  All other options are passed directly to the adapter.
  """
  def start(opts \\ []) do
    {adapter, opts} = Keyword.pop(opts, :adapter, default_adapter())
    {adapter, term} = start_adapter(adapter, opts)
    {:ok, ref} = adapter.reader(term)
    resize(%__MODULE__{reader: ref, adapter: {adapter, term}})
  end

  @doc """
  Write a string to the terminal.

  See `Termite.Screen` and `Termite.Style` for documentation on escape codes.
  """
  def write(state, str) do
    %{adapter: {adapter, term}} = state
    {:ok, term} = adapter.write(term, str)
    %{state | adapter: {adapter, term}}
  end

  @doc """
  Update the size of the terminal.
  """
  def resize(state) do
    %{adapter: {adapter, term}} = state
    %{state | size: adapter.resize(term)}
  end

  @doc """
  Wait for input from the terminal.
  """
  def poll(state, timeout \\ :infinity) do
    %{reader: ref} = state

    receive do
      {^ref, message} -> message
    after
      timeout -> :timeout
    end
  end

  @doc """
  Wait for input and parse known events.

  This is equivalent to `poll/2 |> Termite.Input.parse/1`.
  """
  def poll_event(state, timeout \\ :infinity) do
    state
    |> poll(timeout)
    |> Termite.Input.parse()
  end

  defp start_adapter(adapter, opts) do
    case adapter.start(opts) do
      {:ok, term} ->
        {adapter, term}

      {:error, _reason} when adapter == Termite.Terminal.DirectTTY ->
        start_adapter(Termite.Terminal.Shell, opts)

      {:error, reason} ->
        raise "failed to start adapter #{inspect(adapter)}: #{inspect(reason)}"
    end
  end

  defp default_adapter() do
    otp = String.to_integer(System.otp_release())

    cond do
      otp >= 28 and match?({:unix, _}, :os.type()) ->
        Termite.Terminal.DirectTTY

      otp >= 28 ->
        Termite.Terminal.Shell

      true ->
        Termite.Terminal.PrimTTY
    end
  end
end
