defmodule BloodNif.HelloTest do
  use ExUnit.Case
  import BloodNif.Hello

  test "repeated dirty calls" do
    for _ <- 1..1000, do: assert(count_byte("banana", ?a) == 3)
  end

  test "raw bytes and empty input" do
    assert count_byte("", 0) == 0
    assert count_byte(<<255, 0, 255>>, 255) == 2
    assert count_byte(:binary.copy(<<0>>, 70000), 0) == 70000
  end

  test "rejects invalid terms before narrowing the byte" do
    for b <- [-1, 256, 1.5, :bad, 4_294_967_296] do
      assert_raise ArgumentError, fn -> count_byte("a", b) end
    end

    assert_raise ArgumentError, fn -> count_byte([1], 1) end
  end

  test "accepts sub-binaries and rejects bitstrings" do
    <<_::3, rest::binary-size(6), _::5>> = <<0::3, "banana", 0::5>>
    assert count_byte(rest, ?a) == 3
    assert_raise ArgumentError, fn -> count_byte(<<1::3>>, 1) end
  end

  test "a trap raises, and the next call on the same thread is clean" do
    for _ <- 1..100 do
      error = assert_raise ErlangError, fn -> divide(1, 0) end
      assert {:blood_trap, code, message} = error.original
      assert code > 0
      assert List.to_string(message) =~ "division"
      assert divide(9, 3) == 3
    end
  end

  test "concurrent callers do not see each other's traps" do
    1..200
    |> Task.async_stream(fn n ->
      if rem(n, 2) == 0,
        do: assert_raise(ErlangError, fn -> divide(n, 0) end),
        else: assert(divide(n, 1) == n)
    end)
    |> Enum.each(&assert match?({:ok, _}, &1))
  end

  test "hot upgrade and purge keep working" do
    {module, binary, file} = :code.get_object_code(BloodNif.Hello)

    for _ <- 1..5 do
      assert {:module, ^module} = :code.load_binary(module, file, binary)
      assert count_byte("banana", ?a) == 3
      :code.purge(module)
      assert count_byte("banana", ?a) == 3
    end
  end
end
