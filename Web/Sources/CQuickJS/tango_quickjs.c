// See include/tango_quickjs.h. Written for Tango; not part of QuickJS.
#include "tango_quickjs.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#if defined(__APPLE__)
#include <pthread.h>
#endif

// MARK: Memory

// Every block carries its size in front of it, so a runtime knows what it holds without
// asking the allocator (wasi-libc's and Darwin's answer differently).
#define HEADER 16

typedef struct {
    size_t allocated;
    size_t limit;
    double deadline;
    /* A limit armed but not yet started: the clock is read at QuickJS's first poll (every
       ten thousand or so operations), not at every call into a runtime, which is most of
       them over in less: a clock read is a call out of the module. */
    double armed;
    int interrupted;
} RuntimeState;

static _Atomic size_t total_allocated = 0;
static _Atomic size_t total_limit = 0;

static int reserve(RuntimeState *state, size_t size) {
    if (state->limit != 0 && state->allocated + size > state->limit) return 0;
    size_t limit = atomic_load(&total_limit);
    size_t before = atomic_fetch_add(&total_allocated, size);
    if (limit != 0 && before + size > limit) {
        atomic_fetch_sub(&total_allocated, size);
        return 0;
    }
    state->allocated += size;
    return 1;
}

static void release(RuntimeState *state, size_t size) {
    state->allocated -= size;
    atomic_fetch_sub(&total_allocated, size);
}

static size_t block_size(const void *ptr) {
    return ptr ? *(const size_t *)((const char *)ptr - HEADER) : 0;
}

static void *tracked_malloc(void *opaque, size_t size) {
    RuntimeState *state = opaque;
    if (size > SIZE_MAX - HEADER || !reserve(state, size)) return NULL;
    char *block = malloc(size + HEADER);
    if (!block) {
        release(state, size);
        return NULL;
    }
    *(size_t *)block = size;
    return block + HEADER;
}

static void *tracked_calloc(void *opaque, size_t count, size_t size) {
    if (size != 0 && count > SIZE_MAX / size) return NULL;
    void *ptr = tracked_malloc(opaque, count * size);
    if (ptr) memset(ptr, 0, count * size);
    return ptr;
}

static void tracked_free(void *opaque, void *ptr) {
    if (!ptr) return;
    char *block = (char *)ptr - HEADER;
    release(opaque, *(size_t *)block);
    free(block);
}

static void *tracked_realloc(void *opaque, void *ptr, size_t size) {
    RuntimeState *state = opaque;
    if (!ptr) return size == 0 ? NULL : tracked_malloc(opaque, size);
    if (size == 0) {
        tracked_free(opaque, ptr);
        return NULL;
    }
    size_t old = block_size(ptr);
    if (size > old) {
        if (size > SIZE_MAX - HEADER || !reserve(state, size - old)) return NULL;
    }
    char *block = realloc((char *)ptr - HEADER, size + HEADER);
    if (!block) {
        if (size > old) release(state, size - old);
        return NULL;
    }
    if (size < old) release(state, old - size);
    *(size_t *)block = size;
    return block + HEADER;
}

static const JSMallocFunctions tracked = {
    tracked_calloc, tracked_malloc, tracked_free, tracked_realloc, block_size,
};

// MARK: Time

double tqjs_now(void) {
    struct timespec now;
#if defined(__APPLE__)
    // The time the thread has run, as JavaScriptCore's watchdog counts it: tests that run
    // side by side do not take each other's time.
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &now);
#else
    // A page's module has one thread, running while it is called.
    clock_gettime(CLOCK_MONOTONIC, &now);
#endif
    return (double)now.tv_sec + (double)now.tv_nsec / 1e9;
}

static int interrupt(JSContext *ctx, void *opaque) {
    (void)ctx;
    RuntimeState *state = opaque;
    if (state->armed > 0) {
        state->deadline = tqjs_now() + state->armed;
        state->armed = 0;
        return 0;
    }
    if (state->deadline > 0 && tqjs_now() > state->deadline) {
        state->interrupted = 1;
        return 1;
    }
    return 0;
}

// MARK: Runtimes

JSRuntime *tqjs_new_runtime(size_t limit) {
    RuntimeState *state = calloc(1, sizeof(RuntimeState));
    if (!state) return NULL;
    state->limit = limit;
    JSRuntime *rt = JS_NewRuntime2(&tracked, state);
    if (!rt) {
        free(state);
        return NULL;
    }
    JS_SetRuntimeOpaque(rt, state);
    JS_SetInterruptHandler(rt, interrupt, state);
    // Nothing blocks: there are no Atomics.wait and no threads.
    JS_SetCanBlock(rt, false);
    return rt;
}

