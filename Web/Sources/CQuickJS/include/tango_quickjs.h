// What Swift needs of QuickJS that its header gives only as macros, and the allocator and
// time limit `QuickJSEngine` (`Web/Sources/PaperScriptQuickJS`) runs every runtime with.
// Not part of QuickJS: written for Tango.
#ifndef TANGO_QUICKJS_H
#define TANGO_QUICKJS_H

#include <stddef.h>
#include <stdint.h>
#include "quickjs.h"

#ifdef __cplusplus
extern "C" {
#endif

/// A runtime whose memory counts against `limit` bytes of its own and against what all
/// runtimes together may hold (`tqjs_set_total_limit`), whose stack checks are made at
/// every entry (`tqjs_enter`), and whose running code stops once `tqjs_set_deadline` passes.
JSRuntime *tqjs_new_runtime(size_t limit);
void tqjs_free_runtime(JSRuntime *rt);
/// What all runtimes together may hold, in bytes; 0 for no limit.
void tqjs_set_total_limit(size_t limit);
/// What all runtimes hold now, in bytes.
size_t tqjs_total_allocated(void);
/// What one runtime holds now, in bytes.
size_t tqjs_allocated(JSRuntime *rt);

/// Seconds, to measure how long a script runs: the thread's CPU time on Apple platforms (as
/// JavaScriptCore's watchdog measures), the monotonic clock elsewhere.
double tqjs_now(void);
/// Running code is stopped once the clock passes `deadline` (seconds of `tqjs_now`); 0 for
/// never. Answers whether it stopped any since the last call.
void tqjs_set_deadline(JSRuntime *rt, double deadline);
/// Stops running code `seconds` after QuickJS first polls (within about ten thousand
/// operations of starting), so code that ends sooner never reads the clock.
void tqjs_arm(JSRuntime *rt, double seconds);
int tqjs_was_interrupted(JSRuntime *rt);
void tqjs_clear_interrupted(JSRuntime *rt);

/// Called as code is entered from outside: the stack is measured from here, with at most
/// `max_stack` bytes of it for JavaScript.
void tqjs_enter(JSRuntime *rt, size_t max_stack);

JSValue tqjs_undefined(void);
JSValue tqjs_null(void);
JSValue tqjs_bool(int value);
JSValue tqjs_number(double value);
int tqjs_tag(JSValueConst value);
int tqjs_is_exception(JSValueConst value);
/// The object a value refers to, as a number; 0 for a value that is not an object.
uintptr_t tqjs_object_identity(JSValueConst value);

/// A function that calls `callback` with `id`, the context and the arguments.
typedef JSValue (*tqjs_callback)(JSContext *ctx, int32_t id, int argc, JSValueConst *argv);
JSValue tqjs_new_function(JSContext *ctx, const char *name, int32_t id, tqjs_callback callback);

/// The line of `source:LINE` first named in an error's `stack`, or -1.
int tqjs_line_in_stack(const char *stack, size_t length, const char *file);

#ifdef __cplusplus
}
#endif

#endif
