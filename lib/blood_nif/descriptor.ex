defmodule BloodNif.Descriptor do
  @moduledoc false
  # Parses and checks the text the Blood derives write (support/nif/src/nif.blood).
  #
  # A type is an atom for a scalar, or a tuple: {:option, t}, {:vec, t}, {:slice, t},
  # {:tuple, [t]}, {:map, k, v}, {:result, t, e}, {:ref, path}, {:bad, reason}.

  defstruct functions: [], structs: %{}, enums: %{}, resources: []

  @integers ~w(u8 u16 u32 u64 i8 i16 i32 i64)a
  @host_types ~w(iodata sub_binary local_pid term existing_atom)a
  @scalars ~w(unit bool f32 f64 str bytes binary)a ++ @integers ++ @host_types
  @names Map.new(@scalars, &{Atom.to_string(&1), &1})
  # bind.Pack implements pairs and triples, and the wrapper accepts up to 32 arguments.
  @max_items 32

  def parse!(text) do
    {descriptor, nil} =
      text
      |> String.split("\n", trim: true)
      |> Enum.map(&String.split(&1, "\t"))
      |> Enum.reduce({%__MODULE__{}, nil}, &line/2)
      |> close()

    %{
      descriptor
      | functions: Enum.sort_by(descriptor.functions, &{&1.name, length(&1.params), &1.path}),
        resources: descriptor.resources |> Enum.uniq() |> Enum.sort()
    }
    |> check!()
  end

  defp line(["fn", path, name, schedule, result], state) do
    {descriptor, nil} = close(state)

    fun = %{
      path: path,
      name: String.to_atom(name),
      schedule: String.to_atom(schedule),
      result: type!(result),
      params: [],
      fails: [],
      doc: nil
    }

    {descriptor, {:fn, fun}}
  end

  defp line(["param", name, convention, type], {d, {:fn, f}}) do
    param = %{name: name, convention: String.to_atom(convention), type: type!(type)}
    {d, {:fn, %{f | params: f.params ++ [param]}}}
  end

  defp line(["fail", path], {d, {:fn, f}}), do: {d, {:fn, %{f | fails: f.fails ++ [path]}}}
  defp line(["doc", text], {d, {:fn, f}}), do: {d, {:fn, %{f | doc: unescape(text)}}}

  defp line([kind, path], state) when kind in ["struct", "enum", "other"] do
    {descriptor, nil} = close(state)
    {descriptor, {String.to_atom(kind), path, []}}
  end

  defp line(["field", name, type], {d, {:struct, path, fields}}),
    do: {d, {:struct, path, fields ++ [{name, type!(type)}]}}

  defp line(["variant", name, positional], {d, {:enum, path, variants}}),
    do: {d, {:enum, path, variants ++ [{name, positional == "true", []}]}}

  defp line(["field", name, type], {d, {:enum, path, variants}}) do
    {name_, positional, fields} = List.last(variants)
    variant = {name_, positional, fields ++ [{name, type!(type)}]}
    {d, {:enum, path, List.replace_at(variants, -1, variant)}}
  end

  # A linear value must be consumed exactly once, which no term can promise.
  defp line(["linear"], {d, {_, path, _}}), do: {d, {:other, path, []}}

  defp line([kind | _], {d, {:other, _, _} = open}) when kind in ["field", "variant"],
    do: {d, open}

  defp line(["resource", path], state) do
    {descriptor, nil} = close(state)
    {%{descriptor | resources: [path | descriptor.resources]}, nil}
  end

  defp close({d, nil}), do: {d, nil}
  defp close({d, {:fn, f}}), do: {%{d | functions: [f | d.functions]}, nil}
  defp close({d, {:other, _, _}}), do: {d, nil}

  defp close({d, {:struct, path, fields}}),
    do: {%{d | structs: Map.put(d.structs, path, fields)}, nil}

  defp close({d, {:enum, path, variants}}),
    do: {%{d | enums: Map.put(d.enums, path, variants)}, nil}

  defp unescape(text),
    do: Regex.replace(~r/\\(.)/, text, fn _, c -> if c == "n", do: "\n", else: c end)

  # ---- type grammar: name | name(type,...) ----

  defp type!(text) do
    {type, ""} = type(text)
    type
  end

  defp type(text) do
    [name] = Regex.run(~r/^\w+/, text)
    rest = binary_part(text, byte_size(name), byte_size(text) - byte_size(name))

    case {name, rest} do
      {name, "(" <> rest} when name in ["bad", "ref"] ->
        [inner, rest] = String.split(rest, ")", parts: 2)
        {{String.to_atom(name), inner}, rest}

      {name, "(" <> rest} ->
        {args, rest} = args(rest, [])
        {compound(name, args), rest}

      {name, rest} ->
        {Map.fetch!(@names, name), rest}
    end
  end

  defp args(text, acc) do
    case type(text) do
      {type, "," <> rest} -> args(rest, [type | acc])
      {type, ")" <> rest} -> {Enum.reverse([type | acc]), rest}
    end
  end

  defp compound("option", [t]), do: {:option, t}
  defp compound("vec", [t]), do: {:vec, t}
  defp compound("slice", [t]), do: {:slice, t}
  defp compound("map", [k, v]), do: {:map, k, v}
  defp compound("result", [t, e]), do: {:result, t, e}
  defp compound("tuple", items), do: {:tuple, items}

  # ---- checks ----

  defp check!(d) do
    case Enum.find(
           Enum.frequencies_by(d.functions, &{&1.name, length(&1.params)}),
           &(elem(&1, 1) > 1)
         ) do
      {{name, arity}, _} ->
        paths = for f <- d.functions, f.name == name, length(f.params) == arity, do: f.path

        Mix.raise(
          "NIF #{name}/#{arity} is defined more than once: #{Enum.join(Enum.uniq(paths), ", ")}"
        )

      nil ->
        Enum.each(d.functions, &check_function!(d, &1))
        d
    end
  end

  defp check_function!(d, f) do
    refuse = fn what, reason -> Mix.raise("cannot export #{f.path}: #{what} #{reason}") end

    if length(f.params) > @max_items, do: refuse.("it", "takes more than #{@max_items} arguments")

    for p <- f.params do
      what = "parameter `#{p.name}`"

      cond do
        resource?(d, p.type) and p.convention == :move ->
          refuse.(what, "cannot be moved: Erlang still holds the reference")

        resource?(d, p.type) and f.schedule == :normal ->
          refuse.(what, "is a resource, which can wait on a lock: use nif.Nif or nif.NifIo")

        resource?(d, p.type) ->
          :ok

        p.convention == :mut ->
          refuse.(what, "is `mut`, but Erlang terms are immutable: only a nif.Resource can be")

        true ->
          with {:error, reason} <- check(d, p.type, :input, []), do: refuse.(what, reason)
      end
    end

    unless f.result == :unit or resource?(d, f.result) do
      with {:error, reason} <- check(d, f.result, :output, []), do: refuse.("its result", reason)
    end

    if f.result in [:sub_binary, :term, :local_pid] and source_indices(f) == [],
      do: refuse.("its result", "has no compatible source argument")

    for path <- f.fails do
      with {:error, reason} <- check(d, {:ref, path}, :failure, []),
           do: refuse.("failure `#{path}`", reason)
    end
  end

  def resource?(d, {:ref, path}), do: path in d.resources
  def resource?(_, _), do: false

  # Only these inputs may be selected by the result. Never index untrusted
  # argv with a word supplied by the user's function.
  def source_indices(f) do
    for {p, i} <- Enum.with_index(f.params),
        (f.result == :sub_binary and p.type in [:str, :bytes, :binary]) or
          (f.result in [:term, :local_pid] and p.type == f.result),
        do: i
  end

  defp check(_, {:bad, reason}, _, _), do: {:error, "has an unsupported type (#{reason})"}
  defp check(_, :unit, _, _), do: {:error, "holds `()`, which has no term"}
  defp check(_, {:slice, _}, :output, _), do: {:error, "is a borrowed slice: return a Vec"}
  defp check(_, {:slice, _}, _, [_ | _]), do: {:error, "holds a borrowed slice: use a Vec"}
  defp check(_, :bytes, _, [_ | _]), do: {:error, "holds a borrowed slice: use Vec<u8>"}

  defp check(_, t, _, [_ | _]) when t in @host_types,
    do: {:error, "can only use #{t} at the top level"}

  defp check(_, :iodata, :output, _), do: {:error, "can only use iodata as an argument"}

  defp check(_, t, :input, _) when t in [:existing_atom, :sub_binary],
    do: {:error, "can only use #{t} as a return value"}

  defp check(_, type, _, _) when is_atom(type), do: :ok

  defp check(d, {kind, inner}, flow, stack) when kind in [:vec, :slice],
    do: check(d, inner, flow, [kind | stack])

  defp check(d, {:option, inner}, flow, stack) do
    if nil_term?(d, inner),
      do: {:error, "holds an Option whose value could also be `nil`"},
      else: check(d, inner, flow, [:option | stack])
  end

  defp check(_, {:tuple, items}, _, _) when length(items) not in 2..3,
    do: {:error, "holds a tuple of #{length(items)} items: bind.Pack supports two or three"}

  defp check(d, {:tuple, items}, flow, stack), do: all(d, items, flow, [:tuple | stack])

  defp check(d, {:map, key, value}, flow, stack) do
    if key in [:str | @integers],
      do: check(d, value, flow, [:map | stack]),
      else: {:error, "holds a Map whose key is not a `str` or an integer"}
  end

  defp check(_, {:result, _, _}, :input, _), do: {:error, "holds a Result: pass an enum instead"}
  defp check(d, {:result, t, e}, flow, stack), do: all(d, [t, e], flow, [:result | stack])

  defp check(d, {:ref, path}, flow, stack) do
    cond do
      path in d.resources -> {:error, "holds the resource `#{path}`: pass it on its own"}
      path in stack -> {:error, "holds the recursive type `#{path}`"}
      fields = d.structs[path] -> check_fields(d, path, fields, flow, stack)
      variants = d.enums[path] -> check_variants(d, path, variants, flow, stack)
      true -> {:error, "holds `#{path}`, which is not a plain struct or enum"}
    end
  end

  # An empty struct packs to no bytes, so a list of them could claim any length.
  # As a failure it is just a name.
  defp check_fields(_, _, [], :failure, []), do: :ok
  defp check_fields(_, path, [], _, _), do: {:error, "holds the empty struct `#{path}`"}

  defp check_fields(_, path, fields, _, _) when length(fields) > @max_items,
    do: {:error, "holds `#{path}`, which has more than #{@max_items} fields"}

  defp check_fields(d, path, fields, flow, stack),
    do: all(d, Enum.map(fields, &elem(&1, 1)), flow, [path | stack])

  defp check_variants(_, path, [], _, _), do: {:error, "holds the empty enum `#{path}`"}

  defp check_variants(d, path, variants, flow, stack) do
    atoms = Enum.map(variants, &atom_name(elem(&1, 0)))

    if atoms != Enum.uniq(atoms) do
      {:error, "holds `#{path}`, whose variants share an atom name"}
    else
      Enum.reduce_while(variants, :ok, fn {_, _, fields}, :ok ->
        case fields == [] || check_fields(d, path, fields, flow, stack) do
          {:error, _} = error -> {:halt, error}
          _ -> {:cont, :ok}
        end
      end)
    end
  end

  defp all(d, types, flow, stack) do
    Enum.find_value(types, :ok, fn type ->
      with :ok <- check(d, type, flow, stack), do: nil
    end)
  end

  defp nil_term?(_, {:option, _}), do: true

  defp nil_term?(d, {:ref, path}),
    do: Enum.any?(d.enums[path] || [], &(atom_name(elem(&1, 0)) == "nil"))

  defp nil_term?(_, _), do: false

  @doc "The atom for a Blood variant or type name: `NotFound` is `not_found`."
  def atom_name(name), do: Macro.underscore(name)
end
