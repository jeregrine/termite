defmodule Mouse do
  alias Termite.Screen

  def start() do
    term =
      Termite.Terminal.start()
      |> Screen.alt_screen()
      |> Screen.hide_cursor()
      |> Screen.enable_mouse(mode: :click)
      |> redraw("Click or scroll mouse. Press q to quit.")

    try do
      loop(term)
    after
      cleanup(term)
    end
  end

  defp redraw(term, message) do
    term
    |> Screen.run_escape_sequence(:cursor_move, [0, 0])
    |> Screen.clear_screen()
    |> Screen.write(message)
    |> Screen.run_escape_sequence(:cursor_next_line, [2])
    |> Screen.write("Mouse mode: click | q: quit | Ctrl+C: quit")
  end

  defp loop(term) do
    case Termite.Terminal.poll_event(term) do
      {:mouse, event} ->
        message =
          "#{event.action} #{event.button} at (#{event.x}, #{event.y}) mods=#{inspect(event.modifiers)}"

        term |> redraw(message) |> loop()

      {:data, "q"} ->
        :ok

      {:data, <<3>>} ->
        :ok

      _ ->
        loop(term)
    end
  end

  defp cleanup(term) do
    term
    |> Screen.disable_mouse()
    |> Screen.show_cursor()
    |> Screen.exit_alt_screen()
    |> Screen.clear_screen()

    :ok
  end
end

Mouse.start()
