/* blood_nif runtime: converts terms to and from Blood's bind.Pack encoding.
   Included once by the generated C file, which supplies the tables. Every read is
   bounds checked, so a codec mismatch raises instead of touching foreign memory. */
#include <dlfcn.h>
#include <erl_nif.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* BLOOD_NIF_SANITIZE builds call malloc directly, so a report names the caller here. */
#ifndef __has_feature
#define __has_feature(x) 0
#endif
#if __has_feature(address_sanitizer)
#define enif_alloc malloc
#define enif_realloc realloc
#define enif_free free
#endif

#define BNIF_TABLE extern __attribute__((visibility("hidden")))
/* bind.reader refuses longer messages, so larger arguments are refused here first.
   Top-level binaries and strings are not packed and have no such limit. */
#define BNIF_MAX_PACK (16u * 1024u * 1024u)
#define BNIF_MAX_ARGS 32

enum {
    BNIF_UNIT, BNIF_BOOL,
    BNIF_U8, BNIF_U16, BNIF_U32, BNIF_U64,
    BNIF_I8, BNIF_I16, BNIF_I32, BNIF_I64,
    BNIF_F32, BNIF_F64,
    BNIF_BINARY, BNIF_OPTION, BNIF_LIST, BNIF_TUPLE, BNIF_MAP,
    BNIF_STRUCT, BNIF_ENUM, BNIF_RESULT, BNIF_RESOURCE
};

/* A type. `kids` index the type table. Structs name each kid (its field), enums
   name each kid (its variant); `atoms` caches those names once at load. */
typedef struct {
    int kind;
    int n;
    const int *kids;
    const char *const *names;
    ERL_NIF_TERM *atoms;
} bnif_type;

BNIF_TABLE const bnif_type bnif_types[];
BNIF_TABLE const int bnif_type_count;

static ERL_NIF_TERM bnif_true, bnif_false, bnif_nil, bnif_ok, bnif_error;

static ERL_NIF_TERM bnif_raise(ErlNifEnv *env, const char *reason) {
    return enif_raise_exception(env, enif_make_tuple2(env,
        enif_make_atom(env, "blood_nif"), enif_make_atom(env, reason)));
}

/* ---- terms to bytes ---- */

typedef struct { unsigned char *p; size_t len, cap; } bnif_buf;

static int bnif_reserve(bnif_buf *b, size_t extra) {
    if (extra > BNIF_MAX_PACK || b->len + extra > BNIF_MAX_PACK) return 0;
    if (b->len + extra <= b->cap) return 1;
    size_t cap = b->cap ? b->cap * 2 : 256;
    while (cap < b->len + extra) cap *= 2;
    unsigned char *p = b->p ? enif_realloc(b->p, cap) : enif_alloc(cap);
    if (!p) return 0;
    b->p = p;
    b->cap = cap;
    return 1;
}

static int bnif_put(bnif_buf *b, const void *data, size_t n) {
    if (!bnif_reserve(b, n)) return 0;
    if (n) memcpy(b->p + b->len, data, n);
    b->len += n;
    return 1;
}

static int bnif_put_varint(bnif_buf *b, uint64_t v) {
    unsigned char tmp[10];
    size_t n = 0;
    while (v >= 128) { tmp[n++] = (unsigned char)(v | 128); v >>= 7; }
    tmp[n++] = (unsigned char)v;
    return bnif_put(b, tmp, n);
}

static int bnif_put_le(bnif_buf *b, uint64_t v, int width) {
    unsigned char tmp[8];
    for (int i = 0; i < width; i++) tmp[i] = (unsigned char)(v >> (8 * i));
    return bnif_put(b, tmp, (size_t)width);
}

static void bnif_buf_free(bnif_buf *b) {
    if (b->p) enif_free(b->p);
}

typedef struct { ERL_NIF_TERM k, v; } bnif_pair;

static int bnif_pair_cmp(const void *a, const void *b) {
    return enif_compare(((const bnif_pair *)a)->k, ((const bnif_pair *)b)->k);
}

/* Recursion follows the type, not the term, and the generator refuses recursive
   types. A hostile term therefore cannot drive the C stack. */
