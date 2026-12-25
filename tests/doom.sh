#!/bin/bash
# The Doom example's rules, played without a terminal: walls stop the player, a door
# opens when used, the exit switch ends the level, the pistol kills what it hits, and
# the SDL window path (through ffi, with SDL's dummy video driver) draws what dksh drew.
# Skipped when there is no Doom WAD (DOOM_WAD names one) or, for the window, no SDL2.
dksh="$(readlink -f "${1:-zig-out/usr/bin/dksh}")"
cd "$(dirname "$0")/.." || exit 1
doom="examples/doom/doom.dksh"
# The window test needs the dksh-ffi helper, which `zig build` installs beside the installed dksh, not beside the one in the build cache.
[ -z "${DKSH_FFI:-}" ] && [ -x zig-out/usr/bin/dksh-ffi ] && export DKSH_FFI="$PWD/zig-out/usr/bin/dksh-ffi"
wadarg="${DOOM_WAD:-}"
if ! "$dksh" "$doom" --list $wadarg >/dev/null 2>&1; then echo "doom: skipped (no Doom WAD found; DOOM_WAD names one)"; exit 0; fi
fail=0
case_() { # name, expected substring, args...
    local name="$1" want="$2"; shift 2
    got="$("$dksh" "$doom" "$@" $wadarg 2>&1 | tail -1)"
    if [[ "$got" == *"$want"* ]]; then echo "ok   doom: $name"; else echo "FAIL doom: $name: wanted '$want', got '$got'"; fail=1; fi
}
case_ "the start"                  "at 1056,-3616 facing 90 in sector 29" --keys "."
case_ "a wall stops the player"    "at 1056,-3654 facing 270"             --at 1056,-3616,270 --keys "wwwwwwwwwwwwwwwwwwwwwwwwwwww"
case_ "a closed door blocks"       "at 1508,-2496 facing 0"               --at 1470,-2496,0 --keys "wwwwwwwwwwwwwwwwww"
case_ "an opened door lets through" "at 1850,-2496 facing 0 in sector 15" --at 1470,-2496,0 --keys "wwwww ..............wwwwwwwwwwwwwwwwww"
case_ "the exit switch"            "level complete"                       --at 2940,-4768,180 --keys " "
case_ "the pistol kills an imp"    "kills 1; killed a monster"            --at 3300,-3472,0 --keys "$(printf 'f.....%.0s' {1..14})"     # 14 shots: even 5 damage each kills its 60 health
out="$("$dksh" examples/doom/doom-ffi.dksh --selftest $wadarg 2>&1 | tail -3 | tr '\n' ' ')"
if [[ "$out" == *"identical"*"moved the player: true; key up stopped it: true"*"menu: opens true, closes true, restart true, quit true"* ]]; then echo "ok   doom: the SDL window through ffi"
elif [[ "$out" == *"libSDL2"* || "$out" == *"dksh-ffi"* || "$out" == *"helper"* ]]; then echo "doom: window test skipped (no SDL2 or dksh-ffi)"
else echo "FAIL doom: window: $out"; fail=1; fi
# the sound path: a lump becomes a WAV file (this broke once because a function was named like a built-in group)
snd="$(mktemp)"
cat > "$snd" <<EOT
import "$PWD/examples/doom/wad" as wad
import "$PWD/examples/doom/sound" as sound
sound.start(wad.open(wad.locate("$wadarg")), "")
var f = sound.wav("DSPISTOL")
print(bytes.slice(file.read(f), 0, 4) + " " + str(bytes.len(file.read(f)) > 44))
sound.stop()
EOT
out="$("$dksh" "$snd" 2>&1 | tail -1)"; rm -f "$snd"
if [ "$out" = "RIFF true" ]; then echo "ok   doom: a sound lump becomes a WAV file"; else echo "FAIL doom: sound: $out"; fail=1; fi
exit $fail
