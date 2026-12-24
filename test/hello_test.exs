defmodule BloodNif.Hello do
  use BloodNif, otp_app: :blood_nif, crate: "hello"
  def count_byte(_, _), do: :erlang.nif_error(:unloaded)
end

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
end
