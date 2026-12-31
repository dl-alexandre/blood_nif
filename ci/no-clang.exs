# Run in its own VM with MIX_ENV=prod mix run --no-start ci/no-clang.exs.
# Whitelist tools so a versioned compiler cannot silently satisfy the test.
defmodule BloodNif.ColdBuild do
  def load(library), do: :erlang.load_nif(String.to_charlist(library), 0)
  def summary(_), do: :erlang.nif_error(:not_loaded)
end

scratch = Path.join(System.tmp_dir!(), "blood-nif-cold-#{System.pid()}")
File.mkdir!(scratch)

try do
  bin = Path.join(scratch, "bin")
  File.mkdir!(bin)

  for name <- ~w(blood ar llvm-ar ld xcrun), exe = System.find_executable(name) do
    File.ln_s!(exe, Path.join(bin, name))
  end

  System.put_env("HOME", scratch)
  System.put_env("XDG_CACHE_HOME", Path.join(scratch, "cache"))
  System.put_env("PATH", bin)
  System.delete_env("BLOOD_CC")
  System.put_env("BLOOD_RELEASE_CC", "libllvm")

  config = %{
    module: "Elixir.BloodNif.ColdBuild",
    crate: "demo",
    path: Path.expand("../examples/demo/native/demo", __DIR__),
    shim: nil,
    stage: Path.join(scratch, "stage"),
    out: Path.join(scratch, "out")
  }

  {library, _} = BloodNif.Compiler.build!(config)
  :ok = BloodNif.ColdBuild.load(Path.join(config.out, library))
  {:error, :empty} = BloodNif.ColdBuild.summary([])
  {:ok, %{count: 3, mean: 2.0, max: 3.0}} = BloodNif.ColdBuild.summary([1.0, 2.0, 3.0])
  IO.puts("cold build without Clang on PATH passed")
after
  File.rm_rf!(scratch)
end
