defmodule BloodNif do
  @moduledoc "Loads a Blood NIF from the application's priv/native directory."

  defmacro __using__(opts) do
    app = Keyword.fetch!(opts, :otp_app)
    crate = Keyword.fetch!(opts, :crate)

    quote do
      @on_load :__load_blood_nif__
      @doc false
      def __load_blood_nif__ do
        path = Application.app_dir(unquote(app), "priv/native/" <> unquote(crate))
        :erlang.load_nif(String.to_charlist(path), 0)
      end
    end
  end
end
