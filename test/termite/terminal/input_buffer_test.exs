defmodule Termite.Terminal.InputBufferTest do
  use ExUnit.Case, async: true

  alias Termite.Terminal.InputBuffer

  test "passes through plain characters" do
    assert {nil, ["a", "b", "c"]} = InputBuffer.feed(nil, "abc")
  end

  test "buffers incomplete escape sequences" do
    assert {"\e[", []} = InputBuffer.feed(nil, "\e[")
    assert {nil, ["\e[A"]} = InputBuffer.feed("\e[", "A")
  end

  test "buffers incomplete sgr mouse sequences" do
    assert {"\e[<0;10;5", []} = InputBuffer.feed(nil, "\e[<0;10;5")
    assert {nil, ["\e[<0;10;5M"]} = InputBuffer.feed("\e[<0;10;5", "M")
  end

  test "handles mixed plain and escape input" do
    assert {nil, ["a", "\e[A", "q"]} = InputBuffer.feed(nil, "a\e[Aq")
  end

  test "recognizes osc terminated by bell" do
    assert {nil, ["\e]0;title\a"]} = InputBuffer.feed(nil, "\e]0;title\a")
  end
end
