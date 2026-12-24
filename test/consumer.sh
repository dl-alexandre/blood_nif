# Builds the Hex package and uses it, and nothing else from this repository, in a new project:
# compile, test, release, then the prebuilt route without Blood or clang. Publishes nothing.
set -e
scratch=$(mktemp -d "${TMPDIR:-/tmp}/blood-consumer.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mix hex.build --unpack -o "$scratch/blood_nif" > "$scratch/build.log" 2>&1 || { cat "$scratch/build.log"; exit 1; }
if grep -iq "warning\|missing" "$scratch/build.log"; then cat "$scratch/build.log"; exit 1; fi

mkdir "$scratch/demo"
cp -R examples/demo/lib examples/demo/native examples/demo/test examples/demo/mix.exs "$scratch/demo/"
cd "$scratch/demo"
sed 's|path: "../.."|path: "../blood_nif"|' mix.exs > mix.new && mv mix.new mix.exs
grep -q 'path: "../blood_nif"' mix.exs
mix test
MIX_ENV=prod mix release --quiet
[ -z "$(find _build/prod/rel -name 'Elixir.BloodNif.Compiler.beam')" ] || { echo "the release contains blood_nif"; exit 1; }
rel=_build/prod/rel/demo/bin/demo
mv "$scratch/blood_nif" "$scratch/away"
"$rel" eval 'IO.inspect(Demo.summary([1.0, 2.0, 3.0]), label: "release")'
mv "$scratch/away" "$scratch/blood_nif"

# Prebuilt: package here, then compile with compilers that fail when called.
export MIX_ENV=prod BLOOD_CPU=generic BLOOD_NIF_CACHE_DIR="$scratch/cache"
printf 'defmodule Demo do\n  use BloodNif, otp_app: :demo, crate: "demo",\n    precompiled: [version: "1.0.0", base_url: "file://%s"]\nend\n' "$scratch/artifacts" > lib/demo.ex
BLOOD_NIF_BUILD=1 mix blood_nif.package Demo --output "$scratch/artifacts"
BLOOD_NIF_BUILD=1 mix blood_nif.checksum Demo --input "$scratch/artifacts"
rm -rf _build/prod
mkdir "$scratch/bin"
for tool in blood clang; do printf '#!/bin/sh\necho "%s was called" >&2\nexit 1\n' $tool > "$scratch/bin/$tool"; chmod +x "$scratch/bin/$tool"; done
PATH="$scratch/bin:$PATH" mix run -e 'IO.inspect(Demo.summary([1.0, 2.0, 3.0]), label: "prebuilt")'
echo "consumer: ok"
