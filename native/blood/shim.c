#include <erl_nif.h>
#include "hello.h"

static ERL_NIF_TERM count(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
    ErlNifBinary data;
    unsigned int byte;
    if (argc != 2 || !enif_inspect_binary(env, argv[0], &data) ||
        !enif_get_uint(env, argv[1], &byte) || byte > 255)
        return enif_make_badarg(env);

    uint64_t result = count_byte(data.data, data.size, (uint8_t)byte);
    if (blood_last_trap_code())
        return enif_make_tuple2(env, enif_make_atom(env, "error"),
                                enif_make_atom(env, "blood_trap"));
    return enif_make_uint64(env, result);
}

static ErlNifFunc functions[] = {
    {"count_byte", 2, count, ERL_NIF_DIRTY_JOB_CPU_BOUND}
};
ERL_NIF_INIT(Elixir.BloodNif.Hello, functions, NULL, NULL, NULL, NULL)
