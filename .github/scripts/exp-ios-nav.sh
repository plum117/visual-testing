#!/usr/bin/env bash
# Experiment only (branch exp/ios-nav-stall): the setup of ios-simulator-e2e.sh, load logs from the boot of the
# simulator, an optional wait until the runner settles (SETTLE=load), then the diagnostic spec.
set -euo pipefail
mkdir -p logs
touch logs/.start-marker
sysctl -n machdep.cpu.brand_string hw.ncpu hw.memsize || true
# CPU every 2 s, memory users and paging every 10 s, from before the boot of the simulator
top -l 0 -s 2 -n 15 -o cpu -stats pid,command,cpu,mem,state > logs/top-cpu.log 2>&1 &
TOP_CPU_PID=$!
top -l 0 -s 10 -n 15 -o mem -stats pid,command,cpu,mem,state > logs/top-mem.log 2>&1 &
TOP_MEM_PID=$!
( while true; do date -u +%FT%TZ; vm_stat; sleep 10; done ) > logs/vm_stat.log 2>&1 &
VMSTAT_PID=$!
# Who uses and who reads the logs: every diagnosticd, log, xcodebuild and WebDriverAgent process
# ps, not pgrep: pgrep cannot print the parent PID, the CPU and the memory
# shellcheck disable=SC2009
( while true; do date -u +%FT%TZ; ps -axo pid,ppid,%cpu,rss,command | grep -E 'diagnosticd|[ /]log( |$)|xcodebuild|WebDriverAgent' | grep -v grep; sleep 10; done ) > logs/ps.log 2>&1 &
PS_PID=$!
RUNTIME=$(xcrun simctl list runtimes --json | jq -r '[.runtimes[] | select(.platform == "iOS" and .isAvailable)] | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')
IOS_PLATFORM_VERSION=$(xcrun simctl list runtimes --json | jq -r --arg id "$RUNTIME" '.runtimes[] | select(.identifier == $id) | .version')
IOS_DEVICE_NAME="CI ${SIMULATOR_DEVICE_TYPE}"
UDID=$(xcrun simctl create "$IOS_DEVICE_NAME" "$SIMULATOR_DEVICE_TYPE" "$RUNTIME")
export IOS_DEVICE_NAME IOS_PLATFORM_VERSION
echo "$(date -u +%FT%TZ) simulator created: $IOS_DEVICE_NAME, iOS $IOS_PLATFORM_VERSION ($UDID)" | tee -a logs/phases.log
xcrun simctl bootstatus "$UDID" -b > /dev/null
echo "$(date -u +%FT%TZ) simulator booted" | tee -a logs/phases.log
appium driver run xcuitest build-wda --name "$IOS_DEVICE_NAME" --sdk "$IOS_PLATFORM_VERSION" > logs/build-wda.log 2>&1 \
    || { tail -50 logs/build-wda.log; exit 1; }
echo "$(date -u +%FT%TZ) WebDriverAgent built" | tee -a logs/phases.log
appium --port 4723 --log-timestamp > logs/appium.log 2>&1 &
APPIUM_PID=$!
cleanup() {
    kill "$APPIUM_PID" "$TOP_CPU_PID" "$TOP_MEM_PID" "$VMSTAT_PID" "$PS_PID" "${SAFARI_LOG_PID:-}" 2> /dev/null || true
    mkdir -p logs/crash
    find "$HOME/Library/Logs/DiagnosticReports" -newer logs/.start-marker -type f -exec cp {} logs/crash/ \; 2> /dev/null || true
    find "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/Logs" -newer logs/.start-marker -type f -exec cp {} logs/crash/ \; 2> /dev/null || true
    gzip -f logs/top-cpu.log logs/top-mem.log logs/vm_stat.log logs/ps.log logs/safari.log 2> /dev/null || true
    xcrun simctl shutdown "$UDID" 2> /dev/null || true
}
trap cleanup EXIT
for _ in $(seq 1 60); do
    curl -sf http://127.0.0.1:4723/status > /dev/null && break
    sleep 1
done
# A small filtered log: only Safari and WebKit, at the default level (no info messages). At each session start the
# syslog capture of the XCUITest driver stops every `log stream` in the simulator, so start it again when it ends.
( while true; do
    echo "$(date -u +%FT%TZ) safari log stream (re)started"
    xcrun simctl spawn "$UDID" log stream --style compact --level default \
        --predicate 'process == "MobileSafari" OR process BEGINSWITH "com.apple.WebKit"' 2>&1 || true
    sleep 1
done ) > logs/safari.log 2>&1 &
SAFARI_LOG_PID=$!
# Short sessions: each wdio run is a new Appium session, so Safari starts again
for session in $(seq 1 "${SESSIONS:-6}"); do
    echo "$(date -u +%FT%TZ) session $session start (WARMUP_MS=${WARMUP_MS:-0})" | tee -a logs/phases.log
    ps -axo pid,ppid,%cpu,rss,command > "logs/ps-full-session-$session.txt"
    DIAG_SESSION=$session pnpm exec wdio tests/configs/wdio.local.ios.sims.web.conf.ts --spec tests/specs/diag.ios-nav.spec.ts \
        || echo "session $session: wdio failed"
    echo "$(date -u +%FT%TZ) session $session end" | tee -a logs/phases.log
done
