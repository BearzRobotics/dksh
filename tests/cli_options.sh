#!/bin/bash
# Command-line option tests (SPEC 4.1).
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
d="$(readlink -f "${1:-$root/zig-out/usr/bin/dksh}")"
fail=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi
}
want_version="$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' "$root/build.zig.zon")"
check "--version matches build.zig.zon" "dksh $want_version" "$("$d" --version)"
check "-v" "$("$d" --version)" "$("$d" -v)"
"$d" --lsp --dap </dev/null >/dev/null 2>&1; check "--lsp takes no other option" "2" "$?"
check "--welcome prints the welcome" "Welcome to dksh." "$("$d" --welcome | sed -n '1s/\(dksh\.\).*/\1/p')"
check "-c with args" '["one", "two"]' "$("$d" -c 'print(args)' one two)"
check "-x traces expanded argv" "+ -c:2: echo 'a b' 'it'\\''s'" "$("$d" -x -c 'var f = "a b"
echo $f "it'"'"'s"' 2>&1 >/dev/null)"
check "-x does not change stdout" "a b" "$("$d" -x -c 'var f = "a b"
echo $f' 2>/dev/null)"
check "clustered -xc" "+ -c:1: echo hi" "$("$d" -xc 'echo hi' 2>&1 >/dev/null)"
check "-x names the function" "+ -c:1 f: echo hi" "$("$d" -xc 'fn f() { echo hi }
f()' 2>&1 >/dev/null)"
check "-x shows control characters as escapes" "+ -c:2: echo 'a\x1bb\nc'" "$("$d" -x -c 'var f = "a\u{1b}b\nc"
echo $f' 2>&1 >/dev/null)"
check "no color when stderr is not a terminal" "0" "$("$d" -c 'error("x")' 2>&1 | grep -c $'\e')"
"$d" -c 'sh -c "exit 42"' >/dev/null 2>&1; check "uncaught failure keeps the command's status" "42" "$?"
"$d" -c 'var x = $(sh -c "exit 5")' >/dev/null 2>&1; check "failed \$() keeps the command's status" "5" "$?"
ls /nonexistent-x >/dev/null 2>&1; lsst=$?  # 2 from GNU ls, 1 from BSD ls
check "failed \$() names the expanded command" "error: command failed with status $lsst: ls /nonexistent-x" "$("$d" -c 'var d = "/nonexistent-x"
var o = $(ls $d)' 2>&1 | grep '^error')"
check "+e continues after failure" "survived" "$("$d" +e -c 'false
echo survived')"
"$d" -e -c 'false' >/dev/null 2>&1; check "-e stops on failure (status)" "1" "$?"
# The debugger needs a terminal; setsid takes it away. (tests/interactive has the rest.)
"$d" --debug >/dev/null 2>&1; check "--debug needs a script (status)" "2" "$?"
if command -v setsid >/dev/null; then
check "--debug without a terminal" "dksh: --debug needs a terminal, or --ex COMMAND to give it commands (--ex 'b main' --ex c)" "$(setsid -w "$d" --debug -c 'print(1)' 2>&1 </dev/null)"
check "debug.breakpoint() without a terminal does nothing" "went on" "$(setsid -w "$d" -c 'debug.breakpoint()
print("went on")' 2>&1 </dev/null)"
else echo "skip the two checks without a terminal: no setsid"; fi
check "a script's own --debug reaches it" "true" "$("$d" -c 'print(cli.parse({}).debug)' --debug)"
"$d" -n -c 'x = 1' >/dev/null 2>&1; check "-n reports errors (status)" "2" "$?"
check "-n runs nothing" "" "$("$d" -n -c 'echo ran')"
check "--dump-ast prints the tree" '(var x 1)  ; 1:1' "$("$d" --dump-ast -c 'var x = 1')"
check "--dump-ast runs nothing" "" "$("$d" --dump-ast -c 'echo ran' | grep -c '^ran$' | sed 's/^0$//')"
check "--tree draws an ASCII tree" "$(printf 'Program\n`-- var x   [1:1]\n    `-- +\n        |-- 1\n        `-- 2')" "$("$d" --tree -c 'var x = 1 + 2')"
"$d" --tree -c 'x = 1' >/dev/null 2>&1; check "--tree reports errors (status)" "2" "$?"

