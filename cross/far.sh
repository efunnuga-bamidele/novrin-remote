#!/bin/sh
# Both apps through a meeting point on the internet: NOVRIN_RELAY='name#key' sh cross/far.sh. Needs what run.sh needs. Practice screens only.
set -eu
: "${NOVRIN_RELAY:?the address of the meeting point, with #key}"
export NOVRIN_RELAY
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
children=
trap 'exec 7>&-; [ -z "$children" ] || kill $children 2>/dev/null || true; rm -rf "$work"' EXIT
code() { for _ in $(seq 500); do new=$(sed -n 's/^code //p' "$work/far" | tail -1); [ -n "$new" ] && [ "$new" != "${1:-}" ] && { echo "$new"; return; }; sleep 0.1; done; cat "$work/far" >&2; exit 1; }
cd "$here/../macos"
swift build --build-tests >"$work/build" 2>&1 || { tail -20 "$work/build"; exit 1; }
mkfifo "$work/7"
node "$here/desktop-host.js" <"$work/7" >"$work/far" 2>&1 & children=$!
exec 7>"$work/7"
echo "== The Mac sees and controls Windows/Linux"
one=$(code)
NOVRIN_CROSS_HOST="$one" swift test --skip-build --filter seesAndControlsTheDesktop >"$work/mac" 2>&1 7>&- && grep -q "with 1 test in" "$work/mac" || { grep -E "✘|error|Test run" "$work/mac"; cat "$work/far"; exit 1; }
for each in "did move" "did text héllo 👋" "clipboard from the Mac" "did ShiftLeft up"; do
  for _ in $(seq 50); do grep -qF -- "$each" "$work/far" && break; sleep 0.1; done
  grep -qF -- "$each" "$work/far" || { echo "MISSING: $each"; cat "$work/far"; exit 1; }
done
grep "Test run" "$work/mac"
echo "== Windows/Linux sees and controls the Mac"
NOVRIN_CROSS_FILE="$work/code" swift test --skip-build --filter isSeenAndControlled >"$work/mac" 2>&1 7>&- & other=$!; children="$children $other"
for _ in $(seq 500); do [ -s "$work/code" ] && break; sleep 0.1; done
node "$here/desktop-viewer.js" "$(cat "$work/code")" 7>&-
wait $other || { grep -E "✘|error|Test run" "$work/mac"; exit 1; }
grep "Test run" "$work/mac"
echo "ALL WELL"
