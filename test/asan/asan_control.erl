-module(asan_control).
-export([main/0, overflow/1]).
main() -> ok = erlang:load_nif("./control", 0), overflow(64), io:format("not caught~n"), halt().
overflow(_) -> erlang:nif_error(unloaded).
