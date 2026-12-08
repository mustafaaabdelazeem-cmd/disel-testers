#!/bin/bash
# Disel gate — Maestro batches + poster-count checks + Monkey, run inside the
# emulator step as ONE shell script.
#
# WHY A FILE, not an inline `script:` block: the android-emulator-runner
# executes each line of an inline script as a separate `/usr/bin/sh -c`,
# so `set +e` and `$?` capture do not survive across lines — the first
# failing batch aborts the whole step and the later batches, the grid
# counts and Monkey never run (that is what happened in gate run
# 48065618578: batch 1 failed and everything after it was skipped).
# As one script, `set +e` holds, every batch runs, and the verdict is a
# single check at the end.
#
# Env: APK_FILE (from the workflow), IPTV_SERVER/IPTV_USER/IPTV_PASS
# (from the step env, sourced from GitHub secrets — never in this file).
set +e
export PATH="$HOME/.maestro/bin:$PATH"
adb install -r -g "$APK_FILE"

# Batch 1 — guide flows (each starts from a clean state).
maestro test --format junit --output maestro-guide-junit.xml maestro/cold-start.yaml maestro/search-lupin.yaml maestro/episode-play-buttons.yaml maestro/theme-light.yaml maestro/bottom-nav.yaml
GUIDE_RC=$?

# Batch 2 — IPTV login + films grid. Ends on the films grid.
maestro test --format junit --output maestro-iptv-junit.xml -e IPTV_SERVER="$IPTV_SERVER" -e IPTV_USER="$IPTV_USER" -e IPTV_PASS="$IPTV_PASS" maestro/iptv-grid.yaml
IPTV_RC=$?

# Direct check for the 2-film grid bug: count poster cells in the
# live view hierarchy. A full grid binds many posterImg nodes; the
# bug shows exactly 2. (RecyclerView/grid only binds visible rows,
# so the bar is >2, not the full library size.)
adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null
adb pull /sdcard/window_dump.xml window_dump_films.xml
FILMS_COUNT=$(grep -o 'resource-id="com.disel.launcher:id/posterImg"' window_dump_films.xml | wc -l)
echo "films-grid posterImg count: $FILMS_COUNT" | tee -a "$GITHUB_STEP_SUMMARY"
GRID_RC=0
if [ "$FILMS_COUNT" -le 2 ]; then echo "::error::films grid shows only $FILMS_COUNT posters (2-film bug)"; GRID_RC=1; fi

# Batch 3 — Horror folder grid. Ends on the Horror grid.
maestro test --format junit --output maestro-horror-junit.xml maestro/iptv-grid-horror.yaml
HORROR_RC=$?
adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null
adb pull /sdcard/window_dump.xml window_dump_horror.xml
HORROR_COUNT=$(grep -o 'resource-id="com.disel.launcher:id/posterImg"' window_dump_horror.xml | wc -l)
echo "horror-grid posterImg count: $HORROR_COUNT" | tee -a "$GITHUB_STEP_SUMMARY"
if [ "$HORROR_COUNT" -le 2 ]; then echo "::error::horror grid shows only $HORROR_COUNT posters (2-film bug)"; GRID_RC=1; fi

# Batch 4 — folder names + CW double-tap. Ends on the player.
maestro test --format junit --output maestro-rest-junit.xml maestro/folder-names.yaml maestro/cw-double-tap.yaml
REST_RC=$?

# Layer 3 — Monkey stress on the same emulator (heavy pass: 4000 events).
adb shell monkey -p com.disel.launcher --throttle 200 -v 4000 > monkey.log 2>&1
MONKEY_RC=0
if grep -qE "// CRASH|// NOT RESPONDING" monkey.log; then echo "::error::Monkey found a crash/ANR (see monkey.log)"; MONKEY_RC=1; fi

echo "guide=$GUIDE_RC iptv=$IPTV_RC horror=$HORROR_RC rest=$REST_RC grid=$GRID_RC monkey=$MONKEY_RC" | tee -a "$GITHUB_STEP_SUMMARY"

# Maestro writes its per-step screenshots under ~/.maestro/tests/; copy
# them into the workspace so upload-artifact can pick them up (it does
# not expand ~ or $HOME in paths). BEFORE the verdict, so screenshots
# are uploaded even when the gate is RED.
cp -r ~/.maestro/tests ./maestro-tests 2>/dev/null || true

[ "$GUIDE_RC" -eq 0 ] && [ "$IPTV_RC" -eq 0 ] && [ "$HORROR_RC" -eq 0 ] && [ "$REST_RC" -eq 0 ] && [ "$GRID_RC" -eq 0 ] && [ "$MONKEY_RC" -eq 0 ]
