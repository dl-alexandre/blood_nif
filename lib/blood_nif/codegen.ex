defmodule BloodNif.Codegen do
  @moduledoc false
  # Turns a descriptor into the Blood export wrappers, the C adapters and the Elixir specs.

  import BloodNif.Descriptor, only: [atom_name: 1, resource?: 2]

  # Statuses past every failure index. bnif.h defines the same values.
  @badarg "0xFFFFFF01u32"
  @poisoned "0xFFFFFF02u32"
  @exhausted "0xFFFFFF03u32"

  @scalar_kinds %{
    unit: "UNIT",
    bool: "BOOL",
    f32: "F32",
    f64: "F64",
    str: "BINARY",
    bytes: "BINARY",
    binary: "BINARY"
  }

  # ---- Blood ----

  @doc "A program that prints the descriptor of every derived name."
  def describe_source(names) do
    pushes =
      for {owner, trait, short} <- names do
        if trait == "Resource",
          do: "    out.push_str(nif.Resource.resource_decl(Option<#{owner}.#{short}>.None))\n",
          else: "    out.push_str(#{owner}.#{trait}_for_#{short}())\n"
      end

    """
    namespace blood_nif_describe
    pub fn main() -> u8 needs { std.sys.Stdio } {
        let out = std.bytes.Bytes.new()
    #{pushes}    try { std.sys.Stdio.write_out(out)?; 0 } catch { std.sys.IoError { .. } => 1 }
    }
    """
  end

  # A value is boxed as a vector of one. A trap takes the vector away and leaves the slot
  # claimed by its thread, so putting an empty one back is what lets the slot be freed.
  def blood_source(d) do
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

    IO.iodata_to_binary([
      """
      namespace blood_nif_calls

      extern service Host { fn emit(ctx: u64, status: u32, data: [u8]) = "bnif_emit"; }
      """,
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
          p.mode != :packed,
          do: ", d#{p.n}: #{if p.mode == :ref, do: "u64", else: "[u8]"}"

    unpack =
      for p <- params, p.mode == :packed do
        "        let p#{p.n}: #{owned(p.type)} = bind.Pack.unpack(args, mut r)?\n"
      end

    texts =
      for p <- params, p.mode == :bytes, p.type != :bytes do
        case p.type do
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
          :mut -> "mut #{name}, "
          # A closure may only lend what it captured.
          :move when refs != [] and p.type != :bytes -> "move #{name}.clone(), "
          :move -> "move #{name}, "
          :read -> "#{name}, "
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
    pub fn bnif_call_#{i}(ctx: u64, args: [u8]#{direct}) -> u32 {
        let out: buf<u8> = std.buf.new<u8>()
        let status: u32 = try {
            let r = bind.reader(args)?
    #{unpack}        bind.finished(args, r)?
    #{texts}        #{run}
        } catch { std.Malformed { .. } => #{@badarg}, bind.TooLarge { .. } => #{@badarg} }
        provide { Host } { Host.emit(ctx, status, out.view_of()) }
        status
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

        true ->
          ["let value = #{call}", "bind.Pack.pack(value, mut out)", "0u32"]
      end

    Enum.map(lines, &[pad, &1, "\n"])
  end

  defp mode(d, p) do
    cond do
      resource?(d, p.type) -> :ref
      p.type in [:str, :bytes, :binary] -> :bytes
      true -> :packed
    end
  end

  defp owned({:slice, t}), do: blood_type({:vec, t})
  defp owned(t), do: blood_type(t)

  defp blood_type(:unit), do: "()"
  defp blood_type(:bytes), do: "[u8]"
  defp blood_type(:binary), do: "Vec<u8>"
  defp blood_type(t) when is_atom(t), do: Atom.to_string(t)
  defp blood_type({:option, t}), do: "Option<#{blood_type(t)}>"
  defp blood_type({:vec, t}), do: "Vec<#{blood_type(t)}>"
  defp blood_type({:slice, t}), do: "[#{blood_type(t)}]"
  defp blood_type({:tuple, ts}), do: "(#{Enum.map_join(ts, ", ", &blood_type/1)})"
  defp blood_type({:map, k, v}), do: "Map<#{blood_type(k)}, #{blood_type(v)}>"
  defp blood_type({:ref, path}), do: path

  # ---- C ----

  def c_source(d, module, header) do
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

    {resources, types} =
      Enum.map_reduce(d.resources, types, fn path, types ->
        {id, types} = intern(d, {:ref, path}, types)
        {{path, id}, types}
      end)

    rows = Enum.reverse(types.rows)
    indexed = Enum.with_index(functions)

    IO.iodata_to_binary([
      """
      /* Generated by blood_nif. Do not edit. */
      /* For dladdr. Must come before the first system header, which Blood's header includes. */
      #define _GNU_SOURCE
      #include "#{header}"
      #include "bnif.h"

      """,
      Enum.map(rows, &type_arrays/1),
      table(
        "const bnif_type bnif_types",
        Enum.map(rows, &type_row/1),
        "{0, 0, NULL, NULL, NULL}"
      ),
      "const int bnif_type_count = #{length(rows)};\n\n",
      table(
        "const bnif_resource_def bnif_resources",
        for {{path, id}, i} <- Enum.with_index(resources) do
          "{#{id}, \"blood_nif.v2.#{path}\", bnif_drop_#{i}, bnif_retire_#{i}}"
        end,
        "{0, NULL, NULL, NULL}"
      ),
      "const int bnif_resource_count = #{length(resources)};\n",
      "ErlNifResourceType *bnif_resource_types[#{max(length(resources), 1)}];\n",
      Enum.map(indexed, &c_call/1),
      table("static ErlNifFunc functions", Enum.map(indexed, &c_entry/1), nil),
      "\nERL_NIF_INIT(#{module}, functions, bnif_load, NULL, bnif_upgrade, NULL)\n"
    ])
  end

  defp table(name, [], placeholder), do: "#{name}[] = {#{placeholder}};\n"
  defp table(name, rows, _), do: "#{name}[] = {\n#{Enum.map(rows, &"    #{&1},\n")}};\n"

  defp intern(d, type, types) do
    if id = types.ids[type] do
      {id, types}
    else
      {kind, kids, names} = shape(d, type)
      {kids, types} = Enum.map_reduce(kids, types, &intern(d, &1, &2))
      id = length(types.rows)
      row = %{id: id, kind: kind, kids: kids, names: names}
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

  defp type_arrays(%{kids: []}), do: []

  defp type_arrays(row) do
    names =
      if row.names do
        list = Enum.map_join(row.names, ", ", &inspect/1)
        count = length(row.names)

        "static const char *const names_#{row.id}[] = {#{list}};\nstatic ERL_NIF_TERM atoms_#{row.id}[#{count}];\n"
      end

    ["static const int kids_#{row.id}[] = {#{Enum.join(row.kids, ", ")}};\n", names || []]
  end

  defp type_row(%{kids: []} = row), do: "{BNIF_#{row.kind}, 0, NULL, NULL, NULL}"

  defp type_row(row) do
    names = if row.names, do: "names_#{row.id}, atoms_#{row.id}", else: "NULL, NULL"
    "{BNIF_#{row.kind}, #{length(row.kids)}, kids_#{row.id}, #{names}}"
  end

  # Calling through the compiler's own header turns any ABI drift into a C error.
  defp c_call({{f, params, result, fails}, i}) do
    direct =
      for {{mode, _}, n} <- Enum.with_index(params), mode != :packed do
        if mode == :ref, do: ", d[#{n}].raw", else: ", d[#{n}].data, d[#{n}].size"
      end

    modes =
      Enum.map(params, fn {mode, id} ->
        "{BNIF_#{mode |> Atom.to_string() |> String.upcase()}, #{id}}"
      end)

    """

    /* #{f.path} */
    static uint32_t call_#{i}(uint64_t ctx, const unsigned char *args, size_t len, const bnif_direct *d) {
        (void)d;
        return bnif_call_#{i}(ctx, args, len#{direct});
    }
    static const bnif_param params_#{i}[] = {#{if modes == [], do: "{0, 0}", else: Enum.join(modes, ", ")}};
    static const int fails_#{i}[] = {#{if fails == [], do: "0", else: Enum.join(fails, ", ")}};
    static const bnif_fn fn_#{i} = {#{length(params)}, params_#{i}, #{result}, #{if fails == [], do: 0, else: 1}, #{length(fails)}, fails_#{i}, call_#{i}};
    static ERL_NIF_TERM nif_#{i}(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
        return bnif_invoke(env, argc, argv, &fn_#{i});
    }
    """
  end

  defp c_entry({{f, params, _, _}, i}) do
    flag =
      %{cpu: "ERL_NIF_DIRTY_JOB_CPU_BOUND", io: "ERL_NIF_DIRTY_JOB_IO_BOUND", normal: "0"}[
        f.schedule
      ]

    "{\"#{f.name}\", #{length(params)}, nif_#{i}, #{flag}}"
  end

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
