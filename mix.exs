defmodule BloodNif.MixProject do
  use Mix.Project

  # Only used while compiling a project that downloads a prebuilt NIF.
  def application, do: [extra_applications: [:crypto, :inets, :public_key, :ssl]]

  @version "0.2.0"
  @source_url "https://github.com/dl-alexandre/blood_nif"

  def project do
    [
      app: :blood_nif,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r"^test/(asan|support)/"],
      description: "Experimental Blood native functions for the BEAM",
      source_url: @source_url,
      package: [
        licenses: ["MIT"],
        links: %{"GitHub" => @source_url, "Blood" => "https://blood-lang.org/"},
        files: ~w(lib support mix.exs .formatter.exs README.md DESIGN.md CHANGELOG.md LICENSE)
      ],
      deps: [{:ex_doc, "~> 0.40", only: :dev, runtime: false}],
      docs: [
        main: "readme",
        source_ref: "v#{@version}",
        extras: ~w(README.md DESIGN.md CHANGELOG.md LICENSE),
        # It names internal modules.
        skip_undefined_reference_warnings_on: ["DESIGN.md"]
      ]
    ]
  end
end