check "--flowchart draws the control flow" "$(printf '== top level\n   ( start )\n      |\n1  [ echo hi ]\n      |\n   ( end )')" "$("$d" --flowchart -c 'echo hi')"
check "--flowchart runs nothing" "" "$("$d" --flowchart=edges -c 'echo ran >&2' 2>&1 >/dev/null | grep '^ran')"
check "--function picks one chart" "== fn g()    line 1" "$("$d" --flowchart --function=g -c 'fn f() { }; fn g() { }' | grep '^==')"
"$d" --flowchart --function=no -c 'fn f() { }' >/dev/null 2>&1; check "--function unknown (status)" "2" "$?"
"$d" --function=f -c '1' >/dev/null 2>&1; check "--function needs --flowchart" "2" "$?"
"$d" --flowchart=png -c '1' >/dev/null 2>&1; check "--flowchart format checked" "2" "$?"
"$d" --flowchart </dev/null >/dev/null 2>&1; check "--flowchart needs a script" "2" "$?"
"$d" --ratio=16:9 --flowchart -c '1' >/dev/null 2>&1; check "--ratio needs svg (status)" "2" "$?"
"$d" --flowchart=svg --ratio=banana -c '1' >/dev/null 2>&1; check "--ratio checked (status)" "2" "$?"
"$d" --flowchart=svg --columns=0 -c '1' >/dev/null 2>&1; check "--columns checked (status)" "2" "$?"
"$d" --flowchart --calls=on -c '1' >/dev/null 2>&1; check "--calls needs svg or edges (status)" "2" "$?"
check "--flowchart=edges lists calls" "call 1 direct fn f()    line 1" "$("$d" --flowchart=edges -c 'fn f() { }; f()' | grep '^call')"
check "--calls=off lists none" "" "$("$d" --flowchart=edges --calls=off -c 'fn f() { }; f()' | grep '^call')"
check "--columns frames every chart" "4" "$("$d" --flowchart=svg --columns=3 -c 'fn a() { }; fn b() { }; fn c() { }; a()' | grep -c 'class="frame"')"
"$d" --flowchart -c 'x = 1' >/dev/null 2>&1; check "--flowchart reports errors (status)" "2" "$?"
"$d" -z >/dev/null 2>&1; check "unknown option (status)" "2" "$?"
"$d" -c >/dev/null 2>&1; check "-c without argument (status)" "2" "$?"
check "-i reads commands from a pipe" "piped" "$(printf 'echo piped\nexit\n' | "$d" -i 2>&1 | grep -o piped | head -1)"
"$d" /nonexistent.dksh >/dev/null 2>&1; check "missing script (status)" "127" "$?"
# Shebang handling: a script naming another interpreter belongs to that interpreter.
tmp="$(mktemp -d)"
if [ -x /usr/bin/bash ]; then
printf '#!/usr/bin/bash\narr=(1 2 3)\necho "bash ${#arr[@]} $1"\n' > "$tmp/b.sh"
check "bash shebang runs under bash" "bash 3 x" "$("$d" "$tmp/b.sh" x)"
else echo "skip bash shebang: no /usr/bin/bash"; fi
if command -v bash >/dev/null; then
printf '#!/usr/bin/env bash\nexit 7\n' > "$tmp/e.sh"
"$d" "$tmp/e.sh"; check "env bash shebang passes the exit status" "7" "$?"
else echo "skip env bash shebang: no bash"; fi
chmod +x "$tmp/b.sh"
[ -x /usr/bin/bash ] && check "executable bash script runs as a command" "bash 3 y" "$("$d" -c "$tmp/b.sh y")"
# A text file with no usable #! line is run by dksh itself, as sh and bash do; a binary one is not.
printf 'print("plain", args)\n' > "$tmp/n.dksh"; chmod +x "$tmp/n.dksh"
check "an executable text file with no #! runs as a dksh script" 'plain ["x y"]' "$("$d" -c "$tmp/n.dksh 'x y'")"
printf '\n#!/usr/bin/env dksh\nprint("late")\n' > "$tmp/l.dksh"; chmod +x "$tmp/l.dksh"
check "a blank line before the #! line still runs under dksh" "late" "$("$d" -c "$tmp/l.dksh")"
dd if="$d" of="$tmp/bin.dksh" bs=64 count=1 2>/dev/null; chmod +x "$tmp/bin.dksh"; "$d" -c "$tmp/bin.dksh" >/dev/null 2>&1; check "an executable binary file is not run as a script (status)" "126" "$?"
printf '#!/usr/bin/env dksh\nprint("dksh", args)\n' > "$tmp/d.dksh"
check "env dksh shebang stays dksh" 'dksh ["z"]' "$(PATH="$(dirname "$d"):$PATH" "$d" "$tmp/d.dksh" z)"
[ -f "$tmp/b.sh" ] && { "$d" -n "$tmp/b.sh" >/dev/null 2>&1; check "-n refuses to check a bash script (status)" "2" "$?"; }
printf '#!/no/such/interp\n' > "$tmp/m.sh"; "$d" "$tmp/m.sh" >/dev/null 2>&1; check "missing interpreter (status)" "127" "$?"
# Login shell: the profile is read in every mode, but not for plain -c or checks.
lh="$tmp/home"; mkdir -p "$lh/.config/dksh"
printf 'env.FROM_PROFILE = "yes"\n' > "$lh/.config/dksh/profile.dksh"
lenv() { HOME="$lh" XDG_CONFIG_HOME="$lh/.config" "$@"; }
check "-l -c reads profile.dksh" "yes" "$(lenv "$d" -l -c 'print(env.FROM_PROFILE)')"
if command -v bash >/dev/null; then
check "argv[0] starting with - is a login shell" "yes" "$(lenv bash -c "exec -a -dksh '$d' -c 'print(env.FROM_PROFILE)'")"
else echo "skip argv[0] login shell: needs bash exec -a"; fi
check "-l runs a script after the profile" "yes" "$(printf 'print(env.FROM_PROFILE)\n' > "$tmp/ls.dksh"; lenv "$d" -l "$tmp/ls.dksh")"
check "plain -c does not read the profile" "null" "$(lenv "$d" -c 'print(env.FROM_PROFILE)')"
check "-l -n does not execute the profile" "" "$(printf 'echo PROFILE-RAN\n' > "$lh/.config/dksh/profile.dksh"; lenv "$d" -l -n -c 'print(1)')"
# The shipped profile completes PATH: what the login gave stays first; the standard directories are added.
prof="$(dirname "$0")/../data/profile.dksh"
# Not this machine's profile.d, whose files add their own directories.
export DKSH_PROFILE_D="$tmp/no-profile.d"
pkg=""; [ "$(uname -s)" = NetBSD ] && pkg=":/usr/pkg/sbin:/usr/pkg/bin"
check "profile.dksh sets the standard PATH when there is none" "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin$pkg" "$(env -i DKSH_PROFILE_D="$DKSH_PROFILE_D" "$d" -c "source $prof
print(env.PATH)")"
check "profile.dksh adds the missing directories after the login's own" "/opt/x:/usr/bin:/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/sbin$pkg" "$(env -i DKSH_PROFILE_D="$DKSH_PROFILE_D" PATH=/opt/x:/usr/bin::/bin "$d" -c "source $prof
print(env.PATH)")"
check "ulimit sets and shows a soft limit" "256" "$("$d" -c 'ulimit -Sn 256
ulimit -Sn')"
"$d" -c 'ulimit -z' >/dev/null 2>&1; check "ulimit rejects unknown options (status)" "2" "$?"
# --test runs the test blocks and the declarations, not the script.
cat > "$tmp/t.dksh" <<'DKSH'
fn two() { return 2 }
echo SCRIPT-RAN
test "passes" { assert(two() == 2) }
test "fails" { assert(two() == 3, "two is two") }
DKSH
out="$("$d" --test "$tmp/t.dksh" 2>/dev/null)"; st=$?
check "--test reports each test and the counts" "$(printf 'ok   passes\nFAIL fails\n1 passed, 1 failed')" "$out"
check "--test fails when a test fails" "1" "$st"
check "--test says where" "1" "$("$d" --test "$tmp/t.dksh" 2>&1 >/dev/null | grep -c 't.dksh:4:')"
"$d" --test -c 'test "ok" { }' >/dev/null; check "--test succeeds when all pass" "0" "$?"
"$d" --test >/dev/null 2>&1; check "--test needs a script (status)" "2" "$?"
check "a normal run skips test blocks" "SCRIPT-RAN" "$("$d" "$tmp/t.dksh")"

