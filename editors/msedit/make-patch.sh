#!/bin/sh
# Write dksh-syntax.patch, which adds dksh.lsh and its sample file to a
# microsoft/edit source tree, from the two files beside this script.
set -eu
cd "$(dirname "$0")"
add() { # source, path in the editor tree
    lines=$(($(wc -l < "$1")))  # BSD wc pads the number with blanks
    printf 'diff --git a/%s b/%s\nnew file mode 100644\n--- /dev/null\n+++ b/%s\n@@ -0,0 +1,%d @@\n' "$2" "$2" "$2" "$lines"
    sed 's/^/+/' "$1"
}
{
    add dksh.dksh assets/highlighting-tests/dksh.dksh
    add dksh.lsh crates/lsh/definitions/dksh.lsh
} > dksh-syntax.patch
