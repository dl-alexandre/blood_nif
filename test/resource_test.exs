defmodule BloodNif.ResourceTest do
  # Not async: it counts live values and replaces module code.
  use ExUnit.Case, async: false
  alias BloodNif.Vault, as: V

  test "state lives in Blood between calls" do
    c = V.counter()
    assert is_reference(c)
    assert V.hit(c, "a") == 1
    assert V.hit(c, "a") == 2
    assert V.hit(c, "b") == 1
    assert V.hits(c) == %{"a" => 2, "b" => 1}
    assert V.total(c) == 3
    assert V.total(V.counter()) == 0
  end

  test "constructors can fail and so can methods" do
    assert V.blob(0) == {:error, :empty}
    assert {:ok, b} = V.blob(300)
    assert V.blob_size(b) == 300
    assert V.first_or_fail(b, 252) == {:ok, 1}
    assert V.first_or_fail(b, 300) == {:error, :empty}
  end

  test "only a reference of the right type is accepted" do
    {:ok, b} = V.blob(1)

    for bad <- [b, make_ref(), nil, 1, %{total: 1}],
        do: assert_raise(ArgumentError, fn -> V.total(bad) end)
  end

  test "concurrent writers are serialised, even when locking two values" do
    a = V.counter()
    b = V.counter()

    1..64
    |> Task.async_stream(
      fn n ->
        for _ <- 1..50, do: V.hit(a, "k")
        for _ <- 1..50, do: if(rem(n, 2) == 0, do: V.drain(a, b), else: V.drain(b, a))
      end,
      max_concurrency: 16,
      timeout: 20_000
    )
    |> Stream.run()

    assert V.total(a) + V.total(b) == 64 * 50
    assert V.hits(a) == %{"k" => 64 * 50}
  end

  test "one value cannot be borrowed twice in a call" do
    c = V.counter()
    assert_raise ArgumentError, fn -> V.drain(c, c) end
    assert V.hit(c, "still usable") == 1
  end

  test "a rejected argument leaves a mutable resource unchanged and unlocked" do
    c = V.counter()
    assert V.hit(c, "") == 1
    assert_raise ArgumentError, fn -> V.hit(c, <<255>>) end
    assert V.hit(c, "a\0b") == 1
    assert V.hits(c) == %{"" => 1, "a\0b" => 1}
    assert V.total(c) == 2
  end

  @tag :new_vm
  test "the 65,537th live resource is refused without corrupting existing ones" do
    # Start with a fresh slot table and keep every reference live until after the failure.
    code = """
    alias BloodNif.Vault
    refs = for _ <- 1..65_536, do: Vault.counter()
    try do
      Vault.counter()
      raise "expected the slot table to be full"
    rescue
      e in ErlangError -> {:blood_nif, :too_many_resources} = e.original
    end
    1 = Vault.hit(hd(refs), "still usable")
    0 = Vault.total(List.last(refs))
    IO.write(length(refs))
    """

    args = ["--erl", "+S 2:2", "-pa", Application.app_dir(:blood_nif, "ebin"), "-e", code]
    assert {"65536", 0} = System.cmd("elixir", args, env: [{"ERL_FLAGS", nil}])
  end

  test "a trap mid-update poisons that value and no other" do
    c = V.counter()
    other = V.counter()

    assert {:blood_trap, _, _} =
             assert_raise(ErlangError, fn -> V.hit_then_trap(c, 0) end).original

    for _ <- 1..20 do
      error =
        Task.async(fn -> assert_raise(ErlangError, fn -> V.total(c) end) end) |> Task.await()

      assert error.original == {:blood_nif, :poisoned_resource}
    end

    assert V.total(other) == 0
  end

  test "every value borrowed by a trapped call is poisoned" do
    {a, b} = {V.counter(), V.counter()}
    assert_raise ErlangError, fn -> V.trap_two(a, b, 0) end

    for c <- [a, b] do
      error = assert_raise ErlangError, fn -> V.total(c) end
      assert error.original == {:blood_nif, :poisoned_resource}
    end
  end

  # More than the slot table holds, all of them still referenced from Erlang.
  test "a poisoned value gives its slot back" do
    poisoned =
      for _ <- 1..70_000 do
        c = V.counter()

        try do
          V.hit_then_trap(c, 0)
        rescue
          ErlangError -> c
        end
      end

    assert V.hit(V.counter(), "still room") == 1
    assert_raise ErlangError, fn -> V.total(hd(poisoned)) end
  end

  test "one process may outlive many values without collecting by hand" do
    for _ <- 1..200_000, do: V.counter()
    assert V.total(V.counter()) == 0
  end

  # The slot table holds 65,536 values, so this fails unless collection frees them.
  test "garbage collection frees values" do
    for _ <- 1..20 do
      Task.async(fn -> for _ <- 1..10_000, do: V.counter() end) |> Task.await(30_000)
    end

    assert V.total(V.counter()) == 0
  end

  test "values survive a hot upgrade to the same library and a purge" do
    c = V.counter()
    V.hit(c, "before")
    {module, binary, file} = :code.get_object_code(V)

    for _ <- 1..3 do
      assert {:module, ^module} = :code.load_binary(module, file, binary)
      :code.purge(module)
      assert V.hits(c) == %{"before" => 1}
    end
  end

  @tag :tmp_dir
  test "after an upgrade to a changed library, old values are refused and still freed", %{
    tmp_dir: dir
  } do
    old = define(dir, 1)
    assert old.version() == 1
    refs = for _ <- 1..100, do: old.new()
    assert old.get(hd(refs)) == 1

    new = define(dir, 2)
    assert new.version() == 2
    assert new.get(new.new()) == 2
    error = assert_raise ErlangError, fn -> new.get(hd(refs)) end
    assert error.original == {:blood_nif, :stale_resource}
    :code.purge(new)
    assert_raise ErlangError, fn -> new.get(List.last(refs)) end
  after
    for file <- Path.wildcard(Application.app_dir(:blood_nif, "priv/native/upgrade_probe-*.so")),
        do: File.rm(file)
  end

  defp define(dir, version) do
    File.mkdir_p!(Path.join(dir, "src"))

    File.write!(
      Path.join(dir, "package.blood"),
      ~s(Package { name: "probe", deps: [Dep { name: "nif" }] })
    )

    File.write!(Path.join(dir, "src/probe.blood"), """
    namespace probe
    @derive(nif.Resource) pub struct Value { n: u64 }
    @derive(nif.Nif) pub fn version() -> u64 { #{version} }
    @derive(nif.Nif) pub fn new() -> Value { Value { n: #{version} } }
    @derive(nif.Nif) pub fn get(v: Value) -> u64 { v.n }
    """)

    previous = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    Code.compile_string("""
    defmodule BloodNif.UpgradeProbe do
      use BloodNif, otp_app: :blood_nif, crate: "upgrade_probe", path: #{inspect(dir)}
    end
    """)

    Code.put_compiler_option(:ignore_module_conflict, previous)
    Module.concat(BloodNif, UpgradeProbe)
  end
end
