# Compiles the generated C with every warning as an error. Run after mix test.
set -e
include=$(erl -noshell -eval 'io:format("~s/usr/include", [code:root_dir()])' -s init stop)
[ -f "$include/erl_nif.h" ] || include=$(dirname "$(ls "$include"/../../erts-*/include/erl_nif.h | head -1)")
for crate in kitchen vault; do
  dir=_build/test/blood_nif/blood_nif/$crate
  clang -std=gnu11 -O2 -Wall -Wextra -Wshadow -Werror -fPIC -I "$include" -I "$dir" -c "$dir/nif.c" -o /dev/null
done
echo "strict C: ok"
