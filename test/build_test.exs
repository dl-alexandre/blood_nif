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

    # Switching between in-process libLLVM and a driver must not reuse a
    # library built with the old compiler backend.
    backend = System.get_env("BLOOD_RELEASE_CC")

    try do
      System.put_env("BLOOD_RELEASE_CC", if(backend == "libllvm", do: "clang", else: "libllvm"))
      assert Compiler.stale?(config, stamp)
    after
      if backend,
        do: System.put_env("BLOOD_RELEASE_CC", backend),
        else: System.delete_env("BLOOD_RELEASE_CC")
    end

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

  test "generated NIFs import the host API without generating C or headers", %{tmp_dir: dir} do
    config = config(dir, "@derive(nif.Nif) pub fn one() -> u8 { 1 }\n")
    {library, _} = Compiler.build!(config)
    artifact = Path.join(config.out, library <> ".so")
    assert Path.wildcard(Path.join(config.stage, "**/*.{c,h}")) == []

    # Blood can invoke versioned clang executables internally. Inspect the actual
    # link product instead of hiding unversioned drivers on PATH.
    flags = if :os.type() == {:unix, :darwin}, do: ["-u"], else: ["-D", "-u"]
    assert {imports, 0} = System.cmd("nm", flags ++ [artifact])
    assert imports =~ "enif_make_ulong"
    refute imports =~ "bnif_"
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

  test "an untested Blood is refused unless allowed" do
    assert Compiler.version_status("0.0.30", nil) == :tested
    assert {:refused, _} = Compiler.version_status("0.0.22", nil)
    assert {:refused, message} = Compiler.version_status("0.0.29", nil)
    assert message =~ "found 0.0.29"
    assert message =~ "blood toolchain install 0.0.30"
    assert message =~ "BLOOD_NIF_UNTESTED_BLOOD=1"
    assert {:untested, _} = Compiler.version_status("0.0.29", "1")
    assert {:refused, _} = Compiler.version_status(nil, "0")
  end

  test "a compiler of another version stops the build", %{tmp_dir: dir} do
    config = config(dir, "@derive(nif.Nif) pub fn one() -> u8 { 1 }\n")
    fake = Path.join(dir, "bin/blood")
    File.mkdir_p!(Path.dirname(fake))
    File.write!(fake, "#!/bin/sh\necho 'blood 9.9.9 (#0)'\n")
    File.chmod!(fake, 0o755)
    path = System.get_env("PATH")
    System.put_env("PATH", Path.dirname(fake) <> ":" <> path)

    try do
      assert assert_raise(Mix.Error, fn -> Compiler.build!(config) end).message =~ "found 9.9.9"
    after
      System.put_env("PATH", path)
    end
  end
end
