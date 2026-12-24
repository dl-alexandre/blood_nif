/* A NIF with a deliberate heap overflow. test/asan/asan.sh fails unless ASan reports it. */
#include <erl_nif.h>

static ERL_NIF_TERM overflow(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
    unsigned size;
    (void)argc;
    if (!enif_get_uint(env, argv[0], &size)) return enif_make_badarg(env);
    volatile unsigned char *p = enif_alloc(size);
    p[size] = 1;
    enif_free((void *)p);
    return argv[0];
}

static ErlNifFunc functions[] = {{"overflow", 1, overflow, 0}};
ERL_NIF_INIT(asan_control, functions, NULL, NULL, NULL, NULL)
