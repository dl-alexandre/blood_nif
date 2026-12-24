defmodule BloodNif.BuildTest do
  use ExUnit.Case, async: false
  alias BloodNif.Compiler
  @moduletag :tmp_dir

  defp config(dir, source) do
    path = Path.join(dir, "native/tiny")
    File.mkdir_p!(Path.join(path, "src"))

    File.write!(
      Path.join(path, "package.blood"),
      ~s(Package { name: "tiny", deps: [Dep { name: "nif" }] })
    )

    File.write!(Path.join(path, "src/tiny.blood"), "namespace tiny\n" <> source)

    %{
      module: "Elixir.Tiny",
      crate: "tiny",
      path: path,
      shim: nil,
      stage: Path.join(dir, "stage"),
      out: Path.join(dir, "out")
    }
  end

  test "builds once, then only when something changed", %{tmp_dir: dir} do
    config = config(dir, "@derive(nif.Nif) pub fn one() -> u8 { 1 }\n")
    assert {library, [{:one, [], [], _, nil}]} = Compiler.build!(config)
    artifact = Path.join(config.out, library <> ".so")
    inode = File.stat!(artifact).inode
    stamp = Compiler.stamp(config)

    assert {^library, _} = Compiler.build!(config)
    assert File.stat!(artifact).inode == inode
    refute Compiler.stale?(config, stamp)

    File.write!(
      Path.join(config.path, "src/more.blood"),
      "namespace tiny\n@derive(nif.Nif) pub fn two() -> u8 { 2 }\n"
    )

    assert Compiler.stale?(config, stamp)
    assert {newer, [{:one, _, _, _, _}, {:two, _, _, _, _}]} = Compiler.build!(config)
    assert newer != library
    assert File.ls!(config.out) == [newer <> ".so"]

    File.rm!(Path.join(config.out, newer <> ".so"))
    assert Compiler.stale?(config, Compiler.stamp(config))
    Compiler.build!(config)
    assert File.ls!(config.out) == [newer <> ".so"]
  end

  test "a compile error names the file the user edits", %{tmp_dir: dir} do
    config = config(dir, "@derive(nif.Nif) pub fn one() -> u8 { \"no\" }\n")
    message = assert_raise(Mix.Error, fn -> Compiler.build!(config) end).message
    assert message =~ "native/tiny/src/tiny.blood:2"
    refute File.exists?(config.out)
  end

  test "generic functions, services and unsupported types are refused", %{tmp_dir: dir} do
    config = config(dir, "@derive(nif.Nif) pub fn f(x: Set<u8>) { }\n")

    assert assert_raise(Mix.Error, fn -> Compiler.build!(config) end).message =~
             "tiny.f: parameter `x`"

    config =
      config(
        dir,
        "@derive(nif.Nif) pub fn now() -> u64 needs { std.sys.Clock } { std.sys.Clock.now() }\n"
      )

    assert assert_raise(Mix.Error, fn -> Compiler.build!(config) end).message =~ "need services"

    config = config(dir, "pub fn f() { }\n")

    assert assert_raise(Mix.Error, fn -> Compiler.build!(config) end).message =~
             "no function marked"
  end
end
