defmodule BloodNif.MixProject do
  use Mix.Project

  def project do
    [
      app: :blood_nif,
      version: "0.1.0-dev",
      elixir: "~> 1.16",
      description: "Experimental Blood native functions for the BEAM",
      package: [
        licenses: ["MIT"],
        links: %{"Blood" => "https://blood-lang.org/"},
        files:
          ~w(lib mix.exs README.md DESIGN.md LICENSE native/blood/*.blood native/blood/shim.c)
      ],
      compilers: Mix.compilers() ++ if(Mix.env() == :test, do: [:blood_nif], else: []),
      blood_nif: [crate: "hello", path: "native/blood"]
    ]
  end
end
