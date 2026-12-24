defmodule Mix.Tasks.Compile.BloodNif do
  use Mix.Task.Compiler
  @moduledoc "Builds a Blood archive and links its shim.c into a NIF."

  @impl true
  def run(_) do
    opts = Keyword.fetch!(Mix.Project.config(), :blood_nif)
    crate = Keyword.fetch!(opts, :crate)
    src = Path.expand(Keyword.fetch!(opts, :path))
    out = Path.expand(Path.join(Mix.Project.app_path(), "priv/native"))

    link =
      case :os.type() do
        {:unix, :darwin} ->
          ~w(-bundle -undefined dynamic_lookup -Wl,-exported_symbol,_nif_init)

        {:unix, :linux} ->
          ~w(-shared -Wl,--exclude-libs,ALL -Wl,-Bsymbolic -pthread -ldl -lm)

        other ->
          Mix.raise("Unsupported platform #{inspect(other)}")
      end

    # Outside priv, so an interrupted build never ends up in a release.
    tmp = Path.expand(Path.join(Mix.Project.app_path(), ".blood_nif/#{crate}"))
    File.rm_rf!(tmp)
    File.mkdir_p!(tmp)
    File.mkdir_p!(out)

    archive = Path.join(tmp, "lib#{crate}.a")
    header = Path.join(tmp, "#{crate}.h")
    lib = Path.join(tmp, "#{crate}.so")

    build!(
      "blood",
      ["build", crate, "--emit", "staticlib", "--emit-header", header, "-o", archive],
      src
    )

    cflags = ~w(-O2 -fPIC -Wall -Wextra -Werror)

    build!(
      "clang",
      cflags ++ ["-I", erl_include(), "-I", tmp, "shim.c", archive] ++ link ++ ["-o", lib],
      src
    )

    # Rename within one directory: a running VM keeps its old inode.
    staged = Path.join(out, ".#{crate}.so.#{System.pid()}")
    File.cp!(lib, staged)
    File.rename!(staged, Path.join(out, "#{crate}.so"))
    {:ok, []}
  end

  defp erl_include do
    root = List.to_string(:code.root_dir())
    erts = "erts-#{:erlang.system_info(:version)}"

    [Path.join([root, erts, "include"]), Path.join([root, "usr", "include"])]
    |> Enum.find(&File.exists?(Path.join(&1, "erl_nif.h"))) ||
      Mix.raise("erl_nif.h not found under #{root}; install the Erlang development headers")
  end

  defp build!(tool, args, src) do
    exe = System.find_executable(tool) || Mix.raise("Missing #{tool} on PATH")

    case System.cmd(exe, args, cd: src, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {message, code} -> Mix.raise("#{tool} exited with #{code}\n#{message}")
    end
  end
end
