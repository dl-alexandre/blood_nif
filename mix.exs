defmodule BloodNif.MixProject do
  use Mix.Project

  # Only used while compiling a project that downloads a prebuilt NIF.
  def application, do: [extra_applications: [:crypto, :inets, :public_key, :ssl]]

  def project do
    [
      app: :blood_nif,
      version: "0.1.0-dev",
      elixir: "~> 1.16",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r"^test/(asan|support)/"],
      description: "Experimental Blood native functions for the BEAM",
      package: [
        licenses: ["MIT"],
        links: %{"Blood" => "https://blood-lang.org/"},
        files: ~w(lib support mix.exs .formatter.exs README.md DESIGN.md LICENSE)
      ]
    ]
  end
end
