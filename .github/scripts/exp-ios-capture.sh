#!/usr/bin/env bash
# Experiment only (branch exp/ios-nav-stall): started by diag.ios-nav.spec.ts when a navigation did not commit
# after 5 s. Records the WebKit and system processes with their start times, then a 3 s sample of each, then the
# processes again. The stored simulator log of this time is read at the end of the job (exp-ios-nav.sh).
set -uo pipefail
name=${1:?probe name}
dir=logs/probes/$name
mkdir -p "$dir"
# Local time: the format of `log show --start`
date '+%Y-%m-%d %H:%M:%S' > "$dir/time.txt"
echo "$name $(cat "$dir/time.txt")" >> logs/probes.txt
pattern='WebContentExtension|NetworkingExtension|GPUExtension|MobileSafari|webinspectord|runningboardd|launchd_sim|extensionkit|ExtensionFoundation|WebDriverAgent'
snapshot() {
    date -u +%FT%T.000Z
    # shellcheck disable=SC2009
    ps -axo pid,ppid,lstart,etime,stat,%cpu,rss,command | grep -E "$pattern" | grep -v grep || true
}
snapshot > "$dir/ps-before.txt"
# The simulator processes only (their path has RuntimeRoot), and every page process
pids=$(pgrep -f 'RuntimeRoot.*(WebContentExtension|NetworkingExtension|MobileSafari|webinspectord|runningboardd)' || true)
for pid in $pids; do
    sample "$pid" 3 -file "$dir/sample-$pid.txt" > /dev/null 2>&1 &
done
wait
snapshot > "$dir/ps-after.txt"
echo "done $(date -u +%FT%T)" >> "$dir/time.txt"
