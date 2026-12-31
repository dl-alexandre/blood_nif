# Check the optional hand-written shim and the OTP ABI used by the Blood loader.
set -e
include=$(erl -noshell -eval 'io:format("~s/usr/include", [code:root_dir()])' -s init stop)
[ -f "$include/erl_nif.h" ] || include=$(dirname "$(ls "$include"/../../erts-*/include/erl_nif.h | head -1)")
dir=_build/test/blood_nif/blood_nif/hello
for src in test/native/hello/shim.c ci/abi.c; do
  clang -std=gnu11 -O2 -Wall -Wextra -Wshadow -Werror -fPIC -I "$include" -I "$dir" -c "$src" -o /dev/null
done
echo "strict C and NIF ABI: ok"
