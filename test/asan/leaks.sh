# Fails if Blood code or the optional shim leaks when nothing traps. Linux only, after asan.sh.
# The VM itself never frees everything, so only leaks allocated through our libraries count.
set -e
export BLOOD_NIF_SANITIZE=address MIX_ENV=test MIX_BUILD_PATH="${MIX_BUILD_PATH:-$PWD/_build/asan}"
export ERL_FLAGS="$ERL_FLAGS +Mea min"
runtime=$(clang -print-file-name=libclang_rt.asan-$(uname -m).so)
[ -f "$runtime" ] || runtime=$(clang -print-file-name=libclang_rt.asan.so)
paths=$(ls -d "$MIX_BUILD_PATH"/lib/*/ebin)
log=$(mktemp); trap 'rm -f "$log"' EXIT

# Keep the default frame-pointer unwinder: on arm64 the DWARF one fails a pointer
# authentication check on the VM's stacks and kills the process.
leaks() {
  LD_PRELOAD="$runtime" \
    ASAN_OPTIONS=strip_env=0:detect_leaks=1:exitcode=0 \
    elixir -pa "$paths" test/asan/leaks.exs "$1" > "$log" 2>&1 || { tail -30 "$log" >&2; exit 1; }
  grep -q "SUMMARY: AddressSanitizer" "$log" || { tail -30 "$log" >&2; exit 1; }
  # One blank-line separated block per leak.
  awk -v RS= '/leak of/ && /priv\/native\// { split($0, w, " "); for (i in w) if (w[i] == "leak" ) { print w[4]; break } }' "$log" |
    awk '{ bytes += $1 } END { print bytes + 0 }'
}

trapped=$(leaks trap)
echo "200 rounds with traps leaked $trapped bytes"
[ "$trapped" -gt 0 ] || { echo "the leak check saw nothing, not even a trap"; exit 1; }
clean=$(leaks clean)
echo "200 rounds without traps leaked $clean bytes"
[ "$clean" -eq 0 ] || { awk -v RS= '/leak of/ && /priv\/native\// { print; print "" }' "$log" | head -60; exit 1; }
