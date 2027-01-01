#!/usr/bin/env bash
# Experiment only (branch exp/ios-nav-stall): the setup of ios-simulator-e2e.sh, extra logs, then the diagnostic spec.
set -euo pipefail
RUNTIME=$(xcrun simctl list runtimes --json | jq -r '[.runtimes[] | select(.platform == "iOS" and .isAvailable)] | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')
IOS_PLATFORM_VERSION=$(xcrun simctl list runtimes --json | jq -r --arg id "$RUNTIME" '.runtimes[] | select(.identifier == $id) | .version')
IOS_DEVICE_NAME="CI ${SIMULATOR_DEVICE_TYPE}"
UDID=$(xcrun simctl create "$IOS_DEVICE_NAME" "$SIMULATOR_DEVICE_TYPE" "$RUNTIME")
export IOS_DEVICE_NAME IOS_PLATFORM_VERSION
echo "Simulator: $IOS_DEVICE_NAME, iOS $IOS_PLATFORM_VERSION ($UDID)"
sysctl -n machdep.cpu.brand_string hw.ncpu hw.memsize || true
xcrun simctl bootstatus "$UDID" -b > /dev/null
mkdir -p logs
touch logs/.start-marker
appium driver run xcuitest build-wda --name "$IOS_DEVICE_NAME" --sdk "$IOS_PLATFORM_VERSION" > logs/build-wda.log 2>&1 \
    || { tail -50 logs/build-wda.log; exit 1; }
# CPU, memory and load of the runner every 2 s (top prints the time in each sample)
top -l 0 -s 2 -n 15 -o cpu -stats pid,command,cpu,mem,state > logs/top.log 2>&1 &
TOP_PID=$!
# Safari, WebKit and WebDriverAgent logs of the simulator
xcrun simctl spawn "$UDID" log stream --style compact --level info \
    --predicate 'process == "MobileSafari" OR process CONTAINS "WebContent" OR process CONTAINS "com.apple.WebKit" OR process CONTAINS "WebDriverAgent" OR process == "runningboardd" OR subsystem == "com.apple.WebKit"' \
    > logs/sim-webkit.log 2>&1 &
SIMLOG_PID=$!
appium --port 4723 --log-timestamp > logs/appium.log 2>&1 &
APPIUM_PID=$!
cleanup() {
    kill "$APPIUM_PID" "$TOP_PID" "$SIMLOG_PID" 2> /dev/null || true
    mkdir -p logs/crash
    find "$HOME/Library/Logs/DiagnosticReports" -newer logs/.start-marker -type f -exec cp {} logs/crash/ \; 2> /dev/null || true
    find "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/Logs" -newer logs/.start-marker -type f -exec cp {} logs/crash/ \; 2> /dev/null || true
    gzip -f logs/sim-webkit.log logs/top.log 2> /dev/null || true
    xcrun simctl shutdown "$UDID" 2> /dev/null || true
}
trap cleanup EXIT
for _ in $(seq 1 60); do
    curl -sf http://127.0.0.1:4723/status > /dev/null && break
    sleep 1
done
curl -s -o /dev/null -L -w 'curl http->https: code=%{http_code} dns=%{time_namelookup} connect=%{time_connect} tls=%{time_appconnect} total=%{time_total}\n' http://guinea-pig.webdriver.io/image-compare.html || true
pnpm exec wdio tests/configs/wdio.local.ios.sims.web.conf.ts --spec tests/specs/diag.ios-nav.spec.ts
