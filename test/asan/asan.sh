# Runs the suite with AddressSanitizer in the Blood code, the optional shim and the runtime.
# Run from the repository root. Pass test files to run only those.
set -e
export BLOOD_NIF_SANITIZE=address MIX_ENV=test MIX_BUILD_PATH="${MIX_BUILD_PATH:-$PWD/_build/asan}"
# The VM's own allocators hide heap errors from ASan, so turn them off.
export ERL_FLAGS="$ERL_FLAGS +Mea min"
# strip_env=0 keeps the preload across erlexec, which starts the VM as a second program.
export ASAN_OPTIONS="strip_env=0:detect_leaks=0:abort_on_error=0:exitcode=99${ASAN_OPTIONS:+:$ASAN_OPTIONS}"

root=$(erl -noshell -eval 'io:format("~s", [code:root_dir()])' -s init stop)
bin=$(ls -d "$root"/erts-*/bin | head -1)
include=$(ls -d "$root"/usr/include "$root"/erts-*/include 2>/dev/null | head -1)
elixir=$(elixir -e 'IO.write(Path.expand("..", :code.lib_dir(:elixir)))')
case $(uname) in
Darwin)
  preload=DYLD_INSERT_LIBRARIES
  runtime=$(clang -print-file-name=libclang_rt.asan_osx_dynamic.dylib)
  link="-bundle -undefined dynamic_lookup" ;;
*)
  preload=LD_PRELOAD
  runtime=$(clang -print-file-name=libclang_rt.asan-$(uname -m).so)
  [ -f "$runtime" ] || runtime=$(clang -print-file-name=libclang_rt.asan.so)
  link="-shared -fPIC -shared-libsan" ;;
esac
[ -f "$runtime" ] || { echo "no ASan runtime at $runtime"; exit 1; }

# Straight to erlexec: macOS drops DYLD_INSERT_LIBRARIES when a script starts /bin/sh.
vm() {
  ( export "$preload=$runtime" ROOTDIR="$root" BINDIR="$bin" EMU=beam PROGNAME=erl; exec "$bin/erlexec" "$@" )
}

scratch=$(mktemp -d "${TMPDIR:-/tmp}/blood-asan.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
clang -g -fsanitize=address -I "$include" test/asan/control.c $link -o "$scratch/control.so"
erlc -o "$scratch" test/asan/asan_control.erl
(cd "$scratch" && vm -noshell -s asan_control main) > "$scratch/control.log" 2>&1 || true
grep -q "heap-buffer-overflow" "$scratch/control.log" || {
  cat "$scratch/control.log"; echo "ASan missed the deliberate overflow"; exit 1
}
echo "control: deliberate overflow caught"

# Without the runtime loaded, Linux may print on_load warnings here. The run below has it.
mix compile
[ $# -gt 0 ] || set -- test/generated_test.exs test/hello_test.exs test/resource_test.exs
vm -noshell -elixir_root "$elixir" -pa "$elixir/elixir/ebin" -s elixir start_cli \
  -extra "$(command -v mix)" test --no-compile "$@"
