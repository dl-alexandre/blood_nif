defmodule BloodNif.Vault do
  use BloodNif, otp_app: :blood_nif, crate: "vault", path: "test/native/vault"
end
