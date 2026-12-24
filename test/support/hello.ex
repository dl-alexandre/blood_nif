defmodule BloodNif.Hello do
  use BloodNif, otp_app: :blood_nif, crate: "hello", path: "test/native/hello", shim: "shim.c"
  def count_byte(_, _), do: :erlang.nif_error(:unloaded)
  def divide(_, _), do: :erlang.nif_error(:unloaded)
end
