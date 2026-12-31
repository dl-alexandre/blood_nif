# Runs the suite on Alpine, in a container with the repository at the current directory.
# Blood itself is a glibc program, so it needs gcompat. The libraries it builds do not.
set -e
apk add --no-cache bash binutils curl elixir erlang28 erlang28-dev gcc gcompat llvm22-libs musl-dev tar
sh ci/install-blood.sh /opt/blood
export PATH="/opt/blood:/usr/lib/llvm22/bin:$PATH" BLOOD_LIBLLVM=/usr/lib/libLLVM.so.22.1
mix local.hex --force

# Prove the generated path builds and loads before installing the shim compiler.
MIX_ENV=prod MIX_BUILD_PATH=/tmp/cold mix run --no-start ci/no-clang.exs
apk add --no-cache clang22
MIX_BUILD_PATH=/tmp/build mix test
