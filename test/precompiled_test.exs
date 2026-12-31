defmodule BloodNif.PrecompiledTest do
  # Not async: it sets environment variables and writes the checksum file.
  use ExUnit.Case, async: false
  alias BloodNif.Precompiled

  @module BloodNif.PrebuiltProbe
  @checksum "checksum-Elixir.BloodNif.PrebuiltProbe.term"

  setup do
    Mix.shell(Mix.Shell.Process)
    cpu = System.get_env("BLOOD_CPU")

    on_exit(fn ->
      if cpu, do: System.put_env("BLOOD_CPU", cpu), else: System.delete_env("BLOOD_CPU")
      Mix.shell(Mix.Shell.IO)
      System.delete_env("BLOOD_NIF_BUILD")
      System.delete_env("BLOOD_NIF_CACHE_DIR")
      File.rm(@checksum)

      for f <- Path.wildcard(Application.app_dir(:blood_nif, "priv/native/prebuilt-*.so")),
          do: File.rm(f)
    end)
  end

  defp define(base_url, version \\ "1.2.3") do
    Code.put_compiler_option(:ignore_module_conflict, true)

    Code.compile_string("""
    defmodule #{inspect(@module)} do
      use BloodNif, otp_app: :blood_nif, crate: "prebuilt", path: "test/native/kitchen",
        precompiled: [version: #{inspect(version)}, base_url: #{inspect(base_url)}]
    end
    """)

    Module.concat([@module])
  after
    Code.put_compiler_option(:ignore_module_conflict, false)
  end

  defp message(fun), do: assert_raise(Mix.Error, fun).message

  # Linux compiles the whole kitchen twice, once for the host and once for
  # generic CPUs. A single cold build can exceed ExUnit's default timeout.
  @tag timeout: 300_000
  @tag :tmp_dir
  test "package, checksum, install and refuse tampering", %{tmp_dir: dir} do
    url = "file://" <> dir
    System.put_env("BLOOD_NIF_CACHE_DIR", Path.join(dir, "cache"))
    assert message(fn -> define(url) end) =~ "is missing"

    System.put_env("BLOOD_NIF_BUILD", "1")
    # Linux refuses to package a library built for this machine's processor.
    args = [inspect(@module)]
    System.delete_env("BLOOD_CPU")

    if Precompiled.target() =~ "linux" do
      define(url)

      assert message(fn -> Mix.Tasks.BloodNif.Package.run(args ++ ["--output", dir]) end) =~
               "BLOOD_CPU"
    end

    System.put_env("BLOOD_CPU", "generic")
    define(url)
    Mix.Tasks.BloodNif.Package.run(args ++ ["--output", dir])
    Mix.Tasks.BloodNif.Checksum.run(args ++ ["--input", dir])
    System.delete_env("BLOOD_NIF_BUILD")
    assert [file] = Path.wildcard(Path.join(dir, "prebuilt-v1.2.3-nif-*.so"))
    assert file =~ Precompiled.target()

    # Remove the build outputs, so what runs next can only be the download.
    for f <- Path.wildcard(Application.app_dir(:blood_nif, "priv/native/prebuilt-*.so")),
        do: File.rm!(f)

    module = define(url)
    refute Module.concat(module, BloodNifBuild).info().source
    refute Module.concat(module, BloodNifBuild).__mix_recompile__?()
    assert module.count_byte("banana", ?a) == 3
    assert module.greet("x") == "hello x"

    assert message(fn -> Mix.Tasks.BloodNif.Package.run(args ++ ["--output", dir]) end) =~
             "BLOOD_NIF_BUILD"

    # A published file that changed must fail loudly and never fall back to a build.
    content = File.read!(file)
    File.write!(file, content <> "tampered")
    File.rm!(Path.join([dir, "cache", Precompiled.sha256(content)]))
    assert message(fn -> define(url) end) =~ "does not match its checksum"

    assert message(fn -> define(url, "1.2.4") end) =~ "Run mix blood_nif.checksum again"
    File.write!(@checksum, "os:cmd(\"true\").")
    assert message(fn -> define(url) end) =~ "not a blood_nif checksum file"
  end

  test "only secure or local sources are fetched" do
    assert message(fn -> Precompiled.get!("http://example.invalid/x.so") end) =~ "https"
    assert message(fn -> Precompiled.get!("file:///nonexistent/x.so") end) =~ "cannot read"
  end

  test "target names" do
    assert Precompiled.target("aarch64-apple-darwin27.2.0") == "aarch64-apple-darwin"
    assert Precompiled.target("arm-apple-darwin") == "arm-apple-darwin"
    assert Precompiled.target("x86_64-pc-linux-gnu") == "x86_64-linux-gnu"
    assert Precompiled.target("x86_64-alpine-linux-musl") == "x86_64-linux-musl"
    assert Precompiled.target("armv7l-unknown-linux-gnueabihf") == "armv7l-unsupported"
  end

  test "the newest compatible NIF version wins" do
    keys = [{"a", {2, 15}}, {"a", {2, 17}}, {"a", {2, 18}}, {"a", {3, 0}}, {"b", {2, 16}}]
    assert Precompiled.pick(keys, "a", {2, 17}) == {"a", {2, 17}}
    assert Precompiled.pick(keys, "a", {2, 16}) == {"a", {2, 15}}
    assert Precompiled.pick(keys, "a", {2, 14}) == nil
    assert Precompiled.pick(keys, "c", {2, 17}) == nil
  end

  test "a -dev version builds from source" do
    opts = [precompiled: [version: "1.0.0-dev", base_url: "https://example.invalid"]]
    assert Precompiled.settings(opts, "x", "M") == nil
  end
end
