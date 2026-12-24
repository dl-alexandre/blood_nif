defmodule Demo do
  @moduledoc "Functions written in Blood. See `native/demo/src/demo.blood`."
  use BloodNif, otp_app: :demo, crate: "demo"
end