# `edit` is not a builtin any more: it is an ordinary (missing) command.
PATH="$tmp/none" "$d" -c 'edit x' >/dev/null 2>&1; check "edit is not a builtin (status)" "127" "$?"
check "edit runs a program of that name" "edit x" "$(mkdir -p "$tmp/b"; printf '#!/bin/sh\necho edit "$@"\n' > "$tmp/b/edit"; chmod +x "$tmp/b/edit"; PATH="$tmp/b:/usr/bin:/bin" "$d" -c 'edit x')"

# a file that cannot be run says why (status 126)
: > "$tmp/plain"
"$d" -c "$tmp/plain" 2>&1 | grep -q 'plain is not executable'; check "not executable: message" "0" "$?"
"$d" -c "$tmp/plain" >/dev/null 2>&1; check "not executable: status" "126" "$?"
"$d" -c "$tmp/plain" 2>&1 | grep -q 'chmod +x' ; check "not executable: names chmod" "0" "$?"
"$d" -c "$tmp" 2>&1 | grep -q 'is a directory'; check "a directory says so" "0" "$?"
printf '#!/no/such/interpreter\necho hi\n' > "$tmp/badi"; chmod +x "$tmp/badi"
"$d" -c "$tmp/badi" 2>&1 | grep -q 'interpreter /no/such/interpreter named on its #! line was not found'; check "missing interpreter is named" "0" "$?"
"$d" -c "$tmp/badi" >/dev/null 2>&1; check "missing interpreter: status" "126" "$?"
printf '#!%s\necho hi\n' "$tmp/plain" > "$tmp/badj"; chmod +x "$tmp/badj"
"$d" -c "$tmp/badj" 2>&1 | grep -q 'is not executable'; check "interpreter without x bit is named" "0" "$?"

