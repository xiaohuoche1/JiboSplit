#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CC=${CC:-clang}
# -Wno-newline-eof: some editors/tools strip the final newline when a file is
# saved through the GitHub API; that must not turn into a -Werror build break.
CFLAGS="-std=c11 -Wall -Wextra -Werror -pedantic -Wno-newline-eof"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
"$CC" $CFLAGS -O2 Tests/test_core.c -lm -o "$TMP/core"
printf '%s\n' '== ordinary optimized C11 =='
"$TMP/core"
"$CC" $CFLAGS -O1 -g -fsanitize=undefined -fno-sanitize-recover=all Tests/test_core.c -lm -o "$TMP/core-ubsan"
printf '%s\n' '== UBSan C11 =='
"$TMP/core-ubsan"
"$CC" $CFLAGS -O2 Tests/test_cleanup.c -o "$TMP/cleanup"
"$TMP/cleanup"
"$CC" $CFLAGS -O1 -g -fsanitize=undefined -fno-sanitize-recover=all Tests/test_cleanup.c -o "$TMP/cleanup-ubsan"
"$TMP/cleanup-ubsan"
python3 Tests/test_deployment.py
python3 Tests/test_prefs_contract.py