defmodule BloodNif do
  @moduledoc """
  Builds a Blood package into a NIF and defines its functions in the calling module.

      defmodule MyApp.Native do
        use BloodNif, otp_app: :my_app, crate: "hello"
      end

  The package lives in `native/hello` by default. Every Blood function marked
  `@derive(nif.Nif)` becomes a function here, with its docs and a typespec.

  ## Options

    * `:otp_app` - the application whose `priv/native` receives the library. Required.
    * `:crate` - the name of the library, and of the directory under `native`. Required.
    * `:path` - the Blood package directory. Defaults to `native/<crate>`.
    * `:shim` - a hand-written C file inside the package that registers the NIFs
      itself. Nothing is generated and you write the stubs.

    * `:precompiled` - `[version: "1.2.3", base_url: "https://..."]` downloads the
      library for this machine and checks it against the checksum file in your
      package. A machine without a prebuilt library, a `-dev` version, or
      `BLOOD_NIF_BUILD=1` builds from source. See `mix blood_nif.package`.

  Use each crate from one module only: the library names the module it belongs to.
  """

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      blood_nif_config = BloodNif.__config__(__MODULE__, opts)

      {blood_nif_library, blood_nif_stubs, blood_nif_stamp} =
        BloodNif.Compiler.ensure!(blood_nif_config)

      if blood_nif_config.precompiled,
        do: @external_resource(blood_nif_config.precompiled.checksum_file)

      # Without on_load, so Mix can ask it about staleness without loading the NIF.
      defmodule BloodNifBuild do
        @moduledoc false
        @config blood_nif_config
        @stamp blood_nif_stamp
        @info %{
          crate: blood_nif_config.crate,
          version: blood_nif_config.version,
          out: blood_nif_config.out,
          library: blood_nif_library,
          stubs: blood_nif_stubs,
          source: not match?({:precompiled, _}, blood_nif_stamp)
        }
        def __mix_recompile__?, do: BloodNif.Compiler.stale?(@config, @stamp)
        def info, do: @info
      end

      for {name, params, types, result, doc} <- blood_nif_stubs do
        args = Enum.map(params, &Macro.var(&1, nil))
        @doc doc
        @spec unquote(name)(unquote_splicing(types)) :: unquote(result)
        def unquote(name)(unquote_splicing(args)) do
          _ = unquote(args)
          :erlang.nif_error(:not_loaded)
        end
      end

      @on_load :__load_blood_nif__
      @blood_nif_app Keyword.fetch!(opts, :otp_app)
      @blood_nif_library blood_nif_library
      @doc false
      def __load_blood_nif__ do
        path = Application.app_dir(@blood_nif_app, "priv/native/" <> @blood_nif_library)
        :erlang.load_nif(String.to_charlist(path), 0)
      end
    end
  end

  @doc false
  def __config__(module, opts) do
    opts = Keyword.validate!(opts, [:otp_app, :crate, :path, :shim, :precompiled])
    app = Keyword.fetch!(opts, :otp_app)
    crate = Keyword.fetch!(opts, :crate)

    unless crate =~ ~r/^[a-z][a-z0-9_]*$/,
      do: raise(ArgumentError, ":crate must be a lower_snake_case name, got: #{inspect(crate)}")

    %{
      module: Atom.to_string(module),
      crate: crate,
      path: Path.expand(opts[:path] || "native/#{crate}"),
      shim: opts[:shim],
      version: opts[:precompiled][:version],
      precompiled: BloodNif.Precompiled.settings(opts, crate, Atom.to_string(module)),
      stage: Path.expand(Path.join([Mix.Project.build_path(), "blood_nif", "#{app}", crate])),
      out: Path.expand(Path.join([Mix.Project.build_path(), "lib", "#{app}", "priv/native"]))
    }
  end
end
