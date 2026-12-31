#!/bin/bash
# StreamFinder gate — Maestro flows + Monkey, run inside the emulator step
# as ONE shell script. Adapted from maestro/run-gate.sh (Disel): ALL IPTV
# is dropped — StreamFinder has no IPTV (no iptv flows, no IPTV publish
# poll, no IPTV secrets, no grid checks). Kept: the ANR-dialog dismissal
# helper, the per-flow run_flow pattern with JUnit outputs, the verdict
# summary line (keys adapted for SF), and Monkey layer 3.
#
# WHY A FILE, not an inline `script:` block: the android-emulator-runner
# executes each line of an inline script as a separate `/usr/bin/sh -c`,
# so `set +e` and `$?` capture do not survive across lines — the first
# failing batch aborts the whole step and the later batches and Monkey
# never run (that is what happened in Disel gate run 48065618578).
# As one script, `set +e` holds, every flow runs, and the verdict is a
# single check at the end.
#
# Env: APK_FILE, SF_SHARD (guide|ui|monkey; empty=all). No secrets.
set +e
export PATH="$HOME/.maestro/bin:$PATH"

# System ANR dialogs ("Pixel Launcher isn't responding") sit on top of the
# app and hide its views from Maestro's hierarchy: the app is visible to
# the eye behind the dialog, but Maestro cannot see it (Disel gate run
# 48069806540: all 9 flows failed against the same stuck dialog).
# Force-stop the launcher the moment the dialog is seen at all, then
# verify it is gone. (Force-stopping com.google.android.apps.nexuslauncher
# kills only the home-screen process, never the app under test.)
dismiss_anr_dialogs() {
  adb shell uiautomator dump /sdcard/anr_check.xml >/dev/null 2>&1
  adb pull /sdcard/anr_check.xml anr_check.xml >/dev/null 2>&1
  if ! grep -q "isn't responding" anr_check.xml 2>/dev/null; then
    return 0
  fi
  echo "ANR dialog present — restarting the Pixel Launcher"
  adb shell am force-stop com.google.android.apps.nexuslauncher >/dev/null 2>&1
  sleep 3
  adb shell uiautomator dump /sdcard/anr_check.xml >/dev/null 2>&1
  adb pull /sdcard/anr_check.xml anr_check.xml >/dev/null 2>&1
  if grep -q "isn't responding" anr_check.xml 2>/dev/null; then
    echo "ANR dialog still present after launcher restart"
  fi
}

# One Maestro invocation per flow, so a stuck dialog (or any failure) in
# one flow cannot take down the rest of the batch: each flow gets a fresh
# dismiss + its own JUnit file. $1 = junit output, rest = maestro args.
run_flow() {
  local out="$1"; shift
  dismiss_anr_dialogs
  maestro test --format junit --output "$out" "$@"
}

if ! adb install -r -g "$APK_FILE"; then
  echo "::error::adb install failed for $APK_FILE — no flow result below means anything"
  exit 1
fi

SF_COLD=0; SF_SEARCH=0; SF_EP=0; SF_FILTER=0; SF_THEME=0; SF_NAV=0; SF_MYLIST=0; SF_PLATFORM=0; SF_DETAILS=0; SF_MATCHES=0; MONKEY_RC=0
if [ "${SF_SHARD:-all}" = guide ] || [ "${SF_SHARD:-all}" = all ]; then
  run_flow maestro-sf-coldstart-junit.xml maestro/sf-cold-start.yaml; SF_COLD=$?
  run_flow maestro-sf-search-junit.xml maestro/sf-search-lupin.yaml; SF_SEARCH=$?
  run_flow maestro-sf-episodes-junit.xml maestro/sf-episodes.yaml; SF_EP=$?
  # Filter sheet (items 12-14): icon-only entry, sort first, studios.
  run_flow maestro-sf-filter-junit.xml maestro/sf-filter-sheet.yaml; SF_FILTER=$?
fi
if [ "${SF_SHARD:-all}" = ui ] || [ "${SF_SHARD:-all}" = all ]; then
  run_flow maestro-sf-theme-junit.xml maestro/sf-theme.yaml; SF_THEME=$?
  run_flow maestro-sf-nav-junit.xml maestro/sf-nav.yaml; SF_NAV=$?
  run_flow maestro-sf-mylist-junit.xml maestro/sf-mylist.yaml; SF_MYLIST=$?
fi
if [ "${SF_SHARD:-all}" = monkey ] || [ "${SF_SHARD:-all}" = all ]; then
  run_flow maestro-sf-platform-junit.xml maestro/sf-platform-world.yaml; SF_PLATFORM=$?
  run_flow maestro-sf-details-junit.xml maestro/sf-details.yaml; SF_DETAILS=$?
  run_flow maestro-sf-matches-junit.xml maestro/sf-matches.yaml; SF_MATCHES=$?