# A name that is also a variable or function still takes `--words`.
check "--option after a declared name is a command" "a --color" "$("$d" -c 'fn echo(...a) { command echo a @a }
echo --color')"
check "-- after a declared name is a command" "-- -- f" "$("$d" -c 'var echo = null
echo -- -- f')"
check "x-- still steps" "1 3" "$("$d" -c 'var x = 2
var y = 2
x--  # one
for (var i = 0; i < 1; i++) { y++ }
print(x, y)')"

check "a program after |> though its name is declared" "b" "$("$d" -c 'var grep = null
printf "a\nb\n" |> grep b')"

check "--option after && on a declared name" "RAN --x" "$("$d" -c 'fn grep(...a) { print("RAN", text.join(a, " ")) }
true && grep --x' 2>&1)"
check "a blank after |> command does not change the meaning" 'var x = ("" |> command)' "$(printf 'var x = (""|> command )\n' | "$d" fmt -)"
"$d" -n -c 'fn f(a, a) {}' 2>&1 | grep -q 'listed twice'; check "a parameter named twice is refused" "0" "$?"
printf 'var v = 1\nconst c = 2\nfn f() { }\n' > "$tmp/again.dksh"
check "source reloads a file at an interactive shell" "ok" "$(printf 'source %s\nsource %s\nprint("ok")\n' "$tmp/again.dksh" "$tmp/again.dksh" | "$d" -i 2>/dev/null | grep -o ok)"
"$d" -c "source $tmp/again.dksh; source $tmp/again.dksh" >/dev/null 2>&1; check "a script still cannot declare twice" "1" "$?"
: > "$tmp/.bashrc"
"$d" -c "source $tmp/.bashrc" 2>&1 | grep -q 'is a bash file'; check "source of a bash file says so" "0" "$?"
# dksh config: the file under XDG_CONFIG_HOME, comments kept, nothing written
# for a value already in effect.
cfg() { XDG_CONFIG_HOME="$tmp/cfg" EDITOR= NO_COLOR= "$d" config "$@"; }
cfg set tables on; check "config: the default writes nothing" "no" "$([ -e "$tmp/cfg/dksh/config.toml" ] && echo yes || echo no)"
mkdir -p "$tmp/cfg/dksh"; printf '# mine\n' > "$tmp/cfg/dksh/config.toml"
cfg set tables off; check "config: set and get" "off" "$(cfg get tables)"
cfg reset tables; check "config: reset keeps comments" "# mine" "$(cat "$tmp/cfg/dksh/config.toml")"
cfg set color maybe >/dev/null 2>&1; check "config: a value not allowed" "2" "$?"
cfg set colour on >/dev/null 2>&1; check "config: an unknown name" "2" "$?"
printf 'x =\n' > "$tmp/cfg/dksh/config.toml"
cfg set tables off >/dev/null 2>&1; check "config: a broken file is refused" "1" "$?"
check "config: and left alone" "x =" "$(cat "$tmp/cfg/dksh/config.toml")"
cfg tui </dev/null >/dev/null 2>&1; check "config tui needs a terminal" "2" "$?"

check "help is plain text through a pipe" "path.base (function)" "$("$d" -c 'help --text path.base' | head -1)"
check "help --example prints only the code" "cd /" "$("$d" -c 'help --example cd' | head -1)"
check "help --example with no name is a usage error" "2" "$("$d" -c 'try { help --example } catch (e) { print(e.status) }' 2>/dev/null)"
check "help points to man for a program" "See its manual: man ls" "$("$d" -c 'help ls' | tail -1)"
rm -rf "$tmp"
exit $fail