static int bnif_encode(ErlNifEnv *env, ERL_NIF_TERM term, int index, bnif_buf *b) {
    const bnif_type *t = &bnif_types[index];
    switch (t->kind) {
    case BNIF_BOOL: {
        unsigned char v = enif_is_identical(term, bnif_true);
        return (v || enif_is_identical(term, bnif_false)) && bnif_put(b, &v, 1);
    }
    case BNIF_U8: case BNIF_U16: case BNIF_U32: case BNIF_U64: {
        ErlNifUInt64 v;
        if (!enif_get_uint64(env, term, &v)) return 0;
        if (t->kind == BNIF_U8) {
            unsigned char byte = (unsigned char)v;
            return v <= UINT8_MAX && bnif_put(b, &byte, 1);
        }
        if ((t->kind == BNIF_U16 && v > UINT16_MAX) || (t->kind == BNIF_U32 && v > UINT32_MAX))
            return 0;
        return bnif_put_varint(b, v);
    }
    case BNIF_I8: case BNIF_I16: case BNIF_I32: case BNIF_I64: {
        ErlNifSInt64 v;
        if (!enif_get_int64(env, term, &v)) return 0;
        if ((t->kind == BNIF_I8 && (v < INT8_MIN || v > INT8_MAX)) ||
            (t->kind == BNIF_I16 && (v < INT16_MIN || v > INT16_MAX)) ||
            (t->kind == BNIF_I32 && (v < INT32_MIN || v > INT32_MAX)))
            return 0;
        return bnif_put_varint(b, ((uint64_t)v << 1) ^ (v < 0 ? UINT64_MAX : 0));
    }
    case BNIF_F32: {
        double d;
        uint32_t bits;
        if (!enif_get_double(env, term, &d)) return 0;
        float f = (float)d;
        memcpy(&bits, &f, 4);
        return isfinite(f) && bnif_put_le(b, bits, 4);
    }
    case BNIF_F64: {
        double d;
        uint64_t bits;
        if (!enif_get_double(env, term, &d)) return 0;
        memcpy(&bits, &d, 8);
        return bnif_put_le(b, bits, 8);
    }
    case BNIF_BINARY: {
        ErlNifBinary bin;
        return enif_inspect_binary(env, term, &bin) && bnif_put_varint(b, bin.size) &&
               bnif_put(b, bin.data, bin.size);
    }
    case BNIF_OPTION: {
        unsigned char some = !enif_is_identical(term, bnif_nil);
        return bnif_put(b, &some, 1) && (!some || bnif_encode(env, term, t->kids[0], b));
    }
    case BNIF_LIST: {
        unsigned len;
        ERL_NIF_TERM head;
        if (!enif_get_list_length(env, term, &len) || !bnif_put_varint(b, len)) return 0;
        while (enif_get_list_cell(env, term, &head, &term))
            if (!bnif_encode(env, head, t->kids[0], b)) return 0;
        return 1;
    }
    case BNIF_TUPLE: {
        int n;
        const ERL_NIF_TERM *items;
        if (!enif_get_tuple(env, term, &n, &items) || n != t->n) return 0;
        for (int i = 0; i < n; i++)
            if (!bnif_encode(env, items[i], t->kids[i], b)) return 0;
        return 1;
    }
    case BNIF_MAP: {
        size_t n, i = 0;
        ErlNifMapIterator it;
        if (!enif_get_map_size(env, term, &n) || !bnif_put_varint(b, n)) return 0;
        if (n == 0) return 1;
        /* Each entry packs to at least two bytes. */
        if (n > BNIF_MAX_PACK / 2) return 0;
        bnif_pair *pairs = enif_alloc(n * sizeof *pairs);
        if (!pairs) return 0;
        int ok = enif_map_iterator_create(env, term, &it, ERL_NIF_MAP_ITERATOR_FIRST);
        if (ok) {
            while (i < n && enif_map_iterator_get_pair(env, &it, &pairs[i].k, &pairs[i].v)) {
                i++;
                enif_map_iterator_next(env, &it);
            }
            enif_map_iterator_destroy(env, &it);
        }
        ok = ok && i == n;
        /* bind.Pack wants ascending keys. Term order agrees for integers and binaries,
           the only key types the generator accepts. */
        if (ok) qsort(pairs, n, sizeof *pairs, bnif_pair_cmp);
        for (i = 0; ok && i < n; i++)
            ok = bnif_encode(env, pairs[i].k, t->kids[0], b) &&
                 bnif_encode(env, pairs[i].v, t->kids[1], b);
        enif_free(pairs);
        return ok;
    }
    case BNIF_STRUCT:
        for (int i = 0; i < t->n; i++) {
            ERL_NIF_TERM v;
            if (!enif_get_map_value(env, term, t->atoms[i], &v) ||
                !bnif_encode(env, v, t->kids[i], b))
                return 0;
        }
        return 1;
    case BNIF_ENUM: {
        int n;
        const ERL_NIF_TERM *items;
        int tuple = enif_get_tuple(env, term, &n, &items);
        if (!tuple) { n = 1; items = &term; }
        if (n < 1) return 0;
        for (int i = 0; i < t->n; i++) {
            if (!enif_is_identical(items[0], t->atoms[i])) continue;
            const bnif_type *p = &bnif_types[t->kids[i]];
            if (!bnif_put_varint(b, (uint64_t)i)) return 0;
            if (p->kind == BNIF_UNIT) return !tuple;
            if (!tuple) return 0;
            if (p->kind == BNIF_STRUCT) return n == 2 && bnif_encode(env, items[1], t->kids[i], b);
            if (n != p->n + 1) return 0;
            for (int j = 0; j < p->n; j++)
                if (!bnif_encode(env, items[j + 1], p->kids[j], b)) return 0;
            return 1;
        }
        return 0;
    }
    default:
        return 0;
    }
}

