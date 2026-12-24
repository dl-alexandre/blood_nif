defmodule Mix.Tasks.BloodNif.Checksum do
  use Mix.Task
  @shortdoc "Records the checksums of packaged NIFs"
  @moduledoc """
  Writes `checksum-Elixir.MyApp.Native.term` from a directory of packaged libraries.

      BLOOD_NIF_BUILD=1 MIX_ENV=prod mix blood_nif.checksum MyApp.Native --input artifacts

  Hash the files you built, before uploading them. Ship the result in your Hex
  package by adding `checksum-*.term` to its `:files`.
  """

  alias BloodNif.Precompiled
  alias Mix.Tasks.BloodNif.Package

  @impl true
  def run(args) do
    {opts, names} = OptionParser.parse!(args, strict: [input: :string])
    input = opts[:input] || Mix.raise("--input is required")
    module = Package.module!(names)
    info = Package.info!(module)

    pattern =
      ~r/^#{Regex.escape("#{info.crate}-v#{info.version}")}-nif-(\d+)\.(\d+)-([a-z0-9_]+-[a-z-]+)\.so$/

    libraries =
      for file <- File.ls!(input),
          [_, major, minor, target] <- [Regex.run(pattern, file)],
          into: %{} do
        content = File.read!(Path.join(input, file))
        key = {target, {String.to_integer(major), String.to_integer(minor)}}
        {key, %{file: file, sha256: Precompiled.sha256(content)}}
      end

    if libraries == %{},
      do: Mix.raise("#{input} has no #{info.crate} libraries for version #{info.version}")

    checksums = %{
      module: Atom.to_string(module),
      version: info.version,
      stubs: info.stubs,
      libraries: libraries
    }

    name = Precompiled.checksum_name(module)

    File.write!(
      name,
      :io_lib.format("%% Written by mix blood_nif.checksum.~n~tp.~n", [checksums])
      |> IO.chardata_to_string()
    )

    Mix.shell().info("Wrote #{name} with #{map_size(libraries)} libraries")
  end
end
