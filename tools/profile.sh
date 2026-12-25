#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# A flame graph of dksh running a script, to find what to make faster. Linux only: needs `perf` and Brendan Gregg's
# FlameGraph scripts (stackcollapse-perf.pl, flamegraph.pl, difffolded.pl; git clone https://github.com/brendangregg/FlameGraph).
#
#   tools/profile.sh tools/bench/arith.dksh              -> profile-out/arith.svg (where the CPU time goes)
#   tools/profile.sh --off-cpu tools/bench/spawn.dksh    -> profile-out/spawn-offcpu.svg (where it waits; needs root or
#                                                           kernel.perf_event_paranoid=-1)
#   tools/profile.sh --diff before.folded after.folded   -> profile-out/diff.svg (red: more time now, blue: less)
#   tools/profile.sh --all                               -> every benchmark in tools/bench
#
# The graph is of an optimized build that keeps its symbols (ReleaseFast, not stripped; stacks by frame pointer), made into zig-out-profile/.
# Each run also leaves NAME.folded next to the SVG, so a change can be compared with the same workload afterwards.
# FLAMEGRAPH=DIR names the FlameGraph checkout (default /stuff/agit/FlameGraph, ~/FlameGraph, or the PATH).
set -e
cd "$(dirname "$0")/.."
OUT=profile-out
FG=${FLAMEGRAPH:-}
if [ -z "$FG" ]; then
	for d in /stuff/agit/FlameGraph "$HOME/FlameGraph"; do [ -x "$d/flamegraph.pl" ] && FG=$d && break; done
fi
[ -z "$FG" ] && command -v flamegraph.pl >/dev/null 2>&1 && FG=$(dirname "$(command -v flamegraph.pl)")
[ -n "$FG" ] || { echo "profile.sh: FlameGraph not found; set FLAMEGRAPH=DIR" >&2; exit 2; }
command -v perf >/dev/null 2>&1 || { echo "profile.sh: perf not found" >&2; exit 2; }
mkdir -p "$OUT"

build() {
	zig build -Doptimize=ReleaseFast --prefix zig-out-profile >/dev/null
	DKSH=$PWD/zig-out-profile/usr/bin/dksh
}

profile() { # script [offcpu]
	script=$1
	name=$(basename "$script" | sed 's/\.[a-z]*$//')
	build
	case $script in
	*.sh) cmd="sh $script" ;;
	*) cmd="$DKSH $script" ;;
	esac
	# benchmarks may write files: run them in a scratch directory
	work=$(mktemp -d)
	abs=$(cd "$(dirname "$script")" && pwd)/$(basename "$script")
	case $script in *.sh) cmd="sh $abs" ;; *) cmd="$DKSH $abs" ;; esac
	if [ "$2" = off ]; then
		(cd "$work" && DKSH=$DKSH perf record -q -e sched:sched_switch --call-graph fp -o "$work/perf.data" -- $cmd >/dev/null) || {
			echo "profile.sh: off-CPU needs tracepoints (root, or kernel.perf_event_paranoid=-1)" >&2; exit 1; }
		suffix=-offcpu
	else
		(cd "$work" && DKSH=$DKSH perf record -q -F 997 --call-graph fp -o "$work/perf.data" -- $cmd >/dev/null)
		suffix=
	fi
	perf script -i "$work/perf.data" 2>/dev/null | "$FG/stackcollapse-perf.pl" > "$OUT/$name$suffix.folded"
	"$FG/flamegraph.pl" --title "dksh: $name$suffix" "$OUT/$name$suffix.folded" > "$OUT/$name$suffix.svg"
	echo "$OUT/$name$suffix.svg"
}

case "$1" in
--all) for f in tools/bench/*.dksh tools/bench/*.sh; do profile "$f" || true; done ;;
--off-cpu) shift; profile "$1" off ;;
--diff) "$FG/difffolded.pl" "$2" "$3" | "$FG/flamegraph.pl" --title "dksh: $2 -> $3 (red: more, blue: less)" > "$OUT/diff.svg"; echo "$OUT/diff.svg" ;;
"" | -h | --help) sed -n '2,15p' "$0" ;;
*) profile "$1" ;;
esac
