# Runs the suite on Alpine, in a container with the repository at the current directory.
# Blood itself is a glibc program, so it needs gcompat. The libraries it builds do not.
set -e
apk add --no-cache bash binutils clang curl elixir erlang28 erlang28-dev gcc gcompat musl-dev tar
sh ci/install-blood.sh /opt/blood
export PATH="/opt/blood:$PATH" MIX_BUILD_PATH=/tmp/build
mix local.hex --force
mix test
