defmodule Termite.Terminal.InputBuffer do
  @moduledoc false

  @type buffer :: binary() | nil

  @spec feed(buffer(), binary()) :: {buffer(), [binary()]}
  def feed(buffer, data) when is_binary(data) do
    {buffer, messages} =
      Enum.reduce(String.graphemes(data), {buffer, []}, fn char, {buffer, messages} ->
        case feed_char(buffer, char) do
          {buffer, nil} ->
            {buffer, messages}

          {buffer, message} ->
            {buffer, [message | messages]}
        end
      end)

    {buffer, Enum.reverse(messages)}
  end

  defp feed_char(nil, "\e") do
    {"\e", nil}
  end

  defp feed_char(nil, char) do
    {nil, char}
  end

  defp feed_char(buffer, char) do
    buffer = buffer <> char

    if complete_escape_sequence?(buffer) do
      {nil, buffer}
    else
      {buffer, nil}
    end
  end

  defp complete_escape_sequence?("\e"), do: false
  defp complete_escape_sequence?("\e["), do: false
  defp complete_escape_sequence?("\eO"), do: false

  defp complete_escape_sequence?(<<"\e[", _::binary>> = seq) do
    csi_final_byte?(:binary.last(seq))
  end

  defp complete_escape_sequence?(<<"\e]", _::binary>> = seq) do
    String.ends_with?(seq, "\a") or String.ends_with?(seq, "\e\\")
  end

  defp complete_escape_sequence?(<<"\e", _::binary>>), do: true

  defp csi_final_byte?(byte) when byte >= ?@ and byte <= ?~, do: true
  defp csi_final_byte?(_), do: false
end
