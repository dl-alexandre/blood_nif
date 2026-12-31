defmodule BloodNif.Compiler do
  @moduledoc false
  # Stages a Blood package, asks the compiler what it exports, generates the glue and links it.

  alias BloodNif.{Codegen, Descriptor}

  @support Path.expand("../../support", __DIR__)
  @sources ~w(nif/package.blood nif/src/nif.blood loader.blood terms.blood resources.blood)
  for file <- @sources, do: @external_resource(Path.join(@support, file))
  # Embedded, so a dependency needs nothing but its compiled modules.
  @support_files Map.new(@sources, &{&1, File.read!(Path.join(@support, &1))})

  @tested_blood ["0.0.29"]

  # Mismatches against Blood's header are errors. Other warnings are not, since a newer
  # clang may add some and break a user's build.
  @cflags ~w(-O2 -fPIC -Wall -Wextra -Werror=implicit-function-declaration
             -Werror=incompatible-pointer-types -Werror=int-conversion)

  @doc """
  Puts the library for `config` in place, prebuilt or built here unless an identical
  build already is. Returns its name, its stubs and the stamp to compare with later.
  """
  def ensure!(%{precompiled: nil} = config) do
    {library, stubs} = build!(config)
    {library, stubs, stamp(config)}
  end

  def ensure!(%{precompiled: settings} = config) do
    case BloodNif.Precompiled.install!(settings, config.out) do
      {library, stubs} ->
        {library, stubs, {:precompiled, library}}

      :unavailable ->
        Mix.shell().info(
          "No prebuilt #{config.crate} for #{BloodNif.Precompiled.target()}, building from source"
        )

        ensure!(%{config | precompiled: nil})
    end
  end

  def build!(config) do
    stamp = stamp(config)
    library = library(config, stamp)
    stamp_file = Path.join(config.stage, "stamp")

    with true <- File.exists?(Path.join(config.out, library <> ".so")),
         {:ok, stored} <- File.read(stamp_file),
         {^stamp, stubs} <- :erlang.binary_to_term(stored) do
      {library, stubs}
    else
      _ ->
        File.mkdir_p!(config.stage)
        File.rm_rf!(stamp_file)
        {stubs, built} = compile!(config)
        install!(config, built, library)
        File.write!(stamp_file, :erlang.term_to_binary({stamp, stubs}))
        {library, stubs}
    end
  end

  # The name carries the content. dlopen hands back an image that is already mapped
  # under the same path, so a stable name would keep running the old code after an upgrade.
  defp library(config, stamp),
    do: "#{config.crate}-#{stamp |> binary_part(0, 8) |> Base.encode16(case: :lower)}"

  @doc "Whether the build recorded as `stamp` is gone or no longer matches its sources."
  def stale?(config, {:precompiled, library}),
    do:
      BloodNif.Precompiled.build_forced?() or
        not File.exists?(Path.join(config.out, library <> ".so"))

  def stale?(config, stamp) do
    stamp(config) != stamp or
      not File.exists?(Path.join(config.out, library(config, stamp) <> ".so"))
  end

  @doc "Puts a library in place and drops the builds it replaces."
  def install!(config, file, library) do
    File.mkdir_p!(config.out)
    target = Path.join(config.out, library <> ".so")

    # Rename within one directory, so nobody loads a half-written file.
    staged = Path.join(config.out, ".#{library}.so.#{System.pid()}")
    File.cp!(file, staged)
    File.rename!(staged, target)

    old = ~r/^#{config.crate}-[0-9a-f]{16}\.so$/

    for name <- File.ls!(config.out), name =~ old, name != library <> ".so" do
      File.rm(Path.join(config.out, name))
    end

    :ok
  end

  @doc "Changes whenever anything that shapes the artifact does."
  def stamp(config) do
    sources =
      for file <- source_files(config.path),
          do: {Path.relative_to(file, config.path), File.read!(file)}

    toolchain =
      case System.find_executable("blood") do
        nil -> nil
        exe -> {exe, exe |> File.stat!() |> Map.take([:size, :mtime])}
      end

    :erlang.md5(
      :erlang.term_to_binary({
        sources,
        toolchain,
        @support_files,
        Codegen.module_info(:md5),
        Descriptor.module_info(:md5),
        __MODULE__.module_info(:md5),
        config.module,
        config.shim,
        :erlang.system_info(:version),
        Enum.map(
          ~w(BLOOD_CPU BLOOD_CC BLOOD_RELEASE_CC BLOOD_LIBLLVM BLOOD_LLVM_DLL),
          &System.get_env/1
        ),
        sanitizer(),
        macos_version()
      })
    )
  end

  defp source_files(path) do
    Path.wildcard(Path.join(path, "**/*"))
    |> Enum.filter(&File.regular?/1)
    |> Enum.sort()
  end

  defp compile!(%{shim: nil} = config) do
    unless File.regular?(Path.join(config.path, "package.blood")),
      do: Mix.raise("no package.blood in #{config.path}")

    package = package_name!(config.path)
    # Blood stores are incompatible across compiler vintages.
    root = Path.join(config.stage, "workspace-#{List.last(@tested_blood)}")

    write!(
      root,
      "workspace.blood",
      ~s(Workspace { members: ["nif", "crate", "calls"] }\n)
    )

    write!(root, "nif/package.blood", @support_files["nif/package.blood"])
    write!(root, "nif/src/nif.blood", @support_files["nif/src/nif.blood"])

    write!(root, "calls/package.blood", """
    Package {
        name: "blood_nif_calls",
        ffi: Ffi { symbols: ["nif_init", "bnif_*", "blood_last_trap_*", "enif_*",
                              "dladdr", "dlopen", "pthread_once", "memcpy", "@indirect"] },
        deps: [Dep { name: "#{package}" }, Dep { name: "nif" }]
    }
    """)

    File.rm_rf!(Path.join(root, "calls/src"))
    write!(root, "calls/src/calls.blood", "namespace blood_nif_calls\n")

    crate = Path.join(root, "crate")
    File.rm_rf!(crate)

    for file <- source_files(config.path) do
      target = Path.join(crate, Path.relative_to(file, config.path))
      File.mkdir_p!(Path.dirname(target))
      File.cp!(file, target)
    end

    check_version!(root)
    # show --expanded only reports "no definition" when a derive refuses
    # the signature. Surface the actual diagnostic and source location first.
    blood!(config, root, ~w(check crate))
    names = config |> blood!(root, ~w(map crate --names --all --limit 1000000)) |> derived_names()
    if names == [], do: Mix.raise("#{config.path} has no function marked @derive(nif.Nif)")

    descriptor =
      names
      |> Enum.chunk_every(128)
      |> Enum.map(fn batch ->
        blood!(config, root, ["--json", "show", "--expanded" | batch])
        |> JSON.decode!()
        |> descriptors!()
      end)
      |> IO.iodata_to_binary()
      |> Descriptor.parse!()

    if descriptor.functions == [],
      do: Mix.raise("#{config.path} has no function marked @derive(nif.Nif)")

    for name <- ~w(loader.blood terms.blood resources.blood) do
      write!(root, "calls/src/#{name}", @support_files[name])
    end

    write!(root, "calls/src/calls.blood", Codegen.blood_source(descriptor, config.module))
    archive = Path.join(config.stage, "lib#{config.crate}.a")

    blood!(
      config,
      root,
      ["build", "blood_nif_calls", "--emit", "staticlib", "-o", archive] ++ sanitizer_flags()
    )

    {Codegen.stubs(descriptor), link_blood!(config, archive, length(descriptor.functions))}
  end

  # A hand-written C file registers its own functions, so there is nothing to describe.
  defp compile!(config) do
    check_version!(config.path)
    header = Path.join(config.stage, "#{config.crate}.h")
    archive = Path.join(config.stage, "lib#{config.crate}.a")
    db = Path.join(config.stage, "db-#{List.last(@tested_blood)}")

    blood!(
      config,
      config.path,
      ["--db", db, "build" | sanitizer_flags()] ++
        [
          package_name!(config.path),
          "--emit",
          "staticlib",
          "--emit-header",
          header,
          "-o",
          archive
        ]
    )

    {[], link!(config, Path.join(config.path, config.shim), archive)}
  end

  # The derives emit one hex literal each. Reading their expansion needs neither a
  # second executable nor a parser for Blood string escapes or interpolation.
  defp descriptors!(%{"items" => items}) do
    Enum.map(items, fn
      %{"items" => [_] = nested} ->
        descriptors!(%{"items" => nested})

      %{"source" => source} when is_binary(source) ->
        case Regex.scan(~r/^\s*"([0-9a-f]+)"\s*$/m, source) do
          [[_, hex]] -> Base.decode16!(hex, case: :lower)
          _ -> Mix.raise("invalid Blood NIF descriptor expansion")
        end

      _ ->
        Mix.raise("could not expand Blood NIF derive")
    end)
  end

  defp write!(root, name, content) do
    path = Path.join(root, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp package_name!(path) do
    case Regex.run(~r/\bname:\s*"([^"]+)"/, File.read!(Path.join(path, "package.blood"))) do
      [_, name] -> name
      nil -> Mix.raise("#{path}/package.blood does not name its package")
    end
  end

  @derived ~r/^(.+)\.(Nif|NifIo|NifFast|Resource)_for_(\w+)$/m
  defp derived_names(text),
    do:
      for(
        [_, owner, trait, short] <- Regex.scan(@derived, text),
        do: "#{owner}.#{trait}_for_#{short}"
      )

  # Asked where the build runs, in case `blood` picks a toolchain by directory.
  defp check_version!(dir) do
    version = "blood" |> run!(["--version"], dir) |> String.split() |> Enum.at(1)

    case version_status(version, System.get_env("BLOOD_NIF_UNTESTED_BLOOD")) do
      :tested -> :ok
      {:untested, message} -> Mix.shell().error(message)
      {:refused, message} -> Mix.raise(message)
    end
  end

  # The packed format and the derive facts can change in any release, and a changed format
  # could decode to a wrong value. So an untested compiler is a choice, not a default.
  @doc false
  def version_status(version, _) when version in @tested_blood, do: :tested

  def version_status(version, allow) do
    message =
      "blood_nif is tested with Blood #{Enum.join(@tested_blood, ", ")}, found #{version}"

    if allow in ["1", "true"],
      do: {:untested, message},
      else:
        {:refused,
         "#{message}. Install a tested version with `blood toolchain install " <>
           "#{List.last(@tested_blood)}`, or set BLOOD_NIF_UNTESTED_BLOOD=1 and run your tests"}
  end

  @doc "The sanitizer to build with, for finding memory errors. Never for release."
  def sanitizer do
    case System.get_env("BLOOD_NIF_SANITIZE") do
      empty when empty in [nil, ""] -> nil
      "address" -> "address"
      other -> Mix.raise("BLOOD_NIF_SANITIZE must be address, got: #{other}")
    end
  end

  defp sanitizer_flags, do: if(sanitizer(), do: ["--asan"], else: [])

  defp sanitizer_cflags do
    cond do
      !sanitizer() -> []
      :os.type() == {:unix, :linux} -> ~w(-g -fsanitize=address -shared-libsan)
      true -> ~w(-g -fsanitize=address)
    end
  end

  # The dynamic loader resolves enif_* against the running emulator. Reserve
  # writable, image-local storage for pthread_once, ErlNifEntry and ErlNifFunc[].
  # No runtime allocator owns these tables, including across hot upgrades.
  defp link_blood!(config, archive, count) do
    lib = Path.join(config.stage, "#{config.crate}.so")
    size = 16 + 96 + 32 * count

    flags =
      case {:os.type(), :erlang.system_info(:wordsize)} do
        {{:unix, :linux}, 8} ->
          write!(config.stage, "exports.map", "{ global: nif_init; local: *; };\n")

          write!(config.stage, "storage.ld", """
          SECTIONS { .bnif (NOLOAD) : ALIGN(8) { bnif_data = .; . += #{size}; } }
          INSERT AFTER .bss;
          """)

          {start, finish} = linux_startup()

          ~w(-shared -Bsymbolic -z now -z noexecstack --version-script=exports.map
             -T storage.ld -u nif_init) ++
            start ++ [archive] ++ ~w(-ldl -lpthread -lm -lc) ++ finish

        {{:unix, :darwin}, 8} ->
          sdk = run!("xcrun", ~w(--sdk macosx --show-sdk-path), config.stage) |> String.trim()
          # Darwin PTHREAD_ONCE_INIT, followed by the zeroed registration tables.
          write!(config.stage, "storage", <<0x30B1BCBA::little-64, 0::size((size - 8) * 8)>>)
          version = macos_version()

          ~w(-bundle -arch arm64 -platform_version macos) ++
            [version, version, "-syslibroot", sdk] ++
            ~w(-lSystem -undefined dynamic_lookup -exported_symbol _nif_init -u _nif_init
               -sectcreate __DATA __bnif storage -sectalign __DATA __bnif 8
               -alias section$start$__DATA$__bnif _bnif_data) ++ [archive]

        other ->
          Mix.raise("blood_nif requires a supported 64-bit host, got #{inspect(other)}")
      end

    run!("ld", flags ++ ["-o", lib], config.stage)
    lib
  end

  # Direct ld skips the compiler driver's shared-object startup files. glibc's
  # atexit and pthread_atfork need their per-image __dso_handle. Never mix
  # objects from different toolchains or pull glibc files into a musl image.
  defp linux_startup do
    [arch, libc] = String.split(BloodNif.Precompiled.target(), "-", parts: 2)

    if libc == "linux-musl" do
      {[], []}
    else
      pairs =
        for first <- Path.wildcard("/usr/lib{,64}/gcc/#{arch}-*linux*/*/crtbeginS.o"),
            not String.contains?(first, "musl"),
            last = Path.join(Path.dirname(first), "crtendS.o"),
            File.regular?(last),
            do: {[first], [last]}

      List.last(pairs) ||
        Mix.raise(
          "missing crtbeginS.o and crtendS.o for #{arch}, install the GCC runtime development files"
        )
    end
  end

  defp link!(config, source, archive) do
    lib = Path.join(config.stage, "#{config.crate}.so")

    run!(
      "clang",
      @cflags ++
        sanitizer_cflags() ++
        macos_flags() ++
        ["-I", erl_include(), "-I", config.stage, source, archive] ++ link_flags() ++ ["-o", lib],
      config.stage
    )

    lib
  end

  defp link_flags do
    case :os.type() do
      {:unix, :darwin} -> ~w(-bundle -undefined dynamic_lookup -Wl,-exported_symbol,_nif_init)
      {:unix, :linux} -> ~w(-shared -Wl,--exclude-libs,ALL -Wl,-Bsymbolic -pthread -ldl -lm)
      other -> Mix.raise("blood_nif does not support #{inspect(other)}")
    end
  end

  # Blood builds its objects for macOS 15.0. Clang would otherwise stamp this machine's
  # version on the library, which older systems refuse to load.
  defp macos_version, do: System.get_env("MACOSX_DEPLOYMENT_TARGET") || "15.0"

  defp macos_flags do
    if :os.type() == {:unix, :darwin},
      do: ["-mmacosx-version-min=#{macos_version()}"],
      else: []
  end

  defp erl_include do
    root = List.to_string(:code.root_dir())
    erts = "erts-#{:erlang.system_info(:version)}"

    [Path.join([root, erts, "include"]), Path.join([root, "usr", "include"])]
    |> Enum.find(&File.exists?(Path.join(&1, "erl_nif.h"))) ||
      Mix.raise("erl_nif.h not found under #{root}; install the Erlang development headers")
  end

  # Errors name the staged copy. Point them at the file the user edits.
  defp blood!(config, root, args) do
    shown = Path.relative_to_cwd(config.path)
    run!("blood", args, root, &Regex.replace(~r{(?<![\w./-])crate/}, &1, shown <> "/"))
  end

  defp run!(tool, args, dir, rewrite \\ & &1) do
    exe =
      System.find_executable(tool) ||
        Mix.raise(
          "#{tool} is not on PATH#{if tool == "blood", do: "; see https://blood-lang.org/"}"
        )

    case System.cmd(exe, args, cd: dir, stderr_to_stdout: true) do
      {output, 0} ->
        output

      {output, code} ->
        Mix.raise("#{Path.basename(tool)} exited with #{code}\n#{rewrite.(output)}")
    end
  end
end
