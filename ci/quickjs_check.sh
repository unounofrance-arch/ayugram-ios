#!/bin/sh
# Compiles the vendored QuickJS engine together with ci/quickjs_security_test.c and runs it.
#
# The engine is built from the same five sources the app links (see third-party/quickjs-ng/BUILD),
# so a fix that does not compile, or that regresses one of the six security patches, fails here in
# seconds instead of an hour into an iOS build. Needs only a C compiler; the macOS runner has clang.
set -eu

CC="${CC:-cc}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Everything below runs from the repository root with relative paths: on Windows the shell hands
# out MSYS paths (/c/...) and /tmp that a native compiler cannot open.
cd "$ROOT"

OUT=".quickjs-check"
rm -rf "$OUT"
mkdir -p "$OUT"
trap 'rm -rf "$OUT"' EXIT

"$CC" -O1 -o "$OUT/quickjs_security_test" \
    ci/quickjs_security_test.c \
    third-party/quickjs-ng/quickjs/quickjs.c \
    third-party/quickjs-ng/quickjs/dtoa.c \
    third-party/quickjs-ng/quickjs/libregexp.c \
    third-party/quickjs-ng/quickjs/libunicode.c \
    third-party/quickjs-ng/shim/qjs_shim.c \
    -Ithird-party/quickjs-ng/include -Ithird-party/quickjs-ng/quickjs -lm

"$OUT/quickjs_security_test"
