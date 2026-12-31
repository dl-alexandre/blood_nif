defmodule BloodNif.DescriptorTest do
  use ExUnit.Case, async: true
  alias BloodNif.Descriptor

  defp refused(text) do
    assert_raise(Mix.Error, fn -> Descriptor.parse!(text) end).message
  end

  defp param(type, extra \\ "", convention \\ "read", schedule \\ "cpu"),
    do: "fn\ta.f\tf\t#{schedule}\tunit\nparam\tx\t#{convention}\t#{type}\n" <> extra

  test "parses nested types and escaped docs" do
    text =
      "fn\ta.f\tf\tio\tresult(vec(tuple(u8,str)),str)\nparam\tm\tread\tmap(str,option(i8))\ndoc\ta\\\\n\\nb\n"

    assert %{functions: [f]} = Descriptor.parse!(text)
    assert f.schedule == :io
    assert f.result == {:result, {:vec, {:tuple, [:u8, :str]}}, :str}
    assert [%{type: {:map, :str, {:option, :i8}}}] = f.params
    assert f.doc == "a\\n\nb"
  end

  test "refuses shapes with no faithful term, naming the function and parameter" do
    message = refused(param("vec(bad(no term form))"))
    assert message =~ "a.f" and message =~ "parameter `x`" and message =~ "no term form"

    assert refused(param("option(option(u8))")) =~ "nil"
    assert refused(param("option(ref(a.E))", "enum\ta.E\nvariant\tNil\tfalse\n")) =~ "nil"
    assert refused(param("vec(unit)")) =~ "no term"
    assert refused(param("vec(bytes)")) =~ "Vec<u8>"
    assert refused(param("tuple(u8,u8,u8,u8)")) =~ "two or three"
    assert refused(param("map(f64,u8)")) =~ "key"
    assert refused(param("result(u8,u8)")) =~ "Result"

    assert refused(param("ref(a.S)", "struct\ta.S\nfield\tnext\toption(ref(a.S))\n")) =~
             "recursive"

    assert refused(param("ref(a.S)", "struct\ta.S\n")) =~ "empty struct"
    assert refused(param("ref(a.S)", "struct\ta.S\nlinear\nfield\tn\tu8\n")) =~ "plain struct"

    assert refused(param("ref(a.E)", "enum\ta.E\nvariant\tAB\tfalse\nvariant\tAb\tfalse\n")) =~
             "atom"

    assert refused(param("vec(u16)", "", "mut")) =~ "immutable"
    assert refused("fn\ta.f\tf\tcpu\tslice(u16)\n") =~ "return a Vec"
  end

  test "refuses resources where a reference cannot be honoured" do
    counter = "struct\ta.C\nfield\tn\tu64\nresource\ta.C\n"
    assert %{resources: ["a.C"]} = Descriptor.parse!(param("ref(a.C)", counter, "mut"))
    assert refused(param("ref(a.C)", counter, "move")) =~ "moved"
    assert refused(param("ref(a.C)", counter, "read", "normal")) =~ "lock"
    assert refused(param("vec(ref(a.C))", counter)) =~ "on its own"
  end

  test "refuses two functions with one name and arity" do
    assert refused("fn\ta.f\tf\tcpu\tunit\nfn\tb.f\tf\tcpu\tunit\n") =~ "a.f, b.f"
  end

  test "host values must have a matching direction and cannot escape into containers" do
    for t <- ~w(term local_pid iodata sub_binary existing_atom) do
      assert refused(param("vec(#{t})")) =~ "top level"
      assert refused("fn\ta.f\tf\tcpu\toption(#{t})\n") =~ "top level"
    end

    for t <- ~w(sub_binary existing_atom), do: assert(refused(param(t)) =~ "return")
    assert refused("fn\ta.f\tf\tcpu\tiodata\n") =~ "argument"

    for t <- ~w(term local_pid sub_binary),
        do: assert(refused("fn\ta.f\tf\tcpu\t#{t}\n") =~ "source")
  end
end
