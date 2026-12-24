-module('Elixir.BloodNif.Hello').
-export([load/0, count_byte/2, divide/2]).
load() -> erlang:load_nif("./hello", 0).
count_byte(_, _) -> erlang:nif_error(unloaded).
divide(_, _) -> erlang:nif_error(unloaded).
