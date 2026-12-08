#!/bin/bash
# Disel gate — Maestro flows + poster-count checks + Monkey, run inside the
# emulator step as ONE shell script.
#
# WHY A FILE, not an inline `script:` block: the android-emulator-runner
# executes each line of an inline script as a separate `/usr/bin/sh -c`,
# so `set +e` and `$?` capture do not survive across lines — the first
# failing batch aborts the whole step and the later batches, the grid
# counts and Monkey never run (that is what happened in gate run
# 48065618578: batch 1 failed and everything after it was skipped).
# As one script, `set +e` holds, every flow runs, and the verdict is a
# single check at the end.
#
# Env: APK_FILE (from the workflow), IPTV_SERVER/IPTV_USER/IPTV_PASS
# (from the step env, sourced from GitHub secrets — never in this file).
set +e
export PATH="$HOME/.maestro/bin:$PATH"

# System ANR dialogs ("Pixel Launcher isn't responding") sit on top of the
# app and hide its views from Maestro's hierarchy: the app is visible to
# the eye behind the dialog, but Maestro cannot see it (gate run
# 48069806540: all 9 flows failed against the same stuck dialog, and both
# grid dumps contained only the dialog — 0 posters, a false positive).
# The launcher ANRs under emulator load; the app itself is fine (catalog
# loads in ~2s, no app crash in logcat, Monkey clean). Dismiss with "Wait"
# (keeps the process alive) before every Maestro invocation and every dump.
dismiss_anr_dialogs() {
  local i xy
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/anr_check.xml >/dev/null 2>&1
    adb pull /sdcard/anr_check.xml anr_check.xml >/dev/null 2>&1
    if ! grep -q "isn't responding" anr_check.xml 2>/dev/null; then
      return 0
    fi
    echo "ANR dialog present — tapping Wait"
    xy=$(sed -n 's/.*text="Wait"[^>]*bounds="\[\([0-9]*\),\([0-9]*\)\]\[\([0-9]*\),\([0-9]*\)\]".*/\1 \2 \3 \4/p' anr_check.xml | head -1)
    if [ -n "$xy" ]; then
      set -- $xy
      adb shell input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
    else
      adb shell input tap 540 1350
    fi
    sleep 2
  done
}