/* ---- bytes to terms ---- */

typedef struct {
    const unsigned char *p, *end;
    const char *fault;
} bnif_reader;

static int bnif_get_varint(bnif_reader *r, uint64_t *out) {
    uint64_t v = 0;
    for (int shift = 0; shift < 70 && r->p < r->end; shift += 7) {
        unsigned char c = *r->p++;
        if (shift == 63 && c > 1) return 0;
        v |= (uint64_t)(c & 127) << shift;
        if (c < 128) { *out = v; return 1; }
    }
    return 0;
}

static int bnif_get_le(bnif_reader *r, int width, uint64_t *out) {
    if (r->end - r->p < width) return 0;
    *out = 0;
    for (int i = 0; i < width; i++) *out |= (uint64_t)*r->p++ << (8 * i);
    return 1;
}

static int bnif_make_float(ErlNifEnv *env, bnif_reader *r, double d, ERL_NIF_TERM *out) {
    if (!isfinite(d)) { r->fault = "non_finite_float"; return 0; }
    *out = enif_make_double(env, d);
    return 1;
}

static int bnif_make_resource(ErlNifEnv *env, int index, uint64_t raw, ERL_NIF_TERM *out);

static int bnif_decode(ErlNifEnv *env, bnif_reader *r, int index, ERL_NIF_TERM *out) {
    const bnif_type *t = &bnif_types[index];
    uint64_t v;
    switch (t->kind) {
    case BNIF_UNIT:
        *out = bnif_ok;
        return 1;
    case BNIF_BOOL:
        if (r->p == r->end || *r->p > 1) return 0;
        *out = *r->p++ ? bnif_true : bnif_false;
        return 1;
    case BNIF_U8:
        if (r->p == r->end) return 0;
        *out = enif_make_uint(env, *r->p++);
        return 1;
    case BNIF_U16: case BNIF_U32: case BNIF_U64:
        if (!bnif_get_varint(r, &v)) return 0;
        *out = enif_make_uint64(env, v);
        return 1;
    case BNIF_I8: case BNIF_I16: case BNIF_I32: case BNIF_I64:
        if (!bnif_get_varint(r, &v)) return 0;
        *out = enif_make_int64(env, (ErlNifSInt64)((v >> 1) ^ (0 - (v & 1))));
        return 1;
    case BNIF_F32: {
        float f;
        if (!bnif_get_le(r, 4, &v)) return 0;
        uint32_t bits = (uint32_t)v;
        memcpy(&f, &bits, 4);
        return bnif_make_float(env, r, f, out);
    }
    case BNIF_F64: {
        double d;
        if (!bnif_get_le(r, 8, &v)) return 0;
        memcpy(&d, &v, 8);
        return bnif_make_float(env, r, d, out);
    }
    case BNIF_BINARY: {
        if (!bnif_get_varint(r, &v) || v > (uint64_t)(r->end - r->p)) return 0;
        unsigned char *dst = enif_make_new_binary(env, (size_t)v, out);
        if (v && !dst) return 0;
        if (v) memcpy(dst, r->p, (size_t)v);
        r->p += v;
        return 1;
    }
    case BNIF_OPTION:
        if (r->p == r->end || *r->p > 1) return 0;
        if (*r->p++) return bnif_decode(env, r, t->kids[0], out);
        *out = bnif_nil;
        return 1;
    case BNIF_LIST: case BNIF_MAP: {
        size_t width = t->kind == BNIF_MAP ? 2 : 1;
        /* Every encoded item takes at least one byte, which bounds the allocation. */
        if (!bnif_get_varint(r, &v) || v > (uint64_t)(r->end - r->p) / width || v > UINT32_MAX)
            return 0;
        size_t n = (size_t)v;
        if (n == 0) {
            *out = t->kind == BNIF_MAP ? enif_make_new_map(env) : enif_make_list(env, 0);
            return 1;
        }
        ERL_NIF_TERM *items = enif_alloc(n * width * sizeof *items);
        if (!items) return 0;
        int ok = 1;
        for (size_t i = 0; ok && i < n; i++) {
            ok = bnif_decode(env, r, t->kids[0], &items[i]);
            if (ok && width == 2) ok = bnif_decode(env, r, t->kids[1], &items[n + i]);
        }
        if (ok && width == 2) ok = enif_make_map_from_arrays(env, items, items + n, n, out);
        else if (ok) *out = enif_make_list_from_array(env, items, (unsigned)n);
        enif_free(items);
        return ok;
    }
    case BNIF_TUPLE: case BNIF_STRUCT: {
        ERL_NIF_TERM items[BNIF_MAX_ARGS];
        if (t->n > BNIF_MAX_ARGS) return 0;
        for (int i = 0; i < t->n; i++)
            if (!bnif_decode(env, r, t->kids[i], &items[i])) return 0;
        if (t->kind == BNIF_STRUCT)
            return enif_make_map_from_arrays(env, t->atoms, items, (size_t)t->n, out);
        *out = enif_make_tuple_from_array(env, items, (unsigned)t->n);
        return 1;
    }
    case BNIF_ENUM: {
        if (!bnif_get_varint(r, &v) || v >= (uint64_t)t->n) return 0;
        const bnif_type *p = &bnif_types[t->kids[v]];
        ERL_NIF_TERM items[BNIF_MAX_ARGS + 1];
        items[0] = t->atoms[v];
        if (p->kind == BNIF_UNIT) { *out = items[0]; return 1; }
        if (p->kind == BNIF_STRUCT) {
            if (!bnif_decode(env, r, t->kids[v], &items[1])) return 0;
            *out = enif_make_tuple_from_array(env, items, 2);
            return 1;
        }
        if (p->n > BNIF_MAX_ARGS) return 0;
        for (int i = 0; i < p->n; i++)
            if (!bnif_decode(env, r, p->kids[i], &items[i + 1])) return 0;
        *out = enif_make_tuple_from_array(env, items, (unsigned)p->n + 1);
        return 1;
    }
    case BNIF_RESULT: {
        ERL_NIF_TERM value;
        if (r->p == r->end || *r->p > 1) return 0;
        int failed = *r->p++;
        if (!bnif_decode(env, r, t->kids[failed], &value)) return 0;
        *out = enif_make_tuple2(env, failed ? bnif_error : bnif_ok, value);
        return 1;
    }
    case BNIF_RESOURCE:
        return bnif_get_varint(r, &v) && bnif_make_resource(env, index, v, out);
    default:
        return 0;
    }
}

