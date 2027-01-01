defmodule BloodNif.GeneratedTest do
  use ExUnit.Case, async: true
  import Bitwise
  alias BloodNif.Kitchen, as: K

  defp badarg(fun), do: assert_raise(ArgumentError, fun)

  test "the banana suite, generated" do
    for _ <- 1..1000, do: assert(K.count_byte("banana", ?a) == 3)
    assert K.count_byte("", 0) == 0
    assert K.count_byte(<<255, 0, 255>>, 255) == 2
    assert K.count_byte(:binary.copy(<<0>>, 70_000), 0) == 70_000
    for b <- [-1, 256, 1.5, :bad, 1 <<< 64], do: badarg(fn -> K.count_byte("a", b) end)
    badarg(fn -> K.count_byte([1], 1) end)
    badarg(fn -> K.count_byte(<<1::3>>, 1) end)
  end

  test "integers round trip at their limits and are refused past them" do
    for bits <- [8, 16, 32, 64] do
      unsigned = :"id_u#{bits}"
      signed = :"id_i#{bits}"
      top = (1 <<< bits) - 1
      half = 1 <<< (bits - 1)

      for v <- [0, 1, 127, 128, top], v <= top, do: assert(apply(K, unsigned, [v]) == v)
      for v <- [0, -1, 1, -half, half - 1], do: assert(apply(K, signed, [v]) == v)
      for v <- [-1, top + 1, 1.0, "1", nil], do: badarg(fn -> apply(K, unsigned, [v]) end)
      for v <- [-half - 1, half, 1.0], do: badarg(fn -> apply(K, signed, [v]) end)
    end
  end

  test "booleans and floats" do
    assert K.id_bool(true) == true
    assert K.id_bool(false) == false
    for v <- [nil, 1, :yes], do: badarg(fn -> K.id_bool(v) end)

    for v <- [0.0, -1.5, 1.7976931348623157e308, 5.0e-324], do: assert(K.id_f64(v) === v)
    assert K.id_f32(0.5) === 0.5
    badarg(fn -> K.id_f64(1) end)
    badarg(fn -> K.id_f32(1.0e300) end)
  end

  test "a non-finite result raises, since Erlang has no such float" do
    for {a, b} <- [{1.0, 0.0}, {0.0, 0.0}] do
      error = assert_raise ErlangError, fn -> K.ratio(a, b) end
      assert error.original == {:blood_nif, :non_finite_float}
    end
  end

  test "text must be UTF-8, bytes need not be" do
    assert K.greet("wörld") == "hello wörld"
    assert K.greet("a\0b") == "hello a\0b"
    assert K.own_text("") == ""
    assert K.own_text(String.duplicate("é", 5000)) == String.duplicate("é", 5000)
    badarg(fn -> K.greet(<<255>>) end)
    assert K.reversed(<<1, 2, 255>>) == <<255, 2, 1>>
    assert K.tail("banana") == "anana"
    assert K.tail("") == ""
    assert K.nothing() == :ok
  end

  test "iodata accepts nested bytes and binaries but rejects improper lists" do
    for data <- [[], "", [[], []], <<0, 255>>, ["a", [0, ["b", 255]]], [1, [2], <<3>>]] do
      assert K.flatten(data) == IO.iodata_to_binary(data)
    end

    assert K.flatten(Enum.reduce(1..10_000, [0], fn _, x -> [x] end)) == <<0>>

    for bad <- [
          1,
          [1 | 2],
          [[1 | :tail]],
          [1 | <<2>>],
          [[1 | ""]],
          [256],
          [-1],
          [1 <<< 64],
          [<<3::3>>],
          :bad
        ] do
      badarg(fn -> K.flatten(bad) end)
    end
  end

  test "a borrowed byte result survives the call that packed it" do
    assert K.drop_prefix([], 0) == {:ok, ""}
    assert K.drop_prefix([1, [0, 255]], 3) == {:ok, ""}
    assert K.drop_prefix("x", 2) == {:error, :too_short}
    assert K.drop_prefix("x", (1 <<< 64) - 1) == {:error, :too_short}
    badarg(fn -> K.drop_prefix([1 | <<2>>], 1) end)
    badarg(fn -> K.drop_prefix("x", -1) end)

    # The flattened input and the codec buffers all expire at the end of
    # their call. Keep the first result across a second large allocation.
    body = :binary.copy(<<0, 255, 1>>, 8192)
    {:ok, first} = K.drop_prefix(["header", [0, body]], 7)
    assert K.drop_prefix(<<0, body::binary>>, 2) == {:ok, K.tail(body)}
    assert first == body
  end

  test "sub-binaries retain the selected input and reject invalid ranges before slicing" do
    assert K.part("", 0, 0) == ""
    assert K.part("a\0b", 1, 2) == <<0, ?b>>
    assert K.part("abc", 3, 0) == ""
    assert K.select_part("ab", "cd", 1) == "cd"
    <<_::3, unaligned::binary-size(3), _::5>> = <<0::3, "a\0b", 0::5>>
    assert K.part(unaligned, 1, 2) == <<0, ?b>>

    input = :binary.copy("abcd", 16_384)
    sub = K.part(input, 1, 1024)
    assert sub == binary_part(input, 1, 1024)
    assert :binary.referenced_byte_size(sub) == byte_size(input)

    max = (1 <<< 64) - 1

    for {pos, size} <- [
          {0, 4},
          {2, 2},
          {4, 0},
          {3, 1},
          {-1, 1},
          {0, -1},
          {1, max},
          {max, 2},
          {0, max + 1}
        ] do
      badarg(fn -> K.part("abc", pos, size) end)
    end

    for i <- [2, 3, max], do: badarg(fn -> K.select_part("ab", "cd", i) end)
    badarg(fn -> K.part([1], 0, 1) end)
  end

  test "list-backed iodata shares the packed input limit while binary inputs stay borrowed" do
    half = :binary.copy(<<0>>, 8 * 1024 * 1024)
    assert K.combined_size(half, half, 1) == 16 * 1024 * 1024 + 1

    assert K.combined_size([half], [binary_part(half, 1, byte_size(half) - 1)], 1) ==
             16 * 1024 * 1024

    badarg(fn -> K.combined_size([half], [half], 1) end)
    badarg(fn -> K.combined_size([half, half, 0], [], 0) end)
  end

  test "local pids reject remote identifiers and non-pids" do
    assert K.local(self()) === self()
    node = "remote@invalid"
    # NEW_PID_EXT for a different node. No distribution or network required.
    remote =
      :erlang.binary_to_term(<<131, 88, 119, byte_size(node), node::binary, 1::32, 0::32, 0::32>>)

    assert node(remote) != node()
    for bad <- [remote, make_ref(), :pid, [], <<>>, 1 <<< 64], do: badarg(fn -> K.local(bad) end)
  end

  test "opaque terms return only the selected argument, unchanged" do
    for term <- [
          make_ref(),
          self(),
          fn -> :ok end,
          [1 | 2],
          <<1::1>>,
          "",
          "a\0b",
          1 <<< 100,
          %{a: {:b, 2}}
        ] do
      assert K.choose(term, nil, true) === term
      assert K.choose(:unused, term, false) === term
    end

    badarg(fn -> K.choose(:a, :b, 1) end)
  end

  test "existing atom lookup is length-aware UTF-8 and never interns a missing name" do
    for atom <- [:"", :ok, :"a\0b", :café, :東京] do
      assert K.existing(Atom.to_string(atom)) === atom
    end

    missing = "unknown_atom_#{System.unique_integer([:positive])}"

    for name <- [missing, "ok\0" <> missing, String.duplicate("x", 256), <<255>>] do
      badarg(fn -> K.existing(name) end)
      badarg(fn -> String.to_existing_atom(name) end)
    end
  end

  test "lists, tuples, options and maps" do
    assert K.sum([]) == 0
    assert K.sum([1, -2, 3]) == 2
    assert K.sum(Enum.to_list(1..100_000)) == 5_000_050_000
    badarg(fn -> K.sum([1 | 2]) end)
    badarg(fn -> K.sum([1, :two]) end)
    assert K.doubled([1, 2]) == [2, 4]
    assert K.swap({7, "x"}) == {"x", 7}
    badarg(fn -> K.swap({7, "x", 1}) end)
    assert K.triple({-1, true, 2.5}) == {-1, true, 2.5}
    assert K.half(9) == 4
    assert K.half(nil) == nil

    # Past 32 keys the VM switches to an unordered representation.
    for size <- [0, 1, 32, 33, 1000] do
      index = Map.new(1..size//1, &{"key#{&1}", [&1, -&1]})
      assert K.id_index(index) == index
      numbers = Map.new(1..size//1, &{&1 * 7919 - 3_000_000, rem(&1, 2) == 0})
      assert K.id_numbers(numbers) == numbers
    end

    badarg(fn -> K.id_index(%{atom: []}) end)
  end

  test "structs are maps and enums are atoms or tagged tuples" do
    assert K.other_color(:red) == :deep_blue
    badarg(fn -> K.other_color(:green) end)
    badarg(fn -> K.other_color({:red}) end)

    for s <- [:dot, {:circle, %{radius: 1.5}}, {:rect, 3, 4}, {:tinted, :red}],
        do: assert(K.id_shape(s) == s)

    for s <- [{:dot}, :circle, {:circle, 1.5}, {:rect, 3}, {:rect, 3, 4, 5}, {}],
        do: badarg(fn -> K.id_shape(s) end)

    scene = %{
      name: "s",
      origin: %{x: 1, y: -1},
      shapes: [:dot, {:rect, 1, 2}],
      notes: %{"b" => "2", "a" => "1"},
      blob: <<0, 255>>
    }

    assert K.shift(scene, 4) == put_in(scene.origin.x, 5)
    badarg(fn -> K.shift(Map.delete(scene, :blob), 4) end)
  end

  test "declared failures become error tuples" do
    assert K.divide(6, 3) == {:ok, 2}
    assert K.divide(1, 0) == {:error, :divide_by_zero}
    assert K.divide(1001, 1) == {:error, {:too_big, %{limit: 1000, what: "a"}}}
    assert K.divide(7, 1) == {:error, {:pair, 7, :deep_blue}}
    assert K.check(0) == :ok
    assert K.check(1) == {:error, {:refusal, %{out: "no"}}}
    assert K.check(2) == {:error, :divide_by_zero}
    assert K.check(3) == {:error, :bare}
    assert K.parse("42") == {:ok, 42}
    assert K.parse("x") == {:error, "not a number"}
  end

  test "traps raise without disturbing other callers" do
    1..400
    |> Task.async_stream(
      fn n ->
        if rem(n, 2) == 0 do
          error = assert_raise ErlangError, fn -> K.unchecked_divide(n, 0) end
          assert {:blood_trap, code, message} = error.original
          assert code > 0 and List.to_string(message) =~ "division"
        else
          assert K.unchecked_divide(n, 1) == n
          assert K.divide(n, 0) == {:error, :divide_by_zero}
        end
      end,
      max_concurrency: 16
    )
    |> Enum.each(&assert match?({:ok, _}, &1))

    assert_raise ErlangError, fn -> K.at(<<1>>, 5) end
    assert K.at(<<1>>, 0) == 1
  end

  test "packed arguments have a size limit" do
    big = :binary.copy("x", 17 * 1024 * 1024)
    assert K.count_byte(big, ?x) == byte_size(big)
    assert byte_size(K.greet(big)) == byte_size(big) + 6
    badarg(fn -> K.id_index(%{big => []}) end)
  end

  test "docs and specs come from the Blood source" do
    {K, binary, _} = :code.get_object_code(K)
    {:ok, {_, [{~c"Docs", docs}]}} = :beam_lib.chunks(binary, [~c"Docs"])
    {:docs_v1, _, _, _, _, _, entries} = :erlang.binary_to_term(docs)
    {_, _, _, %{"en" => doc}, _} = List.keyfind(entries, {:function, :count_byte, 2}, 0)
    assert doc =~ "Counts how often `b` occurs"
    assert doc =~ ~S(C:\path, #{not_interpolated})

    {:ok, specs} = Code.Typespec.fetch_specs(binary)

    spec = fn name, arity ->
      [spec] = specs |> List.keyfind({name, arity}, 0) |> elem(1)
      name |> Code.Typespec.spec_to_quoted(spec) |> Macro.to_string()
    end

    assert spec.(:count_byte, 2) == "count_byte(binary(), non_neg_integer()) :: non_neg_integer()"
    assert spec.(:check, 1) =~ ":divide_by_zero"
    assert spec.(:half, 1) == "half(non_neg_integer() | nil) :: non_neg_integer() | nil"
    assert spec.(:flatten, 1) == "flatten(iodata()) :: binary()"
    assert spec.(:part, 3) == "part(binary(), non_neg_integer(), non_neg_integer()) :: binary()"
    assert spec.(:local, 1) == "local(pid()) :: pid()"
    assert spec.(:choose, 3) == "choose(term(), term(), boolean()) :: term()"
    assert spec.(:existing, 1) == "existing(String.t()) :: atom()"
  end

  test "random terms never do worse than raise" do
    :rand.seed(:exsss, {1, 2, 3})
    functions = for {name, arity} <- K.__info__(:functions), arity > 0, do: {name, arity}

    for _ <- 1..200, {name, arity} <- functions do
      args = for _ <- 1..arity, do: junk(4)

      try do
        apply(K, name, args)
      rescue
        e in [ArgumentError, ErlangError] -> e
      end
    end
  end

  test "random scenes round trip" do
    :rand.seed(:exsss, {4, 5, 6})

    for _ <- 1..500 do
      scene = %{
        name: text(),
        origin: %{x: :rand.uniform(1000) - 500, y: :rand.uniform(1 <<< 31) - 1},
        shapes: some(fn -> shape() end),
        notes: Map.new(some(fn -> {text(), text()} end)),
        blob: :rand.bytes(:rand.uniform(400) - 1)
      }

      assert K.shift(scene, 0) == scene
    end
  end

  defp some(fun), do: for(_ <- 1..(:rand.uniform(40) - 1)//1, do: fun.())
  defp text, do: List.to_string(some(fn -> Enum.random(~c"aé\0漢 z😀") end))

  defp shape do
    Enum.random([
      :dot,
      {:circle, %{radius: :rand.normal()}},
      {:rect, :rand.uniform(1 <<< 32) - 1, 0},
      {:tinted, Enum.random([:red, :deep_blue])}
    ])
  end

  defp junk(0), do: Enum.random([nil, 0, -1, 1.5, "é", <<255>>, <<1::3>>, :dot, 1 <<< 70, self()])

  defp junk(depth) do
    case :rand.uniform(6) do
      1 -> for _ <- 1..3, do: junk(depth - 1)
      2 -> List.to_tuple(for _ <- 0..:rand.uniform(3), do: junk(depth - 1))
      3 -> [junk(depth - 1) | junk(depth - 1)]
      4 -> Map.new(~w(name origin shapes notes blob x y)a, &{&1, junk(depth - 1)})
      5 -> Map.new(1..3, fn _ -> {junk(0), junk(depth - 1)} end)
      6 -> junk(0)
    end
  end

  test "a step budget turns runaway recursion into a trap" do
    assert K.deep_guarded(100) == K.deep(100)

    for n <- [100_000, 1_000_000_000] do
      error = assert_raise ErlangError, fn -> K.deep_guarded(n) end
      assert {:blood_trap, _, message} = error.original
      assert List.to_string(message) =~ "step_budget_exceeded"
    end
  end

  @tag :new_vm
  test "+sssdcpu gives recursion more stack" do
    ebin = Application.app_dir(:blood_nif, "ebin")
    # About fifty times deeper than the default stack allows.
    code = "IO.write(BloodNif.Kitchen.deep(500_000) > 0)"
    args = ["--erl", "+S 2:2 +sssdcpu 8192", "-pa", ebin, "-e", code]
    assert {"true", 0} = System.cmd("elixir", args, env: [{"ERL_FLAGS", nil}])
  end

  test "the library exports only its entry point" do
    [library] =
      Path.wildcard(Application.app_dir(:blood_nif, "priv/native/kitchen-*.so"))

    args = if match?({_, :darwin}, :os.type()), do: ~w(-gU), else: ~w(-D --defined-only)
    {symbols, 0} = System.cmd("nm", args ++ [library])

    names =
      for line <- String.split(symbols, "\n", trim: true),
          do: line |> String.split() |> List.last()

    # musl's startup files add _init and _fini to every shared object.
    assert (names -- ["_init", "_fini"]) in [["_nif_init"], ["nif_init"]]
  end
end
