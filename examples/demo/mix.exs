defmodule Demo.MixProject do
  use Mix.Project

  def project do
    [app: :demo, version: "0.1.0", elixir: "~> 1.18", deps: deps()]
  end

  defp deps, do: [{:blood_nif, path: "../..", runtime: false}]
end
