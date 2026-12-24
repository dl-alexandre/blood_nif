defmodule Mix.Tasks.Compile.BloodNif do
  use Mix.Task.Compiler
  @moduledoc "Builds a Blood archive and links its shim.c into a NIF."

  @impl true
  def run(_) do
    opts = Keyword.fetch!(Mix.Project.config(), :blood_nif)
    crate = Keyword.fetch!(opts, :crate)
    src = Path.expand(Keyword.fetch!(opts, :path))
    out = Path.expand(Path.join(Mix.Project.app_path(), "priv/native"))

    include =
      Path.join([
        List.to_string(:code.root_dir()),
        "erts-#{:erlang.system_info(:version)}",
        "include"
      ])

    flags =
      case :os.type() do
        {:unix, :darwin} -> ~w(-bundle -undefined dynamic_lookup)
        {:unix, :linux} -> ~w(-shared -fPIC -pthread -ldl -lm)
        other -> Mix.raise("Unsupported platform #{inspect(other)}")
      end

    File.mkdir_p!(out)
    tmp = Path.join(out, ".build-#{System.pid()}")
    File.mkdir!(tmp)

    try do
      archive = Path.join(tmp, "lib#{crate}.a")
      header = Path.join(tmp, "#{crate}.h")
      lib = Path.join(tmp, "#{crate}.so")

      build!(
        "blood",
        ["build", crate, "--emit", "staticlib", "--emit-header", header, "-o", archive],
        src
      )

      build!("clang", ["-I", include, "-I", tmp, "shim.c", archive] ++ flags ++ ["-o", lib], src)
      File.rename!(lib, Path.join(out, "#{crate}.so"))
      {:ok, []}
    after
      File.rm_rf!(tmp)
    end
  end

  defp build!(tool, args, src) do
    exe = System.find_executable(tool) || Mix.raise("Missing #{tool} on PATH")

    case System.cmd(exe, args, cd: src, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {message, code} -> Mix.raise("#{tool} exited with #{code}\n#{message}")
    end
  end
end
