defmodule BloodNif.MixProject do
  use Mix.Project

  # Only used while compiling a project that downloads a prebuilt NIF.
  def application, do: [extra_applications: [:crypto, :inets, :public_key, :ssl]]

  @version "0.1.0-dev"

  def project do
    [
      app: :blood_nif,
      version: @version,
      elixir: "~> 1.16",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r"^test/(asan|support)/"],
      description: "Experimental Blood native functions for the BEAM",
      package: [
        licenses: ["MIT"],
        links: %{"Blood" => "https://blood-lang.org/"},
        files: ~w(lib support mix.exs .formatter.exs README.md DESIGN.md CHANGELOG.md LICENSE)
      ],
      deps: [{:ex_doc, "~> 0.40", only: :dev, runtime: false}],
      docs: [
        main: "readme",
        extras: ~w(README.md DESIGN.md CHANGELOG.md LICENSE),
        # It names internal modules.
        skip_undefined_reference_warnings_on: ["DESIGN.md"]
      ]
    ]
  end
end
