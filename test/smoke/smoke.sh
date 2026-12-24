set -e
root=$(erl -noshell -eval 'io:format("~s", [code:root_dir()])' -s init stop)
clang -bundle -undefined dynamic_lookup -I "$root"/erts-*/include shim.c libhello.a -o hello.so
erlc Elixir.BloodNif.Hello.erl
erl -noshell -eval "M = 'Elixir.BloodNif.Hello',"'
ok = M:load(),
F = fun() -> 3 = M:count_byte(<<"banana">>, $a) end,
io:format("banana: ~p~n",[F()]),
lists:foreach(fun(_) -> F() end, lists:seq(1,1000)),
io:format("1000 calls: ok~n"), halt().'