/* ---- resources ---- */

typedef void (*bnif_drop_fn)(uint64_t raw);
/* Frees the slot of a value a trap took away. Answers 0 if the trap left the value alone.
   Only the thread that trapped can do this. */
typedef uint32_t (*bnif_retire_fn)(uint64_t raw);

typedef struct {
    int type;           /* index into bnif_types */
    const char *name;   /* resource type name, versioned with this struct's layout */
    bnif_drop_fn drop;
    bnif_retire_fn retire;
} bnif_resource_def;

/* `raw` names a slot in the Blood image that made it. After a hot upgrade to a new
   image that slot table is unreachable, so remember which image owns the value and
   which image can free it. Images are pinned, so `drop` never dangles. It is NULL once a
   trap has poisoned the value, and read or changed there only under `lock`. */
typedef struct {
    uint64_t raw;
    const void *image;
    bnif_drop_fn drop;
    ErlNifMutex *lock;
    bnif_retire_fn retire;
} bnif_resource;

BNIF_TABLE const bnif_resource_def bnif_resources[];
BNIF_TABLE const int bnif_resource_count;
BNIF_TABLE ErlNifResourceType *bnif_resource_types[];
/* Its address identifies this loaded image. */
static char bnif_image;

static void bnif_resource_dtor(ErlNifEnv *env, void *obj) {
    bnif_resource *res = obj;
    (void)env;
    if (res->drop) res->drop(res->raw);
    if (res->lock) enif_mutex_destroy(res->lock);
}

