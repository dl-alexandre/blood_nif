# blood_nif

**EXPERIMENTAL.** Blood is pre-alpha with no backward compatibility guarantee
before 1.0. A faulty NIF can crash the entire VM. Use an isolated test VM.

Tested with Blood 0.0.22, Apple clang 21, OTP 29 and Elixir 1.20.4 on
Apple Silicon. Install the Command Line Tools and Blood, put ~/.blood/bin
on PATH and ensure the OTP installation includes erl_nif.h. From this checkout
run `nice -n 10 timeout 90 mix test`. The test compiler builds the sample.
Normal dependency compilation skips the sample.

## Plain Erlang smoke test on macOS arm64

Run from the repository root. The scratch directory keeps generated headers
and binaries separate from the sources.

```sh
scratch=$(mktemp -d /tmp/blood-smoke.XXXXXX)
cp native/blood/*.blood native/blood/shim.c test/smoke/* "$scratch/"
cd "$scratch"
nice -n 10 timeout 90 blood build hello --emit staticlib --emit-header hello.h -o libhello.a
nice -n 10 timeout 30 sh smoke.sh
```

Expected output is `banana: 3` followed by `1000 calls: ok`.
The script finds the OTP headers, links the bundle and calls erlang:load_nif/2.
To build just the Blood shared library without the BEAM entry point, run
`nice -n 10 timeout 90 blood build hello --emit cdylib -o libhello.dylib`.

## Using the local dependency

Add `{:blood_nif, path: "../blood_nif", runtime: false}` to your dependencies,
copy native/blood into your application and add these project options:

```elixir
compilers: [:blood_nif] ++ Mix.compilers(),
blood_nif: [crate: "hello", path: "native/blood"]
```

Define the module named by ERL_NIF_INIT in shim.c:

```elixir
defmodule BloodNif.Hello do
  use BloodNif, otp_app: :my_app, crate: "hello"
  def count_byte(_, _), do: :erlang.nif_error(:unloaded)
end
```

Replace :my_app with your application name. The compiler rebuilds one package
per invocation. The crate names the Blood package, generated header stem and
output library. Keep the C registration and Elixir stubs in sync manually.
