/* Test only. Verify support/loader.blood and support/terms.blood against each CI OTP. */
#include <erl_nif.h>
#include <stddef.h>

#define CHECK(expr) _Static_assert((expr), #expr)
#define OFFSET(type, field, offset) CHECK(offsetof(type, field) == offset)
CHECK(ERL_NIF_MAJOR_VERSION == 2 && ERL_NIF_MINOR_VERSION >= 17);
CHECK(sizeof(ERL_NIF_TERM) == 8 && sizeof(long) == 8 && sizeof(void *) == 8);
CHECK(sizeof(ErlNifEntry) == 96);
OFFSET(ErlNifEntry, name, 8);
OFFSET(ErlNifEntry, num_of_funcs, 16);
OFFSET(ErlNifEntry, funcs, 24);
OFFSET(ErlNifEntry, load, 32);
OFFSET(ErlNifEntry, upgrade, 48);
OFFSET(ErlNifEntry, unload, 56);
OFFSET(ErlNifEntry, vm_variant, 64);
OFFSET(ErlNifEntry, options, 72);
OFFSET(ErlNifEntry, sizeof_ErlNifResourceTypeInit, 80);
OFFSET(ErlNifEntry, min_erts, 88);
CHECK(sizeof(ErlNifFunc) == 32);
OFFSET(ErlNifFunc, arity, 8);
OFFSET(ErlNifFunc, fptr, 16);
OFFSET(ErlNifFunc, flags, 24);
CHECK(sizeof(ErlNifResourceTypeInit) == 40);
CHECK(sizeof(ErlNifBinary) == 40);
OFFSET(ErlNifBinary, data, 8);
CHECK(sizeof(ErlNifMapIterator) == 56);
CHECK(sizeof(ErlNifPid) == 8);
CHECK(ERL_NIF_MAP_ITERATOR_FIRST == 1);
CHECK(ERL_NIF_DIRTY_JOB_CPU_BOUND == 1 && ERL_NIF_DIRTY_JOB_IO_BOUND == 2);
CHECK(ERL_NIF_LATIN1 == 1 && ERL_NIF_UTF8 == 2);
CHECK((ERL_NIF_RT_CREATE | ERL_NIF_RT_TAKEOVER) == 3);