fi
case "${SF_SHARD:-all}" in guide|ui|monkey|all) ;; *) echo "::error::unknown SF_SHARD ${SF_SHARD}"; exit 2;; esac

# Layer 3 — Monkey stress on the same emulator (2000 events, seeded).
# 2026-12-30 parity with the Disel gate: the old 4000 @ 200 ms had no
# timeout, no seed and a grep-only verdict (a killed/partial run
# passed), and 200 ms throttle is ANR-prone on a loaded emulator.
# 2000 @ 500 ms (~17 min nominal) inside a 1500 s bound, completion
# required, event mix pinned in-app (percentages sum to 100).
if [ "${SF_SHARD:-all}" = monkey ] || [ "${SF_SHARD:-all}" = all ]; then
dismiss_anr_dialogs
# Seed varies per run day (was fixed 20261230 forever = same event stream
# every gate, hunt 2026-12-31): date-derived so a red run is reproducible
# same-day, MONKEY_SEED env overrides for an exact replay. Printed below
# and in monkey.log's own header.
MONKEY_SEED="${MONKEY_SEED:-$(date +%Y%m%d)}"
echo "Monkey seed: $MONKEY_SEED"
# Clear logcat so the post-Monkey FATAL check sees only the Monkey window
# (Maestro already captured per-flow device-logcat.txt for the flows).
# Snapshot flow-window fatals first so clearing loses no evidence.
timeout 60 adb logcat -d 2>/dev/null | grep -A 30 "FATAL EXCEPTION" > flow-failure-logcat.txt || true
timeout 60 adb logcat -c >/dev/null 2>&1 || true
timeout 1500 adb shell monkey -p com.disel.streamfinder -s "$MONKEY_SEED" --throttle 500 \
  --pct-touch 55 --pct-motion 20 --pct-nav 10 --pct-majornav 5 --pct-anyevent 10 \
  --pct-syskeys 0 --pct-appswitch 0 --pct-trackball 0 --pct-pinchzoom 0 \
  --pct-rotation 0 --pct-flip 0 -v 2000 > monkey.log 2>&1
MONKEY_CMD_RC=$?
MONKEY_RC=0
if [ "$MONKEY_CMD_RC" -ne 0 ]; then echo "::error::Monkey did not complete (exit $MONKEY_CMD_RC; 124 = timeout kill) — partial stress is not a pass (see monkey.log)"; MONKEY_RC=1; fi
if ! grep -q "Events injected: 2000" monkey.log; then echo "::error::Monkey injected fewer than 2000 events — coverage incomplete (see monkey.log)"; MONKEY_RC=1; fi
# logcat FATAL check (hunt 2026-12-31): Monkey's own // CRASH line misses
# crashes in a process Monkey does not watch / after its last event. Any
# FATAL EXCEPTION for OUR package in the Monkey window fails the gate;
# other processes' fatals are recorded but do not fail it.
timeout 60 adb logcat -d -b crash > logcat-crash.txt 2>/dev/null || true
timeout 60 adb logcat -d 2>/dev/null | grep -A 30 "FATAL EXCEPTION" > logcat-fatal.txt || true
if grep -q "Process: com.disel.streamfinder" logcat-fatal.txt logcat-crash.txt 2>/dev/null; then echo "::error::logcat FATAL EXCEPTION for com.disel.streamfinder during Monkey (see logcat-fatal.txt / logcat-crash.txt)"; MONKEY_RC=1; fi
if grep -qE "// CRASH|// NOT RESPONDING" monkey.log; then echo "::error::Monkey found a crash/ANR (see monkey.log)"; MONKEY_RC=1; fi
fi

echo "sf cold=$SF_COLD search=$SF_SEARCH episodes=$SF_EP filter=$SF_FILTER theme=$SF_THEME nav=$SF_NAV mylist=$SF_MYLIST platform=$SF_PLATFORM details=$SF_DETAILS matches=$SF_MATCHES monkey=$MONKEY_RC" | tee -a "$GITHUB_STEP_SUMMARY"

# Maestro writes its per-step screenshots under ~/.maestro/tests/; copy
# them into the workspace so upload-artifact can pick them up (it does
# not expand ~ or $HOME in paths). BEFORE the verdict, so screenshots
# are uploaded even when the gate is RED.
cp -r ~/.maestro/tests ./maestro-tests 2>/dev/null || true

[ "$SF_COLD" -eq 0 ] && [ "$SF_SEARCH" -eq 0 ] && [ "$SF_EP" -eq 0 ] && [ "$SF_FILTER" -eq 0 ] && [ "$SF_THEME" -eq 0 ] && [ "$SF_NAV" -eq 0 ] && [ "$SF_MYLIST" -eq 0 ] && [ "$SF_PLATFORM" -eq 0 ] && [ "$SF_DETAILS" -eq 0 ] && [ "$SF_MATCHES" -eq 0 ] && [ "$MONKEY_RC" -eq 0 ]