static int bnif_resource_slot(int type) {
    for (int i = 0; i < bnif_resource_count; i++)
        if (bnif_resources[i].type == type) return i;
    return -1;
}

static int bnif_make_resource(ErlNifEnv *env, int index, uint64_t raw, ERL_NIF_TERM *out) {
    int slot = bnif_resource_slot(index);
    if (slot < 0) return 0;
    bnif_drop_fn drop = bnif_resources[slot].drop;
    bnif_resource *res = enif_alloc_resource(bnif_resource_types[slot], sizeof *res);
    if (!res) { drop(raw); return 0; }
    res->raw = raw;
    res->image = &bnif_image;
    res->drop = drop;
    res->retire = bnif_resources[slot].retire;
    res->lock = enif_mutex_create("bnif_resource");
    int ok = res->lock != NULL;
    if (ok) *out = enif_make_resource(env, res);
    enif_release_resource(res);
    return ok;
}

/* ---- calls ---- */

/* How an argument travels: packed with the others, or directly. */
enum { BNIF_PACKED, BNIF_BYTES, BNIF_REF };

typedef struct { int mode; int type; } bnif_param;

typedef struct {
    const unsigned char *data;
    size_t size;
    uint64_t raw;
} bnif_direct;

typedef struct {
    ErlNifEnv *env;
    const struct bnif_fn *fn;
    ERL_NIF_TERM term;
    const char *fault;
    int done;
    int trap;
} bnif_ctx;

typedef uint32_t (*bnif_call_fn)(uint64_t ctx, const unsigned char *args, size_t len,
                                 const bnif_direct *direct);

typedef struct bnif_fn {
    int arity;
    const bnif_param *params;
    int result;
    int fallible;
    int nfails;
    const int *fails;
    bnif_call_fn call;
} bnif_fn;

/* Statuses past every failure index, shared with the generated Blood wrapper. */
#define BNIF_BADARG 0xFFFFFF01u
#define BNIF_POISONED 0xFFFFFF02u
#define BNIF_EXHAUSTED 0xFFFFFF03u

/* Blood calls this with the packed result while its buffer is still alive, so
   nothing has to be handed across and freed later. */
__attribute__((visibility("hidden")))
void bnif_emit(uint64_t handle, uint32_t status, const uint8_t *data, size_t len) {
    bnif_ctx *ctx = (bnif_ctx *)(uintptr_t)handle;
    const bnif_fn *fn = ctx->fn;
    if (status > (uint32_t)fn->nfails) return;
    int type = status ? fn->fails[status - 1] : fn->result;
    bnif_reader r = {data, len ? data + len : data, NULL};
    ERL_NIF_TERM term;
    if (!bnif_decode(ctx->env, &r, type, &term) || r.p != r.end) {
        ctx->fault = r.fault ? r.fault : "malformed_result";
        return;
    }
    if (status)
        term = enif_make_tuple2(ctx->env, bnif_error, term);
    else if (fn->fallible && bnif_types[type].kind != BNIF_UNIT)
        term = enif_make_tuple2(ctx->env, bnif_ok, term);
    ctx->term = term;
    ctx->done = 1;
}

static int bnif_ptr_cmp(const void *a, const void *b) {
    uintptr_t x = (uintptr_t)*(bnif_resource *const *)a, y = (uintptr_t)*(bnif_resource *const *)b;
    return (x > y) - (x < y);
}

