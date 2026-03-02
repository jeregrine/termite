defmodule Termite.Terminal.DirectTTY do
  @moduledoc """
  A direct `/dev/tty` adapter.

  This adapter opens the TTY directly, switches it to raw mode via `stty`,
  and reads bytes from `/dev/tty` without going through the shell user driver.
  """

  @behaviour Termite.Terminal.Adapter

  alias Termite.Terminal.Adapter

  defmodule Reader do
    use GenServer

    defstruct [:parent, :read_device]

    def start_link(parent, read_device) do
      state = %__MODULE__{parent: parent, read_device: read_device}
      GenServer.start_link(__MODULE__, state)
    end

    def init(%__MODULE__{} = state) do
      {:ok, state, {:continue, :poll}}
    end

    def handle_continue(:poll, %__MODULE__{} = state) do
      case :file.read(state.read_device, 1) do
        {:ok, data} ->
          send(state.parent, {:data, data})
          {:noreply, state, {:continue, :poll}}

        :eof ->
          Process.sleep(10)
          {:noreply, state, {:continue, :poll}}

        {:error, :terminated} ->
          {:stop, :normal, state}

        {:error, :ebadf} ->
          {:stop, :normal, state}

        {:error, _} ->
          Process.sleep(10)
          {:noreply, state, {:continue, :poll}}
      end
    end
  end

  defmodule Winch do
    @behaviour :gen_event

    defstruct [:parent, :ref]

    def init(%__MODULE__{} = state) do
      {:ok, state}
    end

    def handle_call(_, %__MODULE__{} = state) do
      {:ok, :ok, state}
    end

    def handle_event(:sigwinch, %__MODULE__{} = state) do
      send(state.parent, {state.ref, {:signal, :winch}})
      {:ok, state}
    end

    def handle_event(_, %__MODULE__{} = state) do
      {:ok, state}
    end

    def handle_info(_, %__MODULE__{} = state) do
      {:ok, state}
    end

    def terminate(_, _) do
      :ok
    end

    def code_change(_, %__MODULE__{} = state, _) do
      {:ok, state}
    end
  end

  defmodule Server do
    use GenServer

    alias Termite.Terminal.DirectTTY.{Reader, Winch}

    defstruct [
      :buffer,
      :owner,
      :owner_mon,
      :parent,
      :reader,
      :read_device,
      :ref,
      :stty_state,
      :winch_handler,
      :write_device
    ]

    @escape_timeout 50

    def start_link(parent) do
      GenServer.start(__MODULE__, parent)
    end

    def ref(pid) do
      GenServer.call(pid, :ref)
    end

    def write(pid, str) do
      GenServer.call(pid, {:write, str})
    end

    def init(parent) do
      owner = parent
      owner_mon = Process.monitor(owner)
      ref = make_ref()

      case ensure_unix() do
        :ok ->
          init_tty(parent, owner, owner_mon, ref)

        {:error, reason} ->
          {:stop, reason}
      end
    end

    def handle_call(:ref, _from, %__MODULE__{} = state) do
      {:reply, state.ref, state}
    end

    def handle_call({:write, str}, _from, %__MODULE__{} = state) do
      result = :file.write(state.write_device, IO.iodata_to_binary(str))
      {:reply, result, state}
    end

    def handle_info({:DOWN, mon, :process, owner, _reason}, %__MODULE__{} = state)
        when mon == state.owner_mon and owner == state.owner do
      {:stop, :normal, state}
    end

    def handle_info(:timeout, %__MODULE__{buffer: nil} = state) do
      {:noreply, state}
    end

    def handle_info(:timeout, %__MODULE__{buffer: buffer} = state) do
      send(state.parent, {state.ref, {:data, buffer}})
      {:noreply, %{state | buffer: nil}}
    end

    def handle_info({:data, data}, %__MODULE__{} = state) when is_binary(data) do
      {buffer, messages} = Termite.Terminal.InputBuffer.feed(state.buffer, data)
      state = %{state | buffer: buffer}

      Enum.each(messages, fn message ->
        send(state.parent, {state.ref, {:data, message}})
      end)

      if state.buffer == nil do
        {:noreply, state}
      else
        {:noreply, state, @escape_timeout}
      end
    end

    def handle_info({:data, data}, %__MODULE__{} = state) do
      send(state.parent, {state.ref, {:data, to_string(data)}})
      {:noreply, state}
    end

    def terminate(_reason, %__MODULE__{} = state) do
      teardown(state)
      :ok
    end

    defp init_tty(parent, owner, owner_mon, ref) do
      case open_tty(:read) do
        {:ok, read_device} ->
          case open_tty(:write) do
            {:ok, write_device} ->
              init_tty_mode(parent, owner, owner_mon, ref, read_device, write_device)

            {:error, reason} ->
              close_tty(read_device)
              {:stop, reason}
          end

        {:error, reason} ->
          {:stop, reason}
      end
    end

    defp init_tty_mode(parent, owner, owner_mon, ref, read_device, write_device) do
      case save_stty() do
        {:ok, stty_state} ->
          case set_raw_stty() do
            :ok ->
              init_signals(parent, owner, owner_mon, ref, read_device, write_device, stty_state)

            {:error, reason} ->
              close_tty(read_device)
              close_tty(write_device)
              {:stop, reason}
          end

        {:error, reason} ->
          close_tty(read_device)
          close_tty(write_device)
          {:stop, reason}
      end
    end

    defp init_signals(parent, owner, owner_mon, ref, read_device, write_device, stty_state) do
      :os.set_signal(:sigwinch, :handle)
      winch_handler = {Winch, ref}
      winch = %Winch{parent: parent, ref: ref}

      case :gen_event.add_handler(:erl_signal_server, winch_handler, winch) do
        :ok ->
          init_reader(
            parent,
            owner,
            owner_mon,
            ref,
            read_device,
            write_device,
            stty_state,
            winch_handler
          )

        {:error, reason} ->
          restore_stty(stty_state)
          close_tty(read_device)
          close_tty(write_device)
          {:stop, reason}
      end
    end

    defp init_reader(
           parent,
           owner,
           owner_mon,
           ref,
           read_device,
           write_device,
           stty_state,
           winch_handler
         ) do
      case Reader.start_link(self(), read_device) do
        {:ok, reader} ->
          state = %__MODULE__{
            owner: owner,
            owner_mon: owner_mon,
            parent: parent,
            reader: reader,
            read_device: read_device,
            ref: ref,
            stty_state: stty_state,
            winch_handler: winch_handler,
            write_device: write_device
          }

          {:ok, state}

        {:error, reason} ->
          uninstall_winch(winch_handler)
          restore_stty(stty_state)
          close_tty(read_device)
          close_tty(write_device)
          {:stop, reason}
      end
    end

    defp teardown(state) do
      if is_pid(state.reader) and Process.alive?(state.reader) do
        Process.exit(state.reader, :normal)
      end

      uninstall_winch(state.winch_handler)
      restore_stty(state.stty_state)
      close_tty(state.read_device)
      close_tty(state.write_device)

      :ok
    end

    defp ensure_unix() do
      case :os.type() do
        {:unix, _} -> :ok
        _ -> {:error, :enotsup}
      end
    end

    defp open_tty(mode) do
      options =
        case mode do
          :read -> [:binary, :raw, :read]
          :write -> [:binary, :raw, :write]
        end

      :file.open(~c"/dev/tty", options)
    end

    defp close_tty(:undefined), do: :ok
    defp close_tty(nil), do: :ok

    defp close_tty(device) do
      _ = :file.close(device)
      :ok
    end

    defp save_stty() do
      case System.cmd("sh", ["-c", "stty -g </dev/tty"], stderr_to_stdout: true) do
        {state, 0} -> {:ok, String.trim(state)}
        {_output, _status} -> {:error, :stty_save_failed}
      end
    end

    defp set_raw_stty() do
      case System.cmd("sh", ["-c", "stty raw -echo </dev/tty"], stderr_to_stdout: true) do
        {_output, 0} -> :ok
        {_output, _status} -> {:error, :stty_raw_failed}
      end
    end

    defp restore_stty(nil), do: :ok
    defp restore_stty(""), do: :ok

    defp restore_stty(state) do
      quoted = String.replace(state, "'", "'\\''")
      _ = System.cmd("sh", ["-c", "stty '#{quoted}' </dev/tty"], stderr_to_stdout: true)
      :ok
    end

    defp uninstall_winch(nil), do: :ok

    defp uninstall_winch(handler) do
      _ = :gen_event.delete_handler(:erl_signal_server, handler, :ok)
      :ok
    end
  end

  defstruct [:pid, :ref]

  @impl Adapter
  def start(_opts \\ []) do
    with :ok <- available?(),
         {:ok, pid} <- Server.start_link(self()) do
      terminal = %__MODULE__{pid: pid, ref: Server.ref(pid)}
      {:ok, terminal}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @impl Adapter
  def reader(%__MODULE__{} = terminal) do
    {:ok, terminal.ref}
  end

  @impl Adapter
  def resize(%__MODULE__{}) do
    %{width: io_columns(), height: io_rows()}
  end

  @impl Adapter
  def write(%__MODULE__{} = terminal, str) do
    case Server.write(terminal.pid, str) do
      :ok -> {:ok, terminal}
      {:error, reason} -> {:error, reason}
    end
  end

  defp io_columns() do
    case :io.columns() do
      {:ok, cols} -> cols
      _ -> 80
    end
  end

  defp io_rows() do
    case :io.rows() do
      {:ok, rows} -> rows
      _ -> 24
    end
  end

  defp available?() do
    case :os.type() do
      {:unix, _} ->
        case :file.open(~c"/dev/tty", [:read]) do
          {:ok, device} ->
            :ok = :file.close(device)

            if stty_available?() do
              :ok
            else
              {:error, :enotsup}
            end

          {:error, _} ->
            {:error, :enotsup}
        end

      _ ->
        {:error, :enotsup}
    end
  end

  defp stty_available?() do
    case System.cmd("sh", ["-c", "stty -g </dev/tty"], stderr_to_stdout: true) do
      {_output, 0} -> true
      _ -> false
    end
  end
end
