# Calls the test NIFs many times, then exits so that LeakSanitizer reports what they left behind.
# `clean` never traps and must leave nothing. `trap` shows what a trap costs.
alias BloodNif.{Kitchen, Vault}
[mode] = System.argv()

work = fn
  "clean" ->
    scene = %{
      name: String.duplicate("n", 5000),
      origin: %{x: 1, y: 2},
      shapes: [:dot, {:rect, 1, 2}],
      notes: Map.new(1..50, &{"k#{&1}", "v"}),
      blob: <<0::80_000>>
    }

    ^scene = Kitchen.shift(scene, 0)
    <<0, 255>> = Kitchen.flatten([[0], <<255>>])
    {:ok, <<0, 255>>} = Kitchen.drop_prefix([[1, 0], <<255>>], 1)
    {:error, :too_short} = Kitchen.drop_prefix([], 1)
    <<0>> = Kitchen.part("a\0b", 1, 1)
    pid = self()
    ^pid = Kitchen.local(pid)
    ^scene = Kitchen.choose(nil, scene, false)
    :ok = Kitchen.existing("ok")
    [] = Kitchen.sum([]) |> List.wrap() |> Enum.reject(&(&1 == 0))
    _ = Kitchen.doubled(Enum.to_list(1..5000))
    _ = Kitchen.id_index(%{"a" => [1, 2], "b" => []})
    {:error, _} = Kitchen.divide(5000, 1)
    {:error, _} = Kitchen.parse("x")
    {:ok, blob} = Vault.blob(50_000)
    50_000 = Vault.blob_size(blob)
    {:error, :empty} = Vault.first_or_fail(blob, 50_000)
    counter = Vault.counter()
    for key <- ~w(a b c), do: Vault.hit(counter, key)

    for bad <- [
          fn -> Kitchen.greet(<<255>>) end,
          fn -> Kitchen.shift(%{scene | blob: 1}, 0) end,
          fn -> Kitchen.part("a", 1, 1) end,
          fn -> Kitchen.flatten([1 | 2]) end,
          fn -> Kitchen.existing("missing\0atom") end,
          fn -> Kitchen.local(:pid) end
        ] do
      try do
        bad.()
      rescue
        ArgumentError -> :ok
      end
    end

  "trap" ->
    counter = Vault.counter()
    Vault.hit(counter, String.duplicate("k", 5000))

    for bad <- [
          fn -> Vault.hit_then_trap(counter, 0) end,
          fn -> Kitchen.at(<<0::80_000>>, 1_000_000) end
        ] do
      try do
        bad.()
      rescue
        ErlangError -> :ok
      end
    end
end

# A process of its own, so its references are gone before the VM exits.
for _ <- 1..200, do: Task.await(Task.async(fn -> work.(mode) end))
Process.sleep(200)
