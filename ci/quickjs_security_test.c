// Engine-level checks for the QuickJS security fixes applied in third-party/quickjs-ng.
//
// These are behavioural: each case either crashes, leaks, or silently accepts source that
// upstream refuses on the pre-fix engine. Run through ci/quickjs_check.sh, which compiles this
// file together with the vendored engine sources and the shim.
//
// Cases, with the upstream commit each pins:
//   3ad65ada33  Map/Set clear() with an iterator stored as a value   (use-after-free)
//   45c5b9b734  WeakRef as a WeakMap value                          (abort in reset_weak_ref)
//   3e236cb0ac  direct eval with many closure variables             (out-of-bounds read)
//   8f0d3b6193  mapped arguments with many captured variables       (out-of-bounds read)
//   ca3594dae5  `await using` in a for head outside async functions (use-after-return)
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#include "quickjs.h"

#define LOG(...) do { printf(__VA_ARGS__); fflush(stdout); } while (0)

static int failures = 0;

static JSContext *ctx;
static JSRuntime *rt;

static void eval_expect_ok(const char *name, const char *src) {
    JSValue v = JS_Eval(ctx, src, strlen(src), name, JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        JSValue e = JS_GetException(ctx);
        const char *s = JS_ToCString(ctx, e);
        printf("FAIL %-42s exception: %s\n", name, s ? s : "?");
        if (s) JS_FreeCString(ctx, s);
        JS_FreeValue(ctx, e);
        failures++;
    } else {
        printf("ok   %-42s\n", name);
    }
    JS_FreeValue(ctx, v);
}

static void eval_expect_syntax_error(const char *name, const char *src, int module) {
    JSValue v = JS_Eval(ctx, src, strlen(src), name, module ? JS_EVAL_TYPE_MODULE : JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        JSValue e = JS_GetException(ctx);
        const char *s = JS_ToCString(ctx, e);
        printf("ok   %-42s rejected (%s)\n", name, s ? s : "?");
        if (s) JS_FreeCString(ctx, s);
        JS_FreeValue(ctx, e);
    } else {
        printf("FAIL %-42s accepted, should be a SyntaxError\n", name);
        failures++;
    }
    JS_FreeValue(ctx, v);
}

int main(void) {
    rt = JS_NewRuntime();
    if (!rt) { printf("no runtime\n"); return 2; }
    ctx = JS_NewContext(rt);
    if (!ctx) { printf("no context\n"); return 2; }

    // 3ad65ada33: Map.clear() / Set.clear() with an iterator stored as a value.
    eval_expect_ok("map-clear-iterator-value-uaf", "\
      (function () {\n\
        const m = new Map();\n\
        m.set('a', 0);\n\
        m.set('b', 1);\n\
        let it = m.keys();\n\
        it.next(); it.next();\n\
        m.set('a', it);\n\
        it = null;\n\
        m.delete('b');\n\
        m.clear();\n\
        if (m.size !== 0) throw new Error('size ' + m.size);\n\
      })();\n\
      (function () {\n\
        const s = new Set();\n\
        s.add('a'); s.add('b');\n\
        let it = s.values();\n\
        it.next(); it.next();\n\
        s.add(it);\n\
        it = null;\n\
        s.delete('b');\n\
        s.clear();\n\
        if (s.size !== 0) throw new Error('size ' + s.size);\n\
      })();\n");

    // 45c5b9b734: WeakRef as a WeakMap value, reset_weak_ref abort.
    eval_expect_ok("weakref-in-weakmap-setup", "\
      globalThis.__key = {};\n\
      globalThis.__wm = new WeakMap();\n\
      (function () {\n\
        let target = {};\n\
        globalThis.__wm.set(globalThis.__key, new WeakRef(target));\n\
      })();\n");
    JS_RunGC(rt);
    eval_expect_ok("weakref-in-weakmap-reset", "\
      (function () {\n\
        if (globalThis.__wm.get(globalThis.__key).deref() !== undefined) throw new Error('target alive');\n\
      })();\n");

    // 3e236cb0ac: direct eval with many closure variables.
    eval_expect_ok("eval-many-closure-vars", "\
      (function () {\n\
        var a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,a15;\n\
        a0=1;a1=2;a2=3;a3=4;a4=5;a5=6;a6=7;a7=8;\n\
        a8=9;a9=10;a10=11;a11=12;a12=13;a13=14;a14=15;a15=16;\n\
        var r = eval('a0+a15');\n\
        if (r !== 17) throw new Error('eval ' + r);\n\
      })();\n");

    // 8f0d3b6193: mapped arguments with many captured variables.
    eval_expect_ok("mapped-arguments-many-vars", "\
      (function () {\n\
        function f(p0,p1,p2,p3,p4,p5,p6,p7,p8,p9,p10,p11,p12,p13,p14,p15) {\n\
          var c0=0,c1=1,c2=2,c3=3,c4=4,c5=5,c6=6,c7=7;\n\
          var g = function () { return c0+c1+c2+c3+c4+c5+c6+c7; };\n\
          p0 = 100;\n\
          return g() + arguments[0];\n\
        }\n\
        var r = f(1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16);\n\
        if (r !== 128) throw new Error('mapped ' + r);\n\
      })();\n");

    // ca3594dae5: `await using` in a for head outside an async function is a SyntaxError.
    eval_expect_syntax_error("await-using-for-head-in-normal-fn",
        "function f() { for (await using x of []) {} }", 0);
    eval_expect_syntax_error("await-using-for-head-in-module-fn",
        "function f() { for (await using x of []) {} } export { f };", 1);
    eval_expect_syntax_error("await-using-static-block",
        "class C { static { for (await using x of []) {} } }", 0);

    // The legal forms must keep compiling.
    eval_expect_ok("await-using-in-async-fn", "\
      (function () { async function f() { for (await using x of []) {} } return 1; })();\n");
    eval_expect_ok("for-await-of-in-async-fn", "\
      (function () { async function f() { for await (const x of []) {} } return 1; })();\n");
    eval_expect_ok("plain-for-of", "\
      (function () { var s=0; for (const x of [1,2,3]) s+=x; if (s!==6) throw new Error('sum '+s); })();\n");
    eval_expect_ok("using-declaration-in-block", "\
      (function () { let closed=0; { using r = { [Symbol.dispose]() { closed++; } }; } if (closed!==1) throw new Error('dispose '+closed); })();\n");

    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    printf("\n%s (%d failure%s)\n", failures ? "FAILED" : "all engine checks passed",
           failures, failures == 1 ? "" : "s");
    return failures ? 1 : 0;
}
