defmodule BloodNif.Kitchen do
  use BloodNif, otp_app: :blood_nif, crate: "kitchen", path: "test/native/kitchen"
end
