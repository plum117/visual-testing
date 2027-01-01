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
    kill "$APPIUM_PID" "$TOP_CPU_PID" "$TOP_MEM_PID" "$VMSTAT_PID" 2> /dev/null || true
    mkdir -p logs/crash
    find "$HOME/Library/Logs/DiagnosticReports" -newer logs/.start-marker -type f -exec cp {} logs/crash/ \; 2> /dev/null || true
    find "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/Logs" -newer logs/.start-marker -type f -exec cp {} logs/crash/ \; 2> /dev/null || true
    gzip -f logs/top-cpu.log logs/top-mem.log logs/vm_stat.log 2> /dev/null || true
    xcrun simctl shutdown "$UDID" 2> /dev/null || true
}
trap cleanup EXIT
for _ in $(seq 1 60); do
    curl -sf http://127.0.0.1:4723/status > /dev/null && break
    sleep 1
done
if [ "${SETTLE:-none}" = "load" ]; then
    # Wait until the CPU is idle more than 40 % in 15 samples of 2 s in a row (30 s), at most 10 minutes
    settle_start=$(date +%s)
    calm=0
    while [ $(( $(date +%s) - settle_start )) -lt 600 ]; do
        idle=$(top -l 2 -s 2 -n 0 | grep 'CPU usage' | tail -1 | sed -E 's/.* ([0-9.]+)% idle.*/\1/')
        if awk -v i="$idle" 'BEGIN { exit !(i > 40) }'; then calm=$((calm + 1)); else calm=0; fi
        [ "$calm" -ge 15 ] && break
    done
    echo "$(date -u +%FT%TZ) settle done after $(( $(date +%s) - settle_start )) s (calm samples: $calm)" | tee -a logs/phases.log
fi
echo "$(date -u +%FT%TZ) tests start (SKIP_LOG_CAPTURE=${SKIP_LOG_CAPTURE:-false})" | tee -a logs/phases.log
pnpm exec wdio tests/configs/wdio.local.ios.sims.web.conf.ts --spec tests/specs/diag.ios-nav.spec.ts
echo "$(date -u +%FT%TZ) tests end" | tee -a logs/phases.log