void tqjs_free_runtime(JSRuntime *rt) {
    RuntimeState *state = JS_GetRuntimeOpaque(rt);
    JS_FreeRuntime(rt);
    free(state);
}

void tqjs_set_total_limit(size_t limit) { atomic_store(&total_limit, limit); }
size_t tqjs_total_allocated(void) { return atomic_load(&total_allocated); }
size_t tqjs_allocated(JSRuntime *rt) { return ((RuntimeState *)JS_GetRuntimeOpaque(rt))->allocated; }

void tqjs_set_deadline(JSRuntime *rt, double deadline) {
    RuntimeState *state = JS_GetRuntimeOpaque(rt);
    state->deadline = deadline;
    state->armed = 0;
}

void tqjs_arm(JSRuntime *rt, double seconds) {
    RuntimeState *state = JS_GetRuntimeOpaque(rt);
    state->deadline = 0;
    state->armed = seconds;
}

int tqjs_was_interrupted(JSRuntime *rt) { return ((RuntimeState *)JS_GetRuntimeOpaque(rt))->interrupted; }
void tqjs_clear_interrupted(JSRuntime *rt) { ((RuntimeState *)JS_GetRuntimeOpaque(rt))->interrupted = 0; }

// MARK: The stack

void tqjs_enter(JSRuntime *rt, size_t max_stack) {
    uintptr_t here = (uintptr_t)__builtin_frame_address(0);
    // What is left below here, less room for the C that runs past QuickJS's checks.
    uintptr_t bottom = 0;
#if defined(__APPLE__)
    pthread_t thread = pthread_self();
    bottom = (uintptr_t)pthread_get_stackaddr_np(thread) - pthread_get_stacksize_np(thread);
#endif
    // WebAssembly: the stack comes first in memory (`--stack-first`) and grows down to 0.
    const uintptr_t margin = 64 * 1024;
    size_t left = here > bottom + margin ? here - bottom - margin : 0;
    size_t size = max_stack < left ? max_stack : left;
    JS_UpdateStackTop(rt);
    // A size of 0 means no limit to QuickJS: a stack this short gets the smallest one.
    JS_SetMaxStackSize(rt, size > 0 ? size : 1);
}

// MARK: Values

JSValue tqjs_undefined(void) { return JS_UNDEFINED; }
JSValue tqjs_null(void) { return JS_NULL; }
JSValue tqjs_bool(int value) { return value ? JS_TRUE : JS_FALSE; }
JSValue tqjs_number(double value) { return JS_NewFloat64(NULL, value); }
int tqjs_tag(JSValueConst value) { return JS_VALUE_GET_TAG(value); }
int tqjs_is_exception(JSValueConst value) { return JS_IsException(value); }

uintptr_t tqjs_object_identity(JSValueConst value) {
    return JS_IsObject(value) ? (uintptr_t)JS_VALUE_GET_PTR(value) : 0;
}

// MARK: Functions

static tqjs_callback installed_callback = NULL;

static JSValue trampoline(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv, int magic, JSValueConst *data) {
    (void)this_val;
    (void)data;
    if (!installed_callback) return JS_UNDEFINED;
    return installed_callback(ctx, magic, argc, argv);
}

JSValue tqjs_new_function(JSContext *ctx, const char *name, int32_t id, tqjs_callback callback) {
    installed_callback = callback;
    JSValue function = JS_NewCFunctionData(ctx, trampoline, 0, id, 0, NULL);
    if (JS_IsException(function) || !name) return function;
    JSAtom atom = JS_NewAtom(ctx, "name");
    JS_DefinePropertyValue(ctx, function, atom, JS_NewString(ctx, name), JS_PROP_CONFIGURABLE);
    JS_FreeAtom(ctx, atom);
    return function;
}

// MARK: Errors

int tqjs_line_in_stack(const char *stack, size_t length, const char *file) {
    size_t name = strlen(file);
    if (!stack || name == 0) return -1;
    for (size_t i = 0; i + name + 1 < length; i++) {
        if (memcmp(stack + i, file, name) != 0 || stack[i + name] != ':') continue;
        // Only where the name starts a location: after "at " or "(".
        if (i > 0 && stack[i - 1] != ' ' && stack[i - 1] != '(') continue;
        size_t j = i + name + 1;
        int line = 0, digits = 0;
        while (j < length && stack[j] >= '0' && stack[j] <= '9' && digits < 9) {
            line = line * 10 + (stack[j] - '0');
            j++;
            digits++;
        }
        if (digits > 0) return line;
    }
    return -1;
}
