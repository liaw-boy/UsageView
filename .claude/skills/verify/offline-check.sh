#!/bin/bash
# Runs the built app on made-up data only. The sandbox blocks the network, the keychain, UserDefaults and every write
# to the home folder. Changing HOME alone is not enough: cfprefsd still reads and writes the real preferences.
set -u
cd "$(dirname "$0")/../../.." || exit 1
BIN=.build/debug/QuotaBar
# Always build, so an old binary can never pass for the current code.
/usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift build || { echo "FAIL: build"; exit 1; }
# Ask the account database: a caller may have pointed HOME somewhere else.
REAL=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory | sed 's/^NFSHomeDirectory: //')
[ -n "$REAL" ] || { echo "FAIL: no home folder"; exit 1; }
T=$(mktemp -d) || exit 1
CACHE="$T/home/Library/Caches/QuotaBar/snapshots.json"
mkdir -p "$(dirname "$CACHE")"
FAILED=0

PROFILE='(version 1) (allow default)
(deny network-outbound (remote ip))
(deny mach-lookup (global-name "com.apple.cfprefsd.agent") (global-name "com.apple.cfprefsd.daemon")
  (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc"))
(deny file-write* (subpath (param "REAL")))
(deny file-read* (subpath (string-append (param "REAL") "/.claude")) (subpath (string-append (param "REAL") "/.codex"))
  (subpath (string-append (param "REAL") "/.gemini")) (subpath (string-append (param "REAL") "/.config"))
  (subpath (string-append (param "REAL") "/.local/share")) (subpath (string-append (param "REAL") "/Library/Keychains"))
  (subpath (string-append (param "REAL") "/Library/Preferences")) (subpath (string-append (param "REAL") "/Library/Caches"))
  (subpath (string-append (param "REAL") "/Library/Application Support")))'

app() {
  CFFIXED_USER_HOME="$T/home" timeout 120 sandbox-exec -D REAL="$REAL" -p "$PROFILE" "$BIN" "$@"
}
# expect <exit code> <text that must appear, the same in every language> <arguments...>
expect() {
  local want=$1 text=$2 out rc; shift 2
  out=$(app "$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ] && [[ "$out" == *"$text"* ]]; then echo "ok   rc=$rc  $*"
  else echo "FAIL rc=$rc (want $want, \"$text\")  $*"; echo "$out"; FAILED=1; fi
}

# The real settings folders must be readable here and blocked in the sandbox, or nothing below may run.
/bin/ls "$REAL/Library/Preferences" >/dev/null 2>&1 || { echo "FAIL: cannot test the isolation, stopping"; exit 1; }
if sandbox-exec -D REAL="$REAL" -p "$PROFILE" /bin/ls "$REAL/Library/Preferences" >/dev/null 2>&1 ||
   sandbox-exec -D REAL="$REAL" -p "$PROFILE" /bin/test -w "$REAL"; then
  echo "FAIL: the sandbox does not isolate, stopping"; exit 1
fi

expect 1 '"providers"' status --json
NOW=$(( $(date +%s) - 978307200 ))  # Swift dates count from 2001
printf '[{"provider":"claude","planName":"Demo","fetchedAt":%s,"lines":[{"id":"5h","label":"5H","kind":"session","usedPercent":28,"resetsAt":%s,"periodSeconds":18000}]}]' \
  "$NOW" "$((NOW + 7200))" > "$CACHE"
app status
expect 0 "28%" status
expect 0 '"usedPercent" : 28' status --json
expect 0 '"usedPercent" : 28' status --json
printf '[{"provider":"claude",' > "$CACHE"
expect 1 '"providers"' status --json
expect 64 "UsageView status --json" stauts
expect 64 "UsageView status --json" --export-docs-images

# The exporter exits 0 even when it writes nothing, so check the files of each round.
for round in 1 2; do
  app --export-docs-images "$T/images$round" || { echo "FAIL rc=$? export round $round"; FAILED=1; }
  for name in dashboard-preview settings-preview menubar-modes; do
    if [ -s "$T/images$round/$name.png" ]; then echo "ok   image $T/images$round/$name.png"
    else echo "FAIL image $name.png is missing in round $round"; FAILED=1; fi
  done
done
[ "$FAILED" = 0 ] && echo "PASS: now open the images and look at them" || echo "FAILED"
exit "$FAILED"