static ERL_NIF_TERM bnif_invoke(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[],
                                const bnif_fn *fn) {
    bnif_buf args = {0};
    bnif_direct direct[BNIF_MAX_ARGS];
    bnif_resource *refs[BNIF_MAX_ARGS];
    int nrefs = 0;
    if (argc != fn->arity || argc > BNIF_MAX_ARGS) return enif_make_badarg(env);

    for (int i = 0; i < argc; i++) {
        const bnif_param *p = &fn->params[i];
        int ok;
        if (p->mode == BNIF_BYTES) {
            ErlNifBinary bin;
            ok = enif_inspect_binary(env, argv[i], &bin);
            if (ok) { direct[i].data = bin.data; direct[i].size = bin.size; }
        } else if (p->mode == BNIF_REF) {
            void *obj;
            int slot = bnif_resource_slot(p->type);
            ok = slot >= 0 && enif_get_resource(env, argv[i], bnif_resource_types[slot], &obj);
            if (ok) {
                bnif_resource *res = obj;
                if (res->image != &bnif_image) {
                    bnif_buf_free(&args);
                    return bnif_raise(env, "stale_resource");
                }
                for (int j = 0; j < nrefs; j++) ok = ok && refs[j] != res;
                refs[nrefs++] = res;
                direct[i].raw = res->raw;
            }
        } else {
            ok = bnif_encode(env, argv[i], p->type, &args);
        }
        if (!ok) {
            bnif_buf_free(&args);
            return enif_make_badarg(env);
        }
    }

    /* One caller at a time per value, always locked in address order. */
    qsort(refs, (size_t)nrefs, sizeof *refs, bnif_ptr_cmp);
    int poisoned = 0;
    for (int i = 0; i < nrefs; i++) {
        enif_mutex_lock(refs[i]->lock);
        poisoned |= !refs[i]->drop;
    }
    bnif_ctx ctx = {env, fn, 0, NULL, 0, 0};
    uint32_t status = BNIF_POISONED;
    if (!poisoned) {
        status = fn->call((uint64_t)(uintptr_t)&ctx, args.p, args.len, direct);
        /* A trap leaves a zero sentinel, so read the record before trusting the status,
           and before `retire`, which clears it. */
        int trap = blood_last_trap_code();
        if (trap) {
            ctx.trap = 1;
            ctx.term = enif_make_tuple3(env, enif_make_atom(env, "blood_trap"),
                enif_make_int(env, trap),
                enif_make_string(env, blood_last_trap_msg(), ERL_NIF_LATIN1));
            for (int i = 0; i < nrefs; i++)
                if (refs[i]->retire(refs[i]->raw)) refs[i]->drop = NULL;
        }
    }
    for (int i = nrefs; i-- > 0;) enif_mutex_unlock(refs[i]->lock);
    bnif_buf_free(&args);

    if (ctx.trap) return enif_raise_exception(env, ctx.term);
    if (status == BNIF_BADARG) return enif_make_badarg(env);
    if (status == BNIF_POISONED) return bnif_raise(env, "poisoned_resource");
    if (status == BNIF_EXHAUSTED) return bnif_raise(env, "too_many_resources");
    if (!ctx.done) return bnif_raise(env, ctx.fault ? ctx.fault : "no_result");
    return ctx.term;
}

/* ---- loading ---- */

static int bnif_setup(ErlNifEnv *env) {
    Dl_info info;
    /* Blood registers thread-exit hooks in this image and scheduler threads outlive a
       purge, so hold a reference that is never released. */
    if (!dladdr(&bnif_image, &info) ||
        !dlopen(info.dli_fname, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE))
        return 1;
    bnif_true = enif_make_atom(env, "true");
    bnif_false = enif_make_atom(env, "false");
    bnif_nil = enif_make_atom(env, "nil");
    bnif_ok = enif_make_atom(env, "ok");
    bnif_error = enif_make_atom(env, "error");
    for (int i = 0; i < bnif_type_count; i++)
        for (int j = 0; bnif_types[i].atoms && j < bnif_types[i].n; j++)
            bnif_types[i].atoms[j] = enif_make_atom(env, bnif_types[i].names[j]);
    for (int i = 0; i < bnif_resource_count; i++) {
        bnif_resource_types[i] = enif_open_resource_type(env, NULL, bnif_resources[i].name,
            bnif_resource_dtor, ERL_NIF_RT_CREATE | ERL_NIF_RT_TAKEOVER, NULL);
        if (!bnif_resource_types[i]) return 2;
    }
    return 0;
}

static int bnif_load(ErlNifEnv *env, void **priv, ERL_NIF_TERM info) {
    (void)priv; (void)info;
    return bnif_setup(env);
}

static int bnif_upgrade(ErlNifEnv *env, void **priv, void **old, ERL_NIF_TERM info) {
    (void)priv; (void)old; (void)info;
    return bnif_setup(env);
}