# The pre-flow dismiss runs BETWEEN Maestro invocations, when Maestro's
# driver is disconnected — so its uiautomator dumps are safe. (A background
# watchdog that dumped CONCURRENTLY with a flow was tried in runs 9–10 and
# REMOVED: Android allows only ONE UiAutomation connection, so the
# watchdog's dumps died with "UiAutomationService already registered" and
# in run 9 the collision killed Maestro's driver itself. Never dump while
# a Maestro invocation is running.)
# If the dialog survives 3 Wait taps it is a wedged launcher, not a
# transient stall — tapping Wait again will not help (run 48113180851:
# the dialog reappeared within seconds for 7+ minutes). Escalate to
# restarting the launcher process itself, then verify it is gone.
dismiss_anr_dialogs() {
  local i xy
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/anr_check.xml >/dev/null 2>&1
    adb pull /sdcard/anr_check.xml anr_check.xml >/dev/null 2>&1
    if ! grep -q "isn't responding" anr_check.xml 2>/dev/null; then
      return 0
    fi
    echo "ANR dialog present — tapping Wait"
    xy=$(sed -n 's/.*text="Wait"[^>]*bounds="\[\([0-9]*\),\([0-9]*\)\]\[\([0-9]*\),\([0-9]*\)\]".*/\1 \2 \3 \4/p' anr_check.xml | head -1)
    if [ -n "$xy" ]; then
      set -- $xy
      adb shell input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
    else
      adb shell input tap 540 1350
    fi
    sleep 2
  done
  adb shell uiautomator dump /sdcard/anr_check.xml >/dev/null 2>&1
  adb pull /sdcard/anr_check.xml anr_check.xml >/dev/null 2>&1
  if grep -q "isn't responding" anr_check.xml 2>/dev/null; then
    echo "ANR dialog persistent — restarting the Pixel Launcher"
    adb shell am force-stop com.google.android.apps.nexuslauncher >/dev/null 2>&1
    sleep 3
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

adb install -r -g "$APK_FILE"

# Guide flows (each starts from a clean state).
run_flow maestro-coldstart-junit.xml maestro/cold-start.yaml; GUIDE_COLD=$?
run_flow maestro-search-junit.xml maestro/search-lupin.yaml; GUIDE_SEARCH=$?
run_flow maestro-episodes-junit.xml maestro/episode-play-buttons.yaml; GUIDE_EP=$?
run_flow maestro-theme-junit.xml maestro/theme-light.yaml; GUIDE_THEME=$?
run_flow maestro-nav-junit.xml maestro/bottom-nav.yaml; GUIDE_NAV=$?

# IPTV login + films grid. Ends on the films grid.
run_flow maestro-iptv-junit.xml -e IPTV_SERVER="$IPTV_SERVER" -e IPTV_USER="$IPTV_USER" -e IPTV_PASS="$IPTV_PASS" maestro/iptv-grid.yaml; IPTV_RC=$?

# Direct check for the 2-film grid bug: count poster cells in the
# live view hierarchy. A full grid binds many poster cells; the
# bug shows exactly 2. (RecyclerView/grid only binds visible rows,
# so the bar is >2, not the full library size.)
# Poster counting (round 11): the old check grepped the posterImg
# resource-id, but dumped poster ImageViews carry EMPTY resource-ids,
# so it read 0 on a FULL grid (run 13 horror dump: 8 posters visible,
# count 0). Count poster-SIZED ImageViews instead: on the 1080x2400
# emulator the grid is 2 columns and each poster cell is 488px wide
# (partial rows can be as short as ~130px tall, so the height bar is
# low); nav icons are <=84px wide and a wide hero banner is >600px,
# so neither can inflate the count. A bare login-form screen has one
# 394x236 logo image that also counts — it still fails the >2 bar,
# as it should (the grid is not showing there).
count_poster_images() {
  grep -o '<node[^>]*class="android.widget.ImageView"[^>]*>' "$1" \
    | grep -o 'bounds="\[[0-9,]*\]\[[0-9,]*\]"' \
    | awk -F'[^0-9]+' '{w=$4-$2; h=$5-$3; if (w>=300 && w<=600 && h>=100) n++} END {print n+0}'
}
dismiss_anr_dialogs
adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null
adb pull /sdcard/window_dump.xml window_dump_films.xml
FILMS_COUNT=$(count_poster_images window_dump_films.xml)
echo "films-grid poster count: $FILMS_COUNT" | tee -a "$GITHUB_STEP_SUMMARY"
GRID_RC=0
# Guard against a false pass: the count is only meaningful on the films
# grid screen itself (run 48074093878 counted 9 posters of the onboarding
# title picker because the flow never left it). Fail loudly instead.
if grep -q "اختار اللي يعجبك" window_dump_films.xml || ! grep -q "كل الأفلام" window_dump_films.xml; then echo "::error::films dump is not the films grid screen"; GRID_RC=1; fi
if [ "$FILMS_COUNT" -le 2 ]; then echo "::error::films grid shows only $FILMS_COUNT posters (2-film bug)"; GRID_RC=1; fi

# Horror folder grid. Ends on the Horror grid.
run_flow maestro-horror-junit.xml maestro/iptv-grid-horror.yaml; HORROR_RC=$?
dismiss_anr_dialogs
adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null
adb pull /sdcard/window_dump.xml window_dump_horror.xml
HORROR_COUNT=$(count_poster_images window_dump_horror.xml)
echo "horror-grid poster count: $HORROR_COUNT" | tee -a "$GITHUB_STEP_SUMMARY"
# Horror screen guard (round 12): NO text guard here. The folder's display
# name ("VOD | AR - أفلام اجنبي رعب") never appears on the grid screen —
# it shows only film titles (run 14: the old "رعب" grep failed on full
# grids with 6–8 posters). The real validation is the onboarding check
# below + the count>2 check; the films guard ("كل الأفلام" must be
# present) is correct and stays.
if grep -q "اختار اللي يعجبك" window_dump_horror.xml; then echo "::error::horror dump is not the Horror grid screen"; GRID_RC=1; fi
if [ "$HORROR_COUNT" -le 2 ]; then echo "::error::horror grid shows only $HORROR_COUNT posters (2-film bug)"; GRID_RC=1; fi

# Folder names + CW double-tap (same session, no clearState).
run_flow maestro-folder-junit.xml maestro/folder-names.yaml; REST_FOLDER=$?
run_flow maestro-cw-junit.xml maestro/cw-double-tap.yaml; REST_CW=$?

# Layer 3 — Monkey stress on the same emulator (heavy pass: 4000 events).
dismiss_anr_dialogs
adb shell monkey -p com.disel.launcher --throttle 200 -v 4000 > monkey.log 2>&1
MONKEY_RC=0
if grep -qE "// CRASH|// NOT RESPONDING" monkey.log; then echo "::error::Monkey found a crash/ANR (see monkey.log)"; MONKEY_RC=1; fi

echo "guide cold=$GUIDE_COLD search=$GUIDE_SEARCH episodes=$GUIDE_EP theme=$GUIDE_THEME nav=$GUIDE_NAV iptv=$IPTV_RC horror=$HORROR_RC folder=$REST_FOLDER cw=$REST_CW grid=$GRID_RC monkey=$MONKEY_RC" | tee -a "$GITHUB_STEP_SUMMARY"

# Maestro writes its per-step screenshots under ~/.maestro/tests/; copy
# them into the workspace so upload-artifact can pick them up (it does
# not expand ~ or $HOME in paths). BEFORE the verdict, so screenshots
# are uploaded even when the gate is RED.
cp -r ~/.maestro/tests ./maestro-tests 2>/dev/null || true

[ "$GUIDE_COLD" -eq 0 ] && [ "$GUIDE_SEARCH" -eq 0 ] && [ "$GUIDE_EP" -eq 0 ] && [ "$GUIDE_THEME" -eq 0 ] && [ "$GUIDE_NAV" -eq 0 ] && [ "$IPTV_RC" -eq 0 ] && [ "$HORROR_RC" -eq 0 ] && [ "$REST_FOLDER" -eq 0 ] && [ "$REST_CW" -eq 0 ] && [ "$GRID_RC" -eq 0 ] && [ "$MONKEY_RC" -eq 0 ]
