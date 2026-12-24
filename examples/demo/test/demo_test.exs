defmodule DemoTest do
  use ExUnit.Case

  test "calls into Blood" do
    assert Demo.summary([1.0, 2.0, 6.0]) == {:ok, %{count: 3, mean: 3.0, max: 6.0}}
    assert Demo.summary([]) == {:error, :empty}
  end
end
