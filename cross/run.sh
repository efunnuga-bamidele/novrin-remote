#!/bin/sh
# Lets the real programs of the systems talk to each other over 127.0.0.1. Nothing of this computer is seen, moved, typed or sent into the network.
# Needs a Mac with Xcode, Node.js with the packages of desktop/, and Python 3. With ANDROID_HOME set the Android app is tried too.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
children=
trap 'exec 7>&- 8>&- 9>&-; [ -z "$children" ] || kill $children 2>/dev/null || true; rm -rf "$work"' EXIT
link() { # the newest link in file $1, other than $2
  for _ in $(seq 100); do
    new=$(sed -n 's/^link //p' "$1" | tail -1)
    [ -n "$new" ] && [ "$new" != "${2:-}" ] && { echo "$new"; return; }
    sleep 0.1
  done
  echo "No link in $1" >&2; exit 1
}
has() { grep -qF -- "$2" "$1" || { echo "MISSING: $2" >&2; cat "$1" >&2; exit 1; }; }
mkfifo "$work/8" "$work/9"
node "$here/desktop-host.js" <"$work/8" >"$work/host" 2>&1 & children=$!
exec 8>"$work/8"
python3 "$here/waker.py" <"$work/9" >"$work/waker" 2>&1 8>&- & children="$children $!"
exec 9>"$work/9"
cd "$here/../macos"
swift build --build-tests >"$work/build" 2>&1 || { tail -20 "$work/build"; exit 1; }
mac() { swift test --skip-build --filter "$1" >"$work/mac" 2>&1 && grep -q "with 1 test in" "$work/mac" || { grep -E "✘|error|Test run" "$work/mac"; exit 1; }; }

echo "== The Mac sees and controls Windows/Linux"
first=$(link "$work/host")
NOVRIN_CROSS_HOST=$first mac seesAndControlsTheDesktop
for one in "paired mac Cross Mac" "did move" "did left down" "did left up" "did scroll 0 -3" "did KeyA down" "did KeyA up" "did text héllo 👋" "clipboard from the Mac" "did ShiftLeft down" "did ShiftLeft up"; do has "$work/host" "$one"; done

echo "== Windows/Linux sees and controls the Mac"
NOVRIN_CROSS_FILE="$work/link" mac isSeenAndControlled & other=$!
for _ in $(seq 200); do [ -s "$work/link" ] && break; sleep 0.1; done
node "$here/desktop-viewer.js" "$(cat "$work/link")"
wait $other

echo "== Windows/Linux sees and controls Windows/Linux"
second=$(link "$work/host" "$first")
node "$here/desktop-viewer.js" "$second"

if [ -d "$here/../relay/node_modules" ]; then
  mkfifo "$work/7"
  node "$here/../relay/local.js" >"$work/relay" 2>&1 8>&- 9>&- & children="$children $!"
  for _ in $(seq 100); do grep -q "^meeting point" "$work/relay" && break; sleep 0.1; done
  relay=$(sed -n 's/^meeting point //p' "$work/relay")
  [ -n "$relay" ] || { cat "$work/relay"; exit 1; }
  NOVRIN_RELAY=$relay node "$here/desktop-host.js" <"$work/7" >"$work/far" 2>&1 8>&- 9>&- & children="$children $!"
  exec 7>"$work/7"
  code() { for _ in $(seq 150); do new=$(sed -n 's/^code //p' "$work/far" | tail -1); [ -n "$new" ] && [ "$new" != "${1:-}" ] && { echo "$new"; return; }; sleep 0.1; done; echo "No code" >&2; exit 1; }
  echo "== Through the meeting point: the Mac sees and controls Windows/Linux"
  one=$(code)
  env NOVRIN_RELAY="$relay" NOVRIN_CROSS_HOST="$one" sh -c 'swift test --skip-build --filter seesAndControlsTheDesktop' >"$work/mac" 2>&1 && grep -q "with 1 test in" "$work/mac" || { grep -E "✘|error|Test run" "$work/mac"; exit 1; }
  for each in "did move" "did text héllo 👋" "clipboard from the Mac" "did ShiftLeft up"; do has "$work/far" "$each"; done
  echo "== Through the meeting point: Windows/Linux sees and controls Windows/Linux"
  NOVRIN_RELAY=$relay node "$here/desktop-viewer.js" "$(code "$one")"
  echo "== Through the meeting point: Windows/Linux sees and controls the Mac"
  rm -f "$work/link"
  env NOVRIN_RELAY="$relay" NOVRIN_CROSS_FILE="$work/link" swift test --skip-build --filter isSeenAndControlled >"$work/mac" 2>&1 & other=$!
  for _ in $(seq 200); do [ -s "$work/link" ] && break; sleep 0.1; done
  NOVRIN_RELAY=$relay node "$here/desktop-viewer.js" "$(cat "$work/link")"
  wait $other || { grep -E "✘|error|Test run" "$work/mac"; exit 1; }
  exec 7>&-
else echo "== The meeting point was left out: run npm install in relay/ first"; fi

echo "== The Mac teaches the waker"
NOVRIN_CROSS_WAKER=$(link "$work/waker") mac pairsWithTheWakerAndTeachesIt

if [ -n "${ANDROID_HOME:-}" ]; then
  phone() { # sees host $1; pairs with waker $2, if given
    (unset NOVRIN_CROSS_HOST NOVRIN_CROSS_WAKER NOVRIN_CROSS_FILE # sh keeps what stood before a function
      cd "$here/../android" && NOVRIN_CROSS_HOST=$1 ${2:+env NOVRIN_CROSS_WAKER="$2"} ./gradlew --no-daemon --console=plain testDebugUnitTest --tests '*CrossTest' --rerun >"$work/phone" 2>&1) || { tail -40 "$work/phone"; exit 1; }
    grep -h "tests=" "$here"/../android/app/build/test-results/testDebugUnitTest/*CrossTest.xml | sed 's/.*tests="\([0-9]*\)" skipped="\([0-9]*\)".*/tests \1, skipped \2/'
    grep -h "^picture\|CDATA\[picture" "$here"/../android/app/build/test-results/testDebugUnitTest/*CrossTest.xml | sed 's/.*CDATA\[//'
  }
  echo "== Android sees and controls Windows/Linux, and pairs with the waker"
  phone "$(link "$work/host" "$second")" "$(link "$work/waker")"
  for one in "paired android Phone" "clipboard from the phone"; do has "$work/host" "$one"; done
  echo "== Android sees and controls the Mac"
  rm "$work/link"
  NOVRIN_CROSS_FILE="$work/link" mac isSeenAndControlled & other=$!
  for _ in $(seq 200); do [ -s "$work/link" ] && break; sleep 0.1; done
  phone "$(cat "$work/link")"
  wait $other
else
  echo "== Android left out: ANDROID_HOME is not set"
fi
exec 9>&-
for _ in $(seq 50); do grep -q "^knows" "$work/waker" && break; sleep 0.1; done
has "$work/waker" "aa:bb:cc:dd:ee:07"
echo "ALL WELL"
