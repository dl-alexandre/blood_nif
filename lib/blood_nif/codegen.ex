defmodule BloodNif.Codegen do
  @moduledoc false
  # Turns a descriptor into the Blood export wrappers, the BEAM adapters and the Elixir specs.

  import BloodNif.Descriptor, only: [atom_name: 1, resource?: 2]

  # Statuses past every failure index.
  @badarg "0xFFFFFF01u32"
  @poisoned "0xFFFFFF02u32"
  @exhausted "0xFFFFFF03u32"

  @scalar_kinds %{
    iodata: "BINARY",
    term: "SELECTION",
    local_pid: "SELECTION",
    sub_binary: "PART",
    existing_atom: "ATOM",
    unit: "UNIT",
    bool: "BOOL",
    f32: "F32",
    f64: "F64",
    str: "BINARY",
    bytes: "BINARY",
    binary: "BINARY"
  }

  # ---- Blood ----

  # A value is boxed as a vector of one. A trap takes the vector away and leaves the slot
  # claimed by its thread, so putting an empty one back is what lets the slot be freed.
  def blood_source(d, module) do
    {functions, types} =
      Enum.map_reduce(d.functions, %{ids: %{}, rows: []}, fn f, types ->
        {params, types} =
          Enum.map_reduce(f.params, types, fn p, types ->
            {id, types} = intern(d, p.type, types)
            {{mode(d, p), id}, types}
          end)

        {result, types} = intern(d, f.result, types)
        {fails, types} = Enum.map_reduce(f.fails, types, &intern(d, {:failure, &1}, &2))
        {{f, params, result, fails}, types}
      end)

    indexed = Enum.with_index(functions)

    calls = d.functions |> Enum.with_index() |> Enum.map(fn {f, i} -> blood_call(d, f, i) end)

    drops =
      for {path, i} <- Enum.with_index(d.resources) do
        """

        @export("bnif_drop_#{i}")
        pub fn bnif_drop_#{i}(raw: u64) { let _ = std.hot.try_box_drop<Vec<#{path}>>(raw) }

        @export("bnif_retire_#{i}")
        pub fn bnif_retire_#{i}(raw: u64) -> u32 {
            if std.hot.try_box_put<Vec<#{path}>>(raw, Vec.new<#{path}>()) is .Some(_) { return 0u32 }
            let _ = std.hot.try_box_drop<Vec<#{path}>>(raw)
            1u32
        }
        """
      end

    pointers =
      for {_, i} <- Enum.with_index(d.resources) do
        """
            @c_symbol("bnif_drop_#{i}") fn drop_#{i}() -> std.ffi.CFn<fn(u64) -> ()>
            @c_symbol("bnif_retire_#{i}") fn retire_#{i}() -> std.ffi.CFn<fn(u64) -> u32>
        """
      end

    IO.iodata_to_binary([
      """
      namespace blood_nif_calls

      extern service Calls {
      #{Enum.map(indexed, &declarations/1)}#{pointers}}

      fn module_name() -> u64 { c"#{module}".as_ptr() }

      fn register_functions(table: std.ffi.MutPtr<Function>) -> i32 needs { std.Unsafe, Calls } {
      #{Enum.map(indexed, &registration/1)}    #{length(indexed)}
      }
      """,
      resources(d.resources),
      tables(d, Enum.reverse(types.rows)),
      Enum.map(indexed, &callback/1),
      calls,
      drops
    ])
  end

  defp blood_call(d, f, i) do
    params =
      f.params
      |> Enum.with_index()
      |> Enum.map(fn {p, n} -> Map.put(p, :mode, mode(d, p)) |> Map.put(:n, n) end)

    direct =
      for p <- params,
          p.mode in [:bytes, :ref, :iodata],
          do: ", d#{p.n}: #{if p.mode == :ref, do: "u64", else: "[u8]"}"

    unpack =
      for p <- params, p.mode == :packed do
        "        let p#{p.n}: #{owned(p.type)} = bind.Pack.unpack(args, mut r)?\n"
      end

    texts =
      for p <- params, p.mode in [:bytes, :iodata, :term, :local_pid], p.type != :bytes do
        case p.type do
          :term -> "        let p#{p.n} = nif.term_at(#{p.n}, args)\n"
          :local_pid -> "        let p#{p.n} = nif.pid_at(#{p.n}, args)\n"
          :iodata -> "        let p#{p.n} = nif.Iodata { bytes: d#{p.n} }\n"
          :str -> "        let p#{p.n}: str = std.text.from_utf8_slice(d#{p.n})?\n"
          :binary -> "        let p#{p.n}: Vec<u8> = d#{p.n}.to_vec()\n"
        end
      end

    refs = Enum.filter(params, &(&1.mode == :ref))

    args =
      Enum.map_join(params, "", fn p ->
        name =
          cond do
            p.mode == :ref -> "p#{p.n}[0]"
            p.type == :bytes -> "d#{p.n}"
            true -> "p#{p.n}"
          end

        case p.convention do
          :mut ->
            "mut #{name}, "

          # A closure may only lend what it captured.
          :move when refs != [] and p.type not in [:bytes, :term, :local_pid, :iodata] ->
            "move #{name}.clone(), "

          :move ->
            "move #{name}, "

          :read ->
            "#{name}, "
        end
      end)

    run =
      Enum.reduce(Enum.reverse(refs), "run_#{i}(#{args}mut out)", fn p, body ->
        borrow = if p.convention == :mut, do: "try_with_box_mut", else: "try_with_box"
        {:ref, path} = p.type
        "std.hot.#{borrow}<Vec<#{path}>, u32>(d#{p.n}, { p#{p.n} => #{body} }) ?? #{@poisoned}"
      end)

    signature =
      Enum.map_join(params, "", fn p ->
        "#{%{read: "", mut: "mut ", move: "move "}[p.convention]}p#{p.n}: #{blood_type(p.type)}, "
      end)

    call_args =
      Enum.map_join(
        params,
        ", ",
        &"#{%{read: "", mut: "mut ", move: "move "}[&1.convention]}p#{&1.n}"
      )

    """

    priv fn run_#{i}(#{signature}mut out: buf<u8>) -> u32 {
    #{run_body(d, f, "#{f.path}(#{call_args})")}}

    @export("bnif_call_#{i}")
    pub fn bnif_call_#{i}(env: u64, argv: u64, args: [u8]#{direct}) -> u64 {
        let out: buf<u8> = std.buf.new<u8>()
        let status: u32 = try {
            let r = bind.reader(args)?
    #{unpack}        bind.finished(args, r)?
    #{texts}        #{run}
        } catch { std.Malformed { .. } => #{@badarg}, bind.TooLarge { .. } => #{@badarg} }
        provide { std.Unsafe, Beam, Loader, Calls } {
            try { finish_#{i}(env, argv, status, out.view_of())? } catch { e => error_term(env, e) }
        }
    }
    """
  end

  defp run_body(d, %{fails: []} = f, call), do: pack_result(d, f.result, call, "    ")

  defp run_body(d, f, call) do
    arms =
      for {path, status} <- Enum.with_index(f.fails, 1),
          {pattern, tag, fields} <- patterns(d, path) do
        packs = Enum.map_join(fields, "", &"bind.Pack.pack(#{&1}, mut out); ")
        "        #{pattern} => { bind.Pack.pack(#{tag}u64, mut out); #{packs}#{status}u32 },\n"
      end

    "    try {\n#{pack_result(d, f.result, call <> "?", "        ")}    } catch {\n#{arms}    }\n"
  end

  # Every failure crosses as an enum. A struct failure is an enum of one.
  defp patterns(d, path) do
    if fields = d.structs[path] do
      names = Enum.map(fields, &elem(&1, 0))
      pattern = if names == [], do: "#{path} { .. }", else: "#{path} { #{bindings(names)} }"
      [{pattern, 0, locals(names)}]
    else
      for {{name, positional, fields}, tag} <- Enum.with_index(d.enums[path]) do
        names = Enum.map(fields, &elem(&1, 0))

        cond do
          names == [] -> {"#{path}.#{name}", tag, []}
          positional -> {"#{path}.#{name}(#{Enum.join(locals(names), ", ")})", tag, locals(names)}
          true -> {"#{path}.#{name} { #{bindings(names)} }", tag, locals(names)}
        end
      end
    end
  end

  # Renamed so that a field called `out` cannot shadow the buffer.
  defp bindings(names), do: Enum.map_join(names, ", ", &"#{&1}: e_#{&1}")
  defp locals(names), do: Enum.map(names, &"e_#{&1}")

  defp pack_result(d, type, call, pad) do
    lines =
      cond do
        type == :unit ->
          [call, "0u32"]

        resource?(d, type) ->
          {:ref, path} = type

          [
            "let value: #{path} = #{call}",
            "let boxed: Vec<#{path}> = Vec.with_capacity(1)",
            "boxed.push(move value)",
            "match std.hot.try_box_new_shared<Vec<#{path}>>(move boxed) {",
            "    .Ok(raw) => { bind.Pack.pack(raw, mut out); 0u32 },",
            "    .Err(_) => #{@exhausted},",
            "}"
          ]

        type == :bytes ->
          ["let value = #{call}", "bind.Pack.pack(value.to_vec(), mut out)", "0u32"]

        type in [:term, :local_pid, :sub_binary, :existing_atom] ->
          fields =
            case type do
              :term -> ["nif.term_index(value)"]
              :local_pid -> ["nif.pid_index(value)"]
              :sub_binary -> ["value.argument", "value.offset", "value.length"]
              :existing_atom -> ["value.name"]
            end

          ["let value = #{call}"] ++
            Enum.map(fields, &"bind.Pack.pack(#{&1}, mut out)") ++ ["0u32"]

        true ->
          ["let value = #{call}", "bind.Pack.pack(value, mut out)", "0u32"]
      end

    Enum.map(lines, &[pad, &1, "\n"])
  end

  defp mode(d, p) do
    cond do
      resource?(d, p.type) -> :ref
      p.type in [:iodata, :term, :local_pid] -> p.type
      p.type in [:str, :bytes, :binary] -> :bytes
      true -> :packed
    end
  end

  defp owned({:slice, t}), do: blood_type({:vec, t})
  defp owned(t), do: blood_type(t)

  defp blood_type(:unit), do: "()"
  defp blood_type(:bytes), do: "[u8]"
  defp blood_type(:binary), do: "Vec<u8>"
  defp blood_type(:term), do: "nif.Term"
  defp blood_type(:local_pid), do: "nif.LocalPid"
  defp blood_type(:iodata), do: "nif.Iodata"
  defp blood_type(t) when is_atom(t), do: Atom.to_string(t)
  defp blood_type({:option, t}), do: "Option<#{blood_type(t)}>"
  defp blood_type({:vec, t}), do: "Vec<#{blood_type(t)}>"
  defp blood_type({:slice, t}), do: "[#{blood_type(t)}]"
  defp blood_type({:tuple, ts}), do: "(#{Enum.map_join(ts, ", ", &blood_type/1)})"
  defp blood_type({:map, k, v}), do: "Map<#{blood_type(k)}, #{blood_type(v)}>"
  defp blood_type({:ref, path}), do: path

  # The callback registered with BEAM invokes the user's function through a
  # second exported ABI boundary. A Blood trap returns there with a sentinel.
  defp callback({{f, params, result, fails}, i}) do
    mask =
      Enum.reduce(BloodNif.Descriptor.source_indices(f), 0, &Bitwise.bor(&2, Bitwise.bsl(1, &1)))

    args =
      for {{mode, id}, n} <- Enum.with_index(params), mode != :iodata do
        case mode do
          :packed -> "encode(env, argv.read_at(#{n}), #{id}, mut packed)?"
          :bytes -> "let b#{n} = binary(env, argv.read_at(#{n}))?"
          :term -> ""
          :local_pid -> "check_pid(env, argv.read_at(#{n}))?"
          :ref -> "let d#{n} = borrow(env, argv.read_at(#{n}), resource_index(#{id}), mut refs)?"
        end
      end

    lists =
      for {{:iodata, _}, n} <- Enum.with_index(params) do
        "let b#{n} = iodata(env, argv.read_at(#{n}), mut remaining)?"
      end

    args =
      if lists == [],
        do: args,
        else: args ++ ["let remaining = bind.MAX_PACK_BYTES - packed.len()" | lists]

    direct =
      for {{mode, _}, n} <- Enum.with_index(params), mode in [:bytes, :ref, :iodata] do
        if mode == :ref, do: ", d#{n}", else: ", b#{n}.data, b#{n}.size"
      end

    """
    @export("bnif_nif_#{i}")
    pub fn nif_#{i}(env: u64, argc: i32, args: u64) -> u64 {
        provide { std.Unsafe, Beam, Loader, Calls } {
            if argc != #{length(params)} { return Beam.badarg(env) }
            try { invoke_#{i}(env, std.ffi.Ptr.from_raw<u64>(args))? } catch { e => error_term(env, e) }
        }
    }

    fn invoke_#{i}(env: u64, argv: std.ffi.Ptr<u64>) -> u64 needs { std.Unsafe, Beam, Loader, Calls } fails { Problem } {
        let packed: buf<u8> = std.buf.new<u8>()
        let refs = Vec.new<u64>()
        #{Enum.join(args, "\n        ")}
        if !lock_all(mut refs) { unlock_all(refs, false); fail Problem.Poisoned }
        let returned = Calls.call_#{i}(env, argv.raw(), packed.view_of()#{direct})
        let code = Beam.trap_code()
        if code != 0 {
            let error = trap_term(env, code)
            unlock_all(refs, true)
            return Beam.raise_error(env, error)
        }
        unlock_all(refs, false)
        returned
    }

    fn finish_#{i}(env: u64, argv: u64, status: u32, data: [u8]) -> u64 needs { std.Unsafe, Beam, Loader, Calls } fails { Problem } {
        let id: u32 = match status {
            0 => #{result}
            #{for {id, status} <- Enum.with_index(fails, 1), do: "#{status} => #{id}\n            "}#{@badarg} => fail Problem.Badarg
            #{@poisoned} => fail Problem.Poisoned
            #{@exhausted} => fail Problem.Exhausted
            _ => fail Problem.MalformedResult
        }
        let term = result_term(env, id, data, argv, #{mask})?
        if status != 0 { return Beam.tuple(env, [Beam.atom(env, c"error"), term], 2) }
        #{if fails != [] and f.result != :unit, do: ~s|Beam.tuple(env, [Beam.atom(env, c"ok"), term], 2)|, else: "term"}
    }
    """
  end

  defp declarations({{_f, params, _, _}, i}) do
    direct =
      for {{mode, _}, n} <- Enum.with_index(params), mode in [:bytes, :ref, :iodata] do
        if mode == :ref, do: ", d#{n}: u64", else: ", ptr#{n}: u64, size#{n}: u64"
      end

    """
        @c_symbol("bnif_nif_#{i}") fn addr_#{i}() -> std.ffi.CFn<fn(u64, i32, u64) -> u64>
        fn call_#{i}(env: u64, argv: u64, args: [u8]#{direct}) -> u64 = "bnif_call_#{i}"
    """
  end

  defp registration({{f, params, _, _}, i}) do
    flag = %{cpu: 1, io: 2, normal: 0}[f.schedule]

    """
        table.write_at(#{i}, Function { name: c"#{f.name}".as_ptr(), arity: #{length(params)}, pad: 0, callback: Calls.addr_#{i}().raw(), flags: #{flag}, reserved: 0 })
    """
  end

  defp resources(paths) do
    opens =
      for {path, i} <- Enum.with_index(paths) do
        """
            let r#{i} = Beam.open_type(env, 0, c"blood_nif.v2.#{path}", Loader.dtor_addr().raw(), 3, 0)
            if r#{i} == 0 { Beam.free(table); return 2i32 }
            std.ffi.MutPtr.from_raw<u64>(table).write_at(#{i}, r#{i})
        """
      end

    pairs =
      for {_, i} <- Enum.with_index(paths),
          do: "        #{i} => (Calls.drop_#{i}().raw(), Calls.retire_#{i}().raw())\n"

    """
    fn open_types(env: u64, data: u64) -> i32 needs { std.Unsafe, Loader, Beam } {
        let table = Beam.allocate(#{max(length(paths), 1) * 8})
        if table == 0 { return 1i32 }
    #{opens}    std.ffi.MutPtr.from_raw<u64>(data).write(table)
        0i32
    }

    fn resource_callbacks(index: u64) -> (u64, u64) needs { Calls } {
        match index {
    #{pairs}        _ => (0u64, 0u64)
        }
    }
    """
  end

  defp tables(d, rows) do
    kinds =
      for row <- rows, do: "        #{row.id} => #{kind(d, row)}\n"

    children =
      for %{kids: [_ | _] = kids, id: id} <- rows do
        "        #{id} => [#{Enum.map_join(kids, ", ", &"#{&1}u32")}][index]\n"
      end

    labels =
      for %{names: names, id: id} <- rows, names != nil do
        cases =
          for {name, i} <- Enum.with_index(names), do: ~s|#{i} => Beam.atom(env, c"#{name}"), |

        "        #{id} => match index { #{cases}_ => 0u64 }\n"
      end

    """
    fn kind(id: u32) -> Kind {
        match id {
    #{kinds}        _ => .Invalid
        }
    }

    fn child(id: u32, index: u64) -> u32 {
        match id {
    #{children}        _ => std.u32.MAX
        }
    }

    fn label(env: u64, id: u32, index: u64) -> u64 needs { Beam } {
        match id {
    #{labels}        _ => 0u64
        }
    }
    """
  end

  defp kind(_, %{kind: "U8"}), do: ".Byte"
  defp kind(_, %{kind: "U64"}), do: ".Unsigned(std.u64.MAX)"
  defp kind(_, %{kind: "I64"}), do: ".Signed(std.i64.MIN, std.i64.MAX)"

  defp kind(_, %{kind: "U" <> bits}) when bits in ~w(16 32),
    do: ".Unsigned(std.u#{bits}.MAX.to_u64())"

  defp kind(_, %{kind: "I" <> bits}) when bits in ~w(8 16 32),
    do: ".Signed(std.i#{bits}.MIN.to_i64(), std.i#{bits}.MAX.to_i64())"

  defp kind(d, %{kind: "RESOURCE", names: nil, path: path}),
    do: ".Box(#{Enum.find_index(d.resources, &(&1 == path))})"

  defp kind(_, %{kind: kind, kids: kids}) when kind in ~w(STRUCT TUPLE ENUM),
    do: ".#{String.capitalize(kind)}(#{length(kids)})"

  defp kind(_, %{kind: kind, kids: []}), do: ".#{String.capitalize(kind)}"

  defp kind(_, %{kind: kind, kids: kids}),
    do: ".#{String.capitalize(kind)}(#{Enum.join(kids, ", ")})"

  defp intern(d, type, types) do
    if id = types.ids[type] do
      {id, types}
    else
      {kind, kids, names} = shape(d, type)
      {kids, types} = Enum.map_reduce(kids, types, &intern(d, &1, &2))
      id = length(types.rows)

      row = %{
        id: id,
        kind: kind,
        kids: kids,
        names: names,
        path: if(kind == "RESOURCE", do: elem(type, 1))
      }

      {id, %{ids: Map.put(types.ids, type, id), rows: [row | types.rows]}}
    end
  end

  defp shape(_, {:option, t}), do: {"OPTION", [t], nil}
  defp shape(_, {kind, t}) when kind in [:vec, :slice], do: {"LIST", [t], nil}
  defp shape(_, {:tuple, ts}), do: {"TUPLE", ts, nil}
  defp shape(_, {:map, k, v}), do: {"MAP", [k, v], nil}
  defp shape(_, {:result, t, e}), do: {"RESULT", [t, e], nil}

  defp shape(_, {:fields, fields}),
    do: {"STRUCT", Enum.map(fields, &elem(&1, 1)), Enum.map(fields, &elem(&1, 0))}

  defp shape(d, {:failure, path}) do
    if fields = d.structs[path],
      do: {"ENUM", [payload(false, fields)], [atom_name(short(path))]},
      else: shape(d, {:ref, path})
  end

  defp shape(d, {:ref, path} = type) do
    cond do
      resource?(d, type) -> {"RESOURCE", [], nil}
      fields = d.structs[path] -> shape(d, {:fields, fields})
      true -> enum_shape(d.enums[path])
    end
  end

  defp shape(_, scalar),
    do:
      {Map.get_lazy(@scalar_kinds, scalar, fn -> scalar |> Atom.to_string() |> String.upcase() end),
       [], nil}

  defp enum_shape(variants) do
    {"ENUM", for({_, positional, fields} <- variants, do: payload(positional, fields)),
     for({name, _, _} <- variants, do: atom_name(name))}
  end

  defp payload(_, []), do: :unit
  defp payload(true, fields), do: {:tuple, Enum.map(fields, &elem(&1, 1))}
  defp payload(false, fields), do: {:fields, fields}

  defp short(path), do: path |> String.split(".") |> List.last()

  # ---- Elixir ----

  @doc "What the Elixir side needs, as plain terms that can be stored with a prebuilt NIF."
  def stubs(d) do
    for f <- d.functions do
      ok = spec(d, f.result)

      result =
        case f.fails do
          [] ->
            ok

          fails ->
            ok = if ok == :ok, do: :ok, else: {:ok, ok}
            reasons = Enum.map(fails, &spec(d, {:failure, &1}))
            union([ok, {:error, union(reasons)}])
        end

      {f.name, Enum.map(f.params, &String.to_atom(&1.name)),
       Enum.map(f.params, &spec(d, &1.type)), result, f.doc}
    end
  end

  defp spec(_, :unit), do: :ok
  defp spec(_, :term), do: quote(do: term())
  defp spec(_, :local_pid), do: quote(do: pid())
  defp spec(_, :iodata), do: quote(do: iodata())
  defp spec(_, :sub_binary), do: quote(do: binary())
  defp spec(_, :existing_atom), do: quote(do: atom())
  defp spec(_, :bool), do: quote(do: boolean())
  defp spec(_, t) when t in [:f32, :f64], do: quote(do: float())
  defp spec(_, :str), do: quote(do: String.t())
  defp spec(_, t) when t in [:bytes, :binary], do: quote(do: binary())
  defp spec(_, t) when t in [:u8, :u16, :u32, :u64], do: quote(do: non_neg_integer())
  defp spec(_, t) when is_atom(t), do: quote(do: integer())
  defp spec(d, {:option, t}), do: union([spec(d, t), nil])
  defp spec(d, {kind, t}) when kind in [:vec, :slice], do: [spec(d, t)]
  defp spec(d, {:tuple, ts}), do: tuple(Enum.map(ts, &spec(d, &1)))
  defp spec(d, {:result, t, e}), do: union([{:ok, spec(d, t)}, {:error, spec(d, e)}])

  defp spec(d, {:map, k, v}),
    do: {:%{}, [], [{quote(do: optional(unquote(spec(d, k)))), spec(d, v)}]}

  defp spec(d, {:fields, fields}),
    do: {:%{}, [], for({n, t} <- fields, do: {String.to_atom(n), spec(d, t)})}

  defp spec(d, {:failure, path}) do
    if fields = d.structs[path],
      do: variant_spec(d, {short(path), false, fields}),
      else: spec(d, {:ref, path})
  end

  defp spec(d, {:ref, path} = type) do
    cond do
      resource?(d, type) -> quote(do: reference())
      fields = d.structs[path] -> spec(d, {:fields, fields})
      true -> union(Enum.map(d.enums[path], &variant_spec(d, &1)))
    end
  end

  defp variant_spec(_, {name, _, []}), do: String.to_atom(atom_name(name))

  defp variant_spec(d, {name, true, fields}),
    do: tuple([String.to_atom(atom_name(name)) | Enum.map(fields, &spec(d, elem(&1, 1)))])

  defp variant_spec(d, {name, false, fields}),
    do: {String.to_atom(atom_name(name)), spec(d, {:fields, fields})}

  defp tuple([a, b]), do: {a, b}
  defp tuple(items), do: {:{}, [], items}
  defp union(types), do: types |> Enum.reverse() |> Enum.reduce(&{:|, [], [&1, &2]})
end
