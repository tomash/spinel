#!/bin/bash
# run-lists.sh TREE LIST OUT [JOBS]: every test of LIST that TREE has, at -O1 and with --int-overflow=promote.
# TREE must be fully built (make). Results: OUT/o1.txt and OUT/promote.txt, one line per test: ok, BAD or NOBUILD.
set -u
T=$(cd "$1" && pwd) || exit 1; L=$(cd "$(dirname "$2")" && pwd)/$(basename "$2"); mkdir -p "$3"; O=$(cd "$3" && pwd); J=${4:-$(nproc)}
export T O
one() {
  mode=$1; f=$2; n=$(basename "$f" .rb); d=$O/$mode
  [ -f "$T/$f.expected" ] || exit 0
  if [ "$mode" = o1 ]; then flags=-O1; else flags="--int-overflow=promote -O0"; fi
  cd "$T" || exit 1
  if ! timeout 300 ./bin/spinel $flags "$f" -o "$d/$n.bin" > "$d/$n.log" 2>&1; then echo "NOBUILD $n"; rm -f "$d/$n.bin"; exit 0; fi
  if timeout 20 "$d/$n.bin" 2>/dev/null </dev/null | cmp -s - "$f.expected"; then echo "ok $n"; else echo "BAD $n"; fi
  rm -f "$d/$n.bin"
}
export -f one
for mode in o1 promote; do
  mkdir -p "$O/$mode"
  xargs -P "$J" -I{} bash -c "one $mode {}" < "$L" > "$O/$mode.txt"
  echo "$mode: $(grep -c '^ok' "$O/$mode.txt") ok"; grep -v '^ok' "$O/$mode.txt" | sort
done
