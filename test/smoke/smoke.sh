# Loads the hand-written shim from plain Erlang, without Mix. Run from the repository root.
set -e
scratch=$(mktemp -d "${TMPDIR:-/tmp}/blood-smoke.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cp test/native/hello/*.blood test/native/hello/shim.c test/smoke/*.erl "$scratch/"
cd "$scratch"
case $(uname) in Darwin) link="-bundle -undefined dynamic_lookup" ;; *) link="-shared -fPIC -pthread -ldl -lm" ;; esac
blood build hello --emit staticlib --emit-header hello.h -o libhello.a
root=$(erl -noshell -eval 'io:format("~s", [code:root_dir()])' -s init stop)
include=$(ls -d "$root"/usr/include "$root"/erts-*/include 2>/dev/null | head -1)
clang -I "$include" shim.c libhello.a $link -o hello.so
erlc Elixir.BloodNif.Hello.erl
erl -noshell -eval "M = 'Elixir.BloodNif.Hello',"'
ok = M:load(),
F = fun() -> 3 = M:count_byte(<<"banana">>, $a) end,
io:format("banana: ~p~n",[F()]),
lists:foreach(fun(_) -> F() end, lists:seq(1,1000)),
io:format("1000 calls: ok~n"), halt().'
