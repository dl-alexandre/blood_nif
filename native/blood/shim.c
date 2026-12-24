#define _GNU_SOURCE
#include <dlfcn.h>
#include <erl_nif.h>
#include "hello.h"

/* A trap leaves a zero sentinel, so read the record before trusting a result. */
static int trapped(ErlNifEnv *env, ERL_NIF_TERM *out) {
    int code = blood_last_trap_code();
    if (!code) return 0;
    *out = enif_raise_exception(env, enif_make_tuple3(env,
        enif_make_atom(env, "blood_trap"), enif_make_int(env, code),
        enif_make_string(env, blood_last_trap_msg(), ERL_NIF_LATIN1)));
    return 1;
}

static ERL_NIF_TERM count(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
    ErlNifBinary data;
    unsigned int byte;
    ERL_NIF_TERM error;
    if (argc != 2 || !enif_inspect_binary(env, argv[0], &data) ||
        !enif_get_uint(env, argv[1], &byte) || byte > 255)
        return enif_make_badarg(env);

    uint64_t result = count_byte(data.data, data.size, (uint8_t)byte);
    return trapped(env, &error) ? error : enif_make_uint64(env, result);
}

static ERL_NIF_TERM quotient(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
    ErlNifUInt64 a, b;
    ERL_NIF_TERM error;
    if (argc != 2 || !enif_get_uint64(env, argv[0], &a) ||
        !enif_get_uint64(env, argv[1], &b))
        return enif_make_badarg(env);

    uint64_t result = divide(a, b);
    return trapped(env, &error) ? error : enif_make_uint64(env, result);
}

static ErlNifFunc functions[] = {
    {"count_byte", 2, count, ERL_NIF_DIRTY_JOB_CPU_BOUND},
    {"divide", 2, quotient, ERL_NIF_DIRTY_JOB_CPU_BOUND}
};

/* Blood registers thread-exit hooks in this image. Scheduler threads outlive a
   module purge, so take a reference that is never released: the code those
   hooks point at must stay mapped. */
static int pin(void) {
    Dl_info info;
    return dladdr((void *)functions, &info) &&
           dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE) ? 0 : 1;
}

static int load(ErlNifEnv *env, void **priv, ERL_NIF_TERM info) {
    (void)env; (void)priv; (void)info;
    return pin();
}

static int upgrade(ErlNifEnv *env, void **priv, void **old, ERL_NIF_TERM info) {
    (void)env; (void)priv; (void)old; (void)info;
    return pin();
}

ERL_NIF_INIT(Elixir.BloodNif.Hello, functions, load, NULL, upgrade, NULL)
