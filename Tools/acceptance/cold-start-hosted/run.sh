#!/bin/bash
set -euo pipefail
test "${RUNNER_ENVIRONMENT:-}" = github-hosted
test "${GITHUB_ACTIONS:-}" = true
test "$(id -un)" = "$(stat -f '%Su' /dev/console)"
w="$RUNNER_TEMP/cold"
out="$w/evidence"
cd "$w/ui"
swap="com.apple/boaz-ci-cold"
token=
watch=
server=
net_cleanup() {
  if [ -n "$token" ]; then
    sudo -n pfctl -a "$swap" -F all >/dev/null 2>&1 || true
    if [ "$MODE" = slow ]; then
      sudo -n dnctl pipe delete 28401 28402 >/dev/null 2>&1 || true
    fi
    sudo -n pfctl -X "$token" >/dev/null 2>&1 || true
  fi
}
cleanup() {
  if [ -n "$watch" ]; then kill "$watch" 2>/dev/null || true; fi
  net_cleanup
  if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 125' INT TERM
exec > >(tee "$out/network.txt") 2>&1
python3 probe.py "$w/served" > "$out/loopback.txt" 2>&1 &
server=$!
for i in {1..30}; do
  if curl --noproxy '*' -fsS http://127.0.0.1:18762/health >/dev/null; then break; fi
  sleep .2
done
curl --noproxy '*' -fsS http://127.0.0.1:18762/health >/dev/null
# Control uses a fresh TCP connection, with DNS pinned before conditioning.
addr=$(dig +short example.com A | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1)
test -n "$addr"
probe() {
  curl -4 --noproxy '*' --resolve "example.com:443:$addr" --connect-timeout 4 --max-time 9 -fsS -o /dev/null -w '%{time_connect} %{time_total}\n' https://example.com/
}
base=$(probe)
echo "mode=$MODE baseline_connect_and_total_seconds=$base"
case "$MODE" in
  normal) ;;
  slow|offline)
    # Only touch a throwaway runner's own child rules, never load a replacement root ruleset.
    sudo -n pfctl -sr | grep -F 'anchor "com.apple/*"'
    if [ "$MODE" = slow ]; then
      sudo -n pfctl -sn | grep -F 'dummynet-anchor "com.apple/*"' ||
        sudo -n pfctl -sa 2>/dev/null | grep -F 'dummynet-anchor "com.apple/*"'
      printf '%s\n' 'dummynet out quick on ! lo0 all pipe 28401' 'dummynet in quick on ! lo0 all pipe 28402' > "$w/pf.rules"
    else
      printf '%s\n' 'block drop quick on ! lo0 all' > "$w/pf.rules"
    fi
    sudo -n pfctl -a "$swap" -nf "$w/pf.rules"
    pf_enable=$(sudo -n pfctl -E 2>&1)
    token=$(printf '%s\n' "$pf_enable" | awk '/Token[[:space:]]*:/ {print $NF}')
    test -n "$token"
    if [ "$MODE" = slow ]; then
      sudo -n dnctl pipe 28401 config bw 256Kbit/s delay 400
      sudo -n dnctl pipe 28402 config bw 512Kbit/s delay 400
    fi
    # Independent time limit if testmanager wedges or the primary shell stops.
    (sleep 130; net_cleanup) >/dev/null 2>&1 &
    watch=$!
    sudo -n pfctl -a "$swap" -f "$w/pf.rules"
    if [ "$MODE" = slow ]; then
      shaped=$(probe)
      echo "slow_connect_and_total_seconds=$shaped cap_up=256Kbit/s cap_down=512Kbit/s delay_one_way_ms=400"
      awk -v before="${base%% *}" -v after="${shaped%% *}" 'BEGIN { exit !(after >= 0.35 && after >= before + 0.25) }'
      sudo -n dnctl pipe show
    else
      rc=0
      blocked=$(probe) || rc=$?
      echo "offline_external_probe_rc=$rc connect_and_total_seconds=$blocked"
      test "$rc" -eq 28
      test "${blocked%% *}" = 0.000000
      sudo -n pfctl -a "$swap" -vvs rules
    fi
    # Re-check that the local test page remains accessible despite external shaping/blocking.
    curl --noproxy '*' -fsS http://127.0.0.1:18762/health >/dev/null
    ;;
  *) exit 5 ;;
esac
rc=0
TEST_RUNNER_BOAZ_COLD_APP="$w/Boaz.app" TEST_RUNNER_BOAZ_COLD_MODE="$MODE" TEST_RUNNER_BOAZ_COLD_MARK="$w/served"   xcodebuild -scheme ColdStartQA -destination 'platform=macOS' -derivedDataPath "$w/derived"   -resultBundlePath "$w/Test.xcresult" -test-timeouts-enabled YES -maximum-test-execution-time-allowance 75   -only-testing:ColdStartQATests/ColdStart/testColdLaunch test-without-building > "$out/xctest.log" 2>&1 || rc=$?
if [ -n "$watch" ]; then kill "$watch" 2>/dev/null || true; watch=; fi
net_cleanup
token=
if [ -d "$w/Test.xcresult" ]; then
  xcrun xcresulttool export attachments --path "$w/Test.xcresult" --output-path "$out/attachments" || true
fi
grep -F 'BOAZ_COLD_START' "$out/xctest.log" || true
exit "$rc"
