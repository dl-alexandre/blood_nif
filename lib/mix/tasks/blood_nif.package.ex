defmodule Mix.Tasks.BloodNif.Package do
  use Mix.Task
  @shortdoc "Copies a built NIF into a directory under its release name"
  @moduledoc """
  Copies a module's library to a directory, named for this machine.

      BLOOD_NIF_BUILD=1 MIX_ENV=prod mix blood_nif.package MyApp.Native --output artifacts

  Run it once on every platform you support, collect the files, then run
  `mix blood_nif.checksum`.

  On Linux, `BLOOD_CPU` must be set. Blood otherwise targets recent processors,
  such as AVX2 on x86-64, and the library would crash on older ones. Use
  `BLOOD_CPU=generic` unless you know your users' hardware.
  """

  @impl true
  def run(args) do
    {opts, names} = OptionParser.parse!(args, strict: [output: :string])
    output = opts[:output] || Mix.raise("--output is required")
    module = module!(names)
    info = info!(module)
    target = BloodNif.Precompiled.target()

    if BloodNif.Compiler.sanitizer(),
      do: Mix.raise("unset BLOOD_NIF_SANITIZE: a sanitized library cannot be released")

    if target =~ "unsupported", do: Mix.raise("cannot name a library for #{target}")

    if target =~ "linux" and System.get_env("BLOOD_CPU") in [nil, ""],
      do: Mix.raise("set BLOOD_CPU, for example to generic, before building for other machines")

    file =
      BloodNif.Precompiled.file_name(
        info.crate,
        info.version,
        target,
        BloodNif.Precompiled.nif_version()
      )

    File.mkdir_p!(output)
    File.cp!(Path.join(info.out, info.library <> ".so"), Path.join(output, file))
    Mix.shell().info("Wrote #{Path.join(output, file)}")
  end

  @doc false
  def module!([name]), do: Module.concat([name])
  def module!(_), do: Mix.raise("expected one module name")

  @doc false
  def info!(module) do
    Mix.Task.run("compile")
    companion = Module.concat(module, BloodNifBuild)

    unless Code.ensure_loaded?(companion),
      do: Mix.raise("#{inspect(module)} does not use BloodNif")

    case companion.info() do
      %{version: nil} -> Mix.raise("#{inspect(module)} has no :precompiled options")
      %{source: false} -> Mix.raise("set BLOOD_NIF_BUILD=1 to build from source first")
      info -> info
    end
  end
end
