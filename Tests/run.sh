#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CC=${CC:-clang}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
"$CC" -std=c11 -Wall -Wextra -Werror -pedantic -O2 Tests/test_core.c -lm -o "$TMP/core"
printf '%s\n' '== ordinary optimized C11 =='
"$TMP/core"
"$CC" -std=c11 -Wall -Wextra -Werror -pedantic -O1 -g -fsanitize=undefined -fno-sanitize-recover=all Tests/test_core.c -lm -o "$TMP/core-ubsan"
printf '%s\n' '== UBSan C11 =='
"$TMP/core-ubsan"
"$CC" -std=c11 -Wall -Wextra -Werror -pedantic -O2 Tests/test_cleanup.c -o "$TMP/cleanup"
"$TMP/cleanup"
"$CC" -std=c11 -Wall -Wextra -Werror -pedantic -O1 -g -fsanitize=undefined -fno-sanitize-recover=all Tests/test_cleanup.c -o "$TMP/cleanup-ubsan"
"$TMP/cleanup-ubsan"
python3 Tests/test_deployment.py
python3 Tests/test_prefs_contract.py
