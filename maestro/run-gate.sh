#!/bin/bash
# Disel gate — Maestro flows + grid checks + Monkey, run inside the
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
# loads in ~2s, no app crash in logcat, Monkey clean).
# Round 13: tapping "Wait" does NOT fix a wedged launcher — run
# 48171176513 showed the dialog vanish after one Wait tap and reappear
# DURING every flow, so the old 3-tap escalation never fired. Force-stop
# the launcher the moment the dialog is seen at all, then verify it is
# gone. (Force-stopping com.google.android.apps.nexuslauncher kills only
# the home-screen process, never the Disel app under test.)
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
# A typo'd GATE_PART used to run NO flows and still exit 0 (every RC
# initialises to 0) — a false green. Fail fast on anything unknown.
case "${GATE_PART:-all}" in
  all|guide|design|designb|dzol|iptv) ;;
  *) echo "::error::unknown GATE_PART '${GATE_PART}' (want all|guide|design|designb|dzol|iptv)"; exit 1 ;;
esac

# Gate split (2026-12-29): the emulator kept dying mid-design-flow
# (runs 52581951637, 52590461411) after ~10 min of flows. The workflow
# now runs two parallel jobs on separate runners/emulators:
# GATE_PART=guide (cold/search/episodes/theme/nav/design/dzol) and
# GATE_PART=iptv (iptv/watch/poll/grids/folder/cw/monkey). Each
# emulator lives half as long. Default "all" keeps the old behaviour.
GATE_PART="${GATE_PART:-all}"
GUIDE_COLD=0; GUIDE_SEARCH=0; GUIDE_EP=0; GUIDE_THEME=0; GUIDE_NAV=0
DESIGN_RC=0; DESIGNB_RC=0; DZOL_RC=0; MATCHES_RC=0; FILTER_RC=0; IPTV_RC=0; HORROR_RC=0; REST_FOLDER=0
REST_CW=0; GRID_RC=0; MONKEY_RC=0; IPTV_WATCH_RC=0
echo "gate part: $GATE_PART"

if [ "$GATE_PART" = "all" ] || [ "$GATE_PART" = "guide" ]; then
# Guide flows (each starts from a clean state).
run_flow maestro-coldstart-junit.xml maestro/cold-start.yaml; GUIDE_COLD=$?
run_flow maestro-search-junit.xml maestro/search-lupin.yaml; GUIDE_SEARCH=$?
run_flow maestro-episodes-junit.xml maestro/episode-play-buttons.yaml; GUIDE_EP=$?
run_flow maestro-theme-junit.xml maestro/theme-light.yaml; GUIDE_THEME=$?
run_flow maestro-nav-junit.xml maestro/bottom-nav.yaml; GUIDE_NAV=$?
# Matches section chrome (2026-12-30): date bar + ترتيب/هدافين/فرقي
# static titles; live content deliberately not gated (Worker quota).
run_flow maestro-matches-junit.xml maestro/matches.yaml; MATCHES_RC=$?
# Filter sheet (items 12-14): icon-only entry, sort first, studios.
run_flow maestro-filter-junit.xml maestro/filter-sheet.yaml; FILTER_RC=$?

fi
if [ "$GATE_PART" = "all" ] || [ "$GATE_PART" = "design" ]; then
# v52 design pass: everything v48 checks (thin-line icons + nav labels,
# English titles on the details page, Settings 15 rows, light Home with
# Top lists + genre Top rows, restructured Sections hub, Remote screen
# in light mode) PLUS the v49 rating chip on poster cards and the
# comments section on the details page — see design-v52.yaml.
# Runs before the IPTV login so the IPTV flows still get a clean
# session; ends back on Dark (the app default).
run_flow maestro-design-junit.xml maestro/design-a.yaml; DESIGN_RC=$?
fi
# Design split (2026-12-31): the single long design flow + dzol on
# one emulator kept dying mid-Home-scroll (device offline in most
# attempts); each half gets a fresh emulator like guide/iptv.
if [ "$GATE_PART" = "all" ] || [ "$GATE_PART" = "designb" ]; then
run_flow maestro-designb-junit.xml maestro/design-b.yaml; DESIGNB_RC=$?
fi
if [ "$GATE_PART" = "all" ] || [ "$GATE_PART" = "dzol" ]; then
# Dzol bot: peeking FAB double-tap -> chat opens with greeting +
# chips -> tonight's pick -> Dzol answers. No IPTV needed.
run_flow maestro-dzol-junit.xml maestro/dzol.yaml; DZOL_RC=$?
fi
if [ "$GATE_PART" = "all" ] || [ "$GATE_PART" = "iptv" ]; then
# IPTV login + fetch launch (v43 P0: the flow only LAUNCHES the fetch —
# it no longer waits for the loaded library; see iptv-grid.yaml).
run_flow maestro-iptv-junit.xml -e IPTV_SERVER="$IPTV_SERVER" -e IPTV_USER="$IPTV_USER" -e IPTV_PASS="$IPTV_PASS" maestro/iptv-grid.yaml; IPTV_FLOW_RC=$?

# v44 (d): Watch in IPTV — same session, library not loaded yet: the
# details-page IPTV button must read «ابحث وشغّل من IPTV» and the tap
# must reach the searching state (see iptv-watch-search.yaml). The
# search OUTCOME is not gated (the live leg is unbounded on the
# throttled runner); the screenshot is reviewed in the findings report.
run_flow maestro-iptv-watch-junit.xml maestro/iptv-watch-search.yaml; IPTV_WATCH_RC=$?

# --- v43 P0: decoupled IPTV publish poll (replaces the single 2400 s
# Maestro marker wait that failed runs 18/19/20 by <1 min) ---
# KNOWN RUNNER LIMITATION, not an app failure: the fetch takes ~40 min
# on runners because the panel throttles datacenter IPs (~100 KB/s).
# Trend on this panel, same account: 7m23s (run 10) -> 10.5-11 (run 13)
# -> 15-16 (run 14) -> 21-22 (run 16) -> 30-31 (run 18) -> ~40.5
# (run 19) -> ~40.5 (run 20, v42 — v42's parallel fetch did NOT move
# it: parallel threads share the same throttled pipe). Do NOT raise the
# budget again to chase it — the poll is the arbiter, and a timeout here
# means "did not publish within budget on a throttled runner" until the
# progress evidence says otherwise.
# The poll asserts what the APP controls only indirectly (the library
# publishes) — the launch steps above are the app-controlled assertions.
# v47 (run 48450989270): the publish signal is the COUNTS line
# («15740 قناة • 30056 فيلم • 8993 مسلسل», all three buckets non-zero
# AND stable across two consecutive polls) — the old «أضيف حديثًا —
# أفلام» marker is layout-dependent and never appeared despite 30,056
# published films, so the poll burned its whole budget and the four
# flows died on their marker waits.
# It ALSO records the sync progress line («بحدّث … %») whenever it
# appears in a dump — informational only, NOT a gate. v44: the first
# Save load now reports progress (fetchMergedLibraryDetailed with
# fetchListener + lazyListener), so the line is EXPECTED on this path
# — its absence on a v44 run is worth a note in the findings, but the
# poll still does not fail on it (the line is per-bucket and the dump
# cadence can miss a transient line).
POLL_BUDGET_ITERS=50   # 50 x ~60 s = ~50 min of polling
POLL_EVERY_S=60
# Counts-line regex: the IPTV home top counter, e.g.
# «15740 قناة • 30056 فيلم • 8993 مسلسل». Any digits = on the IPTV
# home; all three non-zero = a published library. (The settings
# diagnostics line uses the plurals «قنوات/أفلام/مسلسلات», so it
# cannot match this singular pattern.)
COUNTS_RE='[0-9,]+ قناة • [0-9,]+ فيلم • [0-9,]+ مسلسل'
# Verified navigation to the IPTV home (v47, run 48450989270): the old
# fire-and-forget raw tap + 5 s re-dump never held — navigation on the
# runner takes ~14 s per tap, so the re-dump still showed Home. This
# taps navIptv (or Back when the player is up and there is no bottom
# nav — Back also dismisses the folder picker dialog), then re-dumps
# in a short loop until the counts line appears (up to ~45 s), retrying
# the tap up to 3 times. Returns 0 once the IPTV home is confirmed,
# 1 otherwise.
navigate_to_iptv_home() {
  local attempt=0
  while [ "$attempt" -lt 3 ]; do
    adb shell uiautomator dump /sdcard/window_dump_poll.xml >/dev/null 2>&1
    adb pull /sdcard/window_dump_poll.xml window_dump_poll.xml >/dev/null 2>&1
    if grep -qE "$COUNTS_RE" window_dump_poll.xml 2>/dev/null; then
      return 0
    fi
    # The dump is a SINGLE line (wc -l = 0), so a plain grep returns the
    # whole hierarchy and the old bounds extraction produced multi-line
    # coords — the tap never actually fired in run 48450989270. Isolate
    # the navIptv NODE tag first, then take ITS bounds.
    NAV_NODE=$(grep -o '<node[^>]*resource-id="com.disel.launcher:id/navIptv"[^>]*>' window_dump_poll.xml 2>/dev/null | head -1)
    NAV_BOUNDS=$(echo "$NAV_NODE" | grep -o 'bounds="\[[0-9,]*\]\[[0-9,]*\]"' 2>/dev/null)
    if [ -n "$NAV_BOUNDS" ]; then
      NAV_CX=$(echo "$NAV_BOUNDS" | awk -F'[^0-9]+' '{print int(($2+$4)/2)}')
      NAV_CY=$(echo "$NAV_BOUNDS" | awk -F'[^0-9]+' '{print int(($3+$5)/2)}')
      echo "iptv poll: tapping navIptv (attempt $((attempt + 1))/3)" | tee -a "$GITHUB_STEP_SUMMARY"
      adb shell input tap "$NAV_CX" "$NAV_CY" >/dev/null 2>&1
    else
      echo "iptv poll: no navIptv coords (player up?) — pressing Back" | tee -a "$GITHUB_STEP_SUMMARY"
      adb shell input keyevent 4 >/dev/null 2>&1
    fi
    local w=0
    while [ "$w" -lt 9 ]; do
      sleep 5
      adb shell uiautomator dump /sdcard/window_dump_poll.xml >/dev/null 2>&1
      adb pull /sdcard/window_dump_poll.xml window_dump_poll.xml >/dev/null 2>&1
      if grep -qE "$COUNTS_RE" window_dump_poll.xml 2>/dev/null; then
        return 0
      fi
      w=$((w + 1))
    done
    attempt=$((attempt + 1))
  done
  # v47 harness (run 48519319520): the open-folder screen has NO bottom
  # nav, so navIptv can never be found and Back presses never return
  # home — the poll looped 2h23m on this. If the app is in the
  # FOREGROUND on a no-nav screen, relaunch it (lands on a screen with
  # the bottom nav) and check the counts line once more before giving
  # up. (The outer poll already relaunches when the app is NOT in the
  # foreground; this is the foreground counterpart. One relaunch per
  # navigate call, so the escape is bounded by the poll budget.)
  adb shell uiautomator dump /sdcard/window_dump_poll.xml >/dev/null 2>&1
  adb pull /sdcard/window_dump_poll.xml window_dump_poll.xml >/dev/null 2>&1
  if grep -q 'package="com.disel.launcher"' window_dump_poll.xml 2>/dev/null \
     && ! grep -q 'resource-id="com.disel.launcher:id/navIptv"' window_dump_poll.xml 2>/dev/null; then
    echo "iptv poll: foreground on a no-nav screen — relaunching app to recover" | tee -a "$GITHUB_STEP_SUMMARY"
    adb shell am start -n com.disel.launcher/.MainActivity >/dev/null 2>&1
    sleep 10
    adb shell uiautomator dump /sdcard/window_dump_poll.xml >/dev/null 2>&1
    adb pull /sdcard/window_dump_poll.xml window_dump_poll.xml >/dev/null 2>&1
    if grep -qE "$COUNTS_RE" window_dump_poll.xml 2>/dev/null; then
      return 0
    fi
  fi
  echo "iptv poll: WARNING — could not reach the IPTV home after 3 attempts" | tee -a "$GITHUB_STEP_SUMMARY"
  return 1
}
poll_iptv_library() {
  local i=0 seen="" prev_counts=""
  while [ "$i" -lt "$POLL_BUDGET_ITERS" ]; do
    # v90: if the emulator itself died, polling for 50 min only
    # burns the job timeout and hides the real failure. Bail fast.
    if ! adb get-state >/dev/null 2>&1; then
      echo "::error::emulator device gone during IPTV poll — aborting poll (infra failure, see flow logs above)"
      break
    fi
    dismiss_anr_dialogs
    adb shell uiautomator dump /sdcard/window_dump_poll.xml >/dev/null 2>&1
    adb pull /sdcard/window_dump_poll.xml window_dump_poll.xml >/dev/null 2>&1
    # v46: the app must be in the FOREGROUND for the dump to see the
    # counts line (run 23: the final dump was the Android LAUNCHER home —
    # the app had left the foreground entirely, so the poll could
    # never see the library even though it had published by 18:04:59).
    # If no node in the dump belongs to Disel, relaunch it and dump
    # again before checking the counts.
    if ! grep -q 'package="com.disel.launcher"' window_dump_poll.xml 2>/dev/null; then
      echo "iptv poll: app not in foreground — relaunching" | tee -a "$GITHUB_STEP_SUMMARY"
      adb shell am start -n com.disel.launcher/.MainActivity >/dev/null 2>&1
      sleep 5
      adb shell uiautomator dump /sdcard/window_dump_poll.xml >/dev/null 2>&1
      adb pull /sdcard/window_dump_poll.xml window_dump_poll.xml >/dev/null 2>&1
    fi
    # v47 harness (run 48450989270): the app can stay in the FOREGROUND
    # on the wrong screen — the failed watch flow strands it on the Lupin
    # details page, and Home shows the same «شاهد الآن» hero button, so
    # the old check keyed on that string fired on Home too and could not
    # tell the two apart. The counts line is the screen test instead:
    # it is present (any digits) only on the IPTV home. If it is absent,
    # navigate there with verification (see navigate_to_iptv_home) —
    # the message names the screen we were actually on. Poll budget
    # unchanged (50 x 60 s).
    if ! grep -qE "$COUNTS_RE" window_dump_poll.xml 2>/dev/null; then
      if grep -q "رائج الآن" window_dump_poll.xml 2>/dev/null; then
        echo "iptv poll: on Home, not IPTV home — navigating back" | tee -a "$GITHUB_STEP_SUMMARY"
      elif grep -q "شاهد الآن" window_dump_poll.xml 2>/dev/null; then
        echo "iptv poll: on details page, not IPTV home — navigating back" | tee -a "$GITHUB_STEP_SUMMARY"
      else
        echo "iptv poll: not on IPTV home — navigating back" | tee -a "$GITHUB_STEP_SUMMARY"
      fi
      navigate_to_iptv_home || true
    fi
    local prog
    prog=$(grep -o 'بحدّث[^"]*' window_dump_poll.xml 2>/dev/null | head -1)
    if [ -n "$prog" ] && [ "$prog" != "$seen" ]; then
      seen="$prog"
      echo "iptv poll: progress line: $prog" | tee -a "$GITHUB_STEP_SUMMARY"
    fi
    # v47 harness (run 48450989270): publish = counts line with all
    # three buckets non-zero AND identical to the previous poll.
    # Identical across two 60 s polls means the fetch ended; a bucket
    # still streaming changes its count every poll, and a bucket at 0
    # (run 24: 0 live / 0 VOD) is a partial publish, not a publish.
    local counts live_n vod_n series_n
    counts=$(grep -oE "$COUNTS_RE" window_dump_poll.xml 2>/dev/null | head -1)
    if [ -n "$counts" ]; then
      # v71 harness: counts are comma-formatted («15,741 قناة • …») —
      # strip commas or [ "$live_n" -gt 0 ] errors and the poll
      # reports "a bucket still 0" forever on a published library
      # (run 51350313488: 15,741/33,907/12,638 stable, poll burned
      # its whole 50 min budget).
      live_n=$(echo "$counts" | awk '{print $1}' | tr -d ',')
      vod_n=$(echo "$counts" | awk '{print $4}' | tr -d ',')
      series_n=$(echo "$counts" | awk '{print $7}' | tr -d ',')
      if [ "$live_n" -gt 0 ] && [ "$vod_n" -gt 0 ] && [ "$series_n" -gt 0 ]; then
        if [ "$counts" = "$prev_counts" ]; then
          echo "iptv poll: library published (counts stable: $counts) after ~$((i * POLL_EVERY_S))s of polling" | tee -a "$GITHUB_STEP_SUMMARY"
          return 0
        fi
        echo "iptv poll: counts non-zero, still changing: $counts" | tee -a "$GITHUB_STEP_SUMMARY"
      else
        echo "iptv poll: counts present, a bucket still 0: $counts" | tee -a "$GITHUB_STEP_SUMMARY"
      fi
      prev_counts="$counts"
    fi
    i=$((i + 1))
    sleep "$POLL_EVERY_S"
  done
  echo "::error::IPTV library did not publish within ~$((POLL_BUDGET_ITERS * POLL_EVERY_S))s of polling — the counts line never showed all three buckets non-zero and stable; known runner limitation (panel throttling of datacenter IPs; trend ~40.5 min, flat since run 19), not necessarily an app failure; check the poll counts lines above and the Maestro log to tell them apart" | tee -a "$GITHUB_STEP_SUMMARY"
  return 1
}
IPTV_RC=0
[ "$IPTV_FLOW_RC" -eq 0 ] || IPTV_RC=1
# v47 harness (run 48498667244): the poll's own result is the publish
# arbiter — keep it separate from IPTV_RC. The films check below is
# gated on POLL_RC, NOT IPTV_RC: in run 48498667244 the poll printed
# "library published" 3 ms BEFORE the script skipped the films check
# with "never published", because IPTV_RC was already 1 from the iptv
# FLOW failing on a stale folder-name assert. "Iptv flow failed" and
# "library never published" are different facts — conflating them
# skips the grid check on a published library.
poll_iptv_library; POLL_RC=$?
[ "$POLL_RC" -eq 0 ] || IPTV_RC=1

# Direct check for the 2-film grid bug (v43 P0: title-text evidence).
# A film/series cell renders its title as a TextView ("NAME - YYYY");
# the bug shows exactly 2 cells. (The old poster-image resource-id grep
# read 0 on FULL grids — dumped poster nodes carry empty resource-ids. Round
# 11 replaced it with a poster-bounds ImageView count, which DOES separate
# full from empty on the run-20 dumps (horror 8 vs login-form 1) — but
# bounds are layout-fragile: a column-width change breaks the filter
# silently. Title text is the real evidence the run-20 findings point
# at: the horror dump carries 6 year-suffixed titles as text, the
# login-form dump 0. The bounds count stays below as a recorded
# secondary signal, NOT a gate.)
# Poster counting (round 11, kept as secondary signal only): the old check
# grepped the poster-image resource-id, but dumped poster ImageViews carry
# EMPTY resource-ids, so it read 0 on a FULL grid (run 13 horror dump: 8
# posters visible, count 0). Count poster-SIZED ImageViews instead: on
# the 1080x2400 emulator the grid is 2 columns and each poster cell is
# 488px wide (partial rows can be as short as ~130px tall, so the height
# bar is low); nav icons are <=84px wide and a wide hero banner is >600px,
# so neither can inflate the count. A bare login-form screen has one
# 394x236 logo image that also counts — it still fails the >2 bar,
# as it should (the grid is not showing there).
count_poster_images() {
  grep -o '<node[^>]*class="android.widget.ImageView"[^>]*>' "$1" \
    | grep -o 'bounds="\[[0-9,]*\]\[[0-9,]*\]"' \
    | awk -F'[^0-9]+' '{w=$4-$2; h=$5-$3; if (w>=300 && w<=600 && h>=100) n++} END {print n+0}'
}
count_grid_titles() {
  grep -o 'text="[^"]* - \(19\|20\)[0-9][0-9]"' "$1" | wc -l
}

# Films grid. Only runs once the poll confirmed the library published —
# a dump taken before publish is the login form, and checking it would
# repeat the runs 18/19/20 artifact (a publish failure misread as a
# 2-film verdict). The films flow re-opens the IPTV tab and proves the
# SAVED library shows immediately (120 s counts-line wait). Ends on the
# films grid — the workflow dumps the screen right after this flow.
# v47 harness (run 48498667244): gated on POLL_RC (the poll's result),
# not IPTV_RC — see the note above the poll call. The else branch's
# "never published" message is now true by construction.
GRID_RC=0
if [ "$POLL_RC" -eq 0 ]; then
  run_flow maestro-iptv-films-junit.xml maestro/iptv-grid-films.yaml; FILMS_RC=$?
  [ "$FILMS_RC" -eq 0 ] || IPTV_RC=1
  dismiss_anr_dialogs
  adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null
  adb pull /sdcard/window_dump.xml window_dump_films.xml
  FILMS_TITLES=$(count_grid_titles window_dump_films.xml)
  FILMS_POSTERS=$(count_poster_images window_dump_films.xml)
  echo "films-grid titled cells: $FILMS_TITLES (poster-sized images: $FILMS_POSTERS)" | tee -a "$GITHUB_STEP_SUMMARY"
  # Guard against a false pass: the count is only meaningful on the films
  # grid screen itself (run 48074093878 counted 9 posters of the onboarding
  # title picker because the flow never left it). Fail loudly instead.
  # The login-form guard is the runs 18/19/20 artifact: a dump of the Xtream
  # login form means the library has NOT published — that is a publish
  # failure, not a 2-film verdict, so it gets its own message.
  # v47 harness (run 48498667244): the films flow now ends on the vod
  # SECTION (btnIptvMovies), whose counts line reads «الأفلام • N» —
  # the «كل الأفلام» header exists only on the home section, so the
  # screen guard checks the vod counts line instead.
  if grep -q "اختار اللي يعجبك" window_dump_films.xml || ! grep -qE "الأفلام • [1-9][0-9,]*" window_dump_films.xml; then echo "::error::films dump is not the films grid screen"; GRID_RC=1; fi
  if grep -q "Xtream Codes" window_dump_films.xml; then echo "::error::films dump is the IPTV login form — the library has not published yet (not a 2-film verdict)"; GRID_RC=1; fi
  # v47 harness (run 48512833235): gate the films check on the POSTER
  # count, not the visible-title count — the vod section starts low
  # (search row + CW row above the grid), so only one title row fits
  # the viewport and the title count reads 2 on a FULL grid (4 posters,
  # 30,221 films). The title count stays as a recorded secondary signal
  # (echoed above); the poster count is the gate.
  if [ "$FILMS_POSTERS" -le 2 ]; then echo "::error::films grid shows only $FILMS_POSTERS poster images (2-film bug)"; GRID_RC=1; fi
else
  echo "::error::films grid check skipped — IPTV library never published (see poll above)"; GRID_RC=1
fi

# Horror folder grid. Ends on the Horror grid.
run_flow maestro-horror-junit.xml maestro/iptv-grid-horror.yaml; HORROR_RC=$?
dismiss_anr_dialogs
adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null
adb pull /sdcard/window_dump.xml window_dump_horror.xml
HORROR_TITLES=$(count_grid_titles window_dump_horror.xml)
HORROR_POSTERS=$(count_poster_images window_dump_horror.xml)
echo "horror-grid titled cells: $HORROR_TITLES (poster-sized images: $HORROR_POSTERS)" | tee -a "$GITHUB_STEP_SUMMARY"
# Horror screen guard (round 12): NO text guard here. The folder's display
# name («Horror رعب») never appears on the grid screen —
# it shows only film titles (run 14: the old "رعب" grep failed on full
# grids with 6–8 posters). The real validation is the onboarding check
# below + the count>2 check; the films guard (vod counts line «الأفلام • N»
# must be present) is correct and stays.
if grep -q "اختار اللي يعجبك" window_dump_horror.xml; then echo "::error::horror dump is not the Horror grid screen"; GRID_RC=1; fi
if grep -q "Xtream Codes" window_dump_horror.xml; then echo "::error::horror dump is the IPTV login form — the library has not published yet (not a 2-film verdict)"; GRID_RC=1; fi
# v47 harness (run 48498667244): the titles count is only meaningful on
# a grid screen. If the horror FLOW failed, it died before opening the
# folder (run 48498667244: the dump was the IPTV home + folders drawer,
# 0 titles — expected, not the 2-film bug), so skip the count check
# with a clear message instead of misreporting the bug. The flow's own
# HORROR_RC already fails the gate.
if grep -q "شاهد الآن" window_dump_horror.xml; then echo "::error::horror dump is a details dialog, not the Horror grid screen (a swipe may have opened it — see horror flow)"; GRID_RC=1; fi
if [ "$HORROR_RC" -eq 0 ]; then
  # v71 harness (run 51365919173): gate on POSTER count like films
  # (run 48512833235) — the horror grid viewport fits ~one title row,
  # so titled cells read 2 on a full grid (4 posters, flow passed).
  # Title count stays a recorded secondary signal.
  if [ "$HORROR_POSTERS" -le 2 ]; then echo "::error::horror grid shows only $HORROR_POSTERS poster images (2-film bug)"; GRID_RC=1; fi
else
  echo "horror grid check skipped — horror flow failed before reaching the grid (see horror flow above); not a 2-film verdict" | tee -a "$GITHUB_STEP_SUMMARY"
fi

# Folder names + CW double-tap (same session, no clearState).
run_flow maestro-folder-junit.xml maestro/folder-names.yaml; REST_FOLDER=$?
run_flow maestro-cw-junit.xml maestro/cw-double-tap.yaml; REST_CW=$?

# Layer 3 — Monkey stress on the same emulator (2000 events, seeded).
dismiss_anr_dialogs
# v90 gate fix: a dead emulator must not hang the job to the 150 min
# timeout (runs 52043791871/52059713098/52075456377 hung after the
# guide verdict line on adb calls to a gone device). Bound every
# late adb call with timeout so the gate ends RED fast instead.
# v90 run 52100446040: Monkey ANR at load 9.43 even on 4 cores;
# same 4000 events, slower throttle so the emulator can keep up.
# 2026-12-30 integrity fix: 4000 events x 600 ms throttle = 40 min
# nominal, but the timeout below was 1800 s (30 min) and the verdict
# only grepped for crash/ANR — so Monkey was ALWAYS killed mid-run
# and still passed, with unknown real coverage. 2000 events at the
# same 600 ms throttle (~20 min nominal) fits the 1800 s bound with
# headroom, and the verdict now requires completion. Fixed seed =
# reproducible event stream. Event mix is pinned in-app (touch/
# motion/dpad/back/anyevent; no syskeys/appswitch/trackball/pinch/
# rotation/flip — those leave the app or wedge the launcher and were
# pure noise). Percentages must sum to 100.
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
timeout 1800 adb shell monkey -p com.disel.launcher -s "$MONKEY_SEED" --throttle 600 \
  --pct-touch 55 --pct-motion 20 --pct-nav 10 --pct-majornav 5 --pct-anyevent 10 \
  --pct-syskeys 0 --pct-appswitch 0 --pct-trackball 0 --pct-pinchzoom 0 \
  --pct-rotation 0 --pct-flip 0 -v 2000 > monkey.log 2>&1
MONKEY_CMD_RC=$?
MONKEY_RC=0
if [ "$MONKEY_CMD_RC" -ne 0 ]; then
  echo "::error::Monkey did not complete (exit $MONKEY_CMD_RC; 124 = timeout kill) — partial stress is not a pass (see monkey.log)"; MONKEY_RC=1
fi
if ! grep -q "Events injected: 2000" monkey.log; then
  echo "::error::Monkey injected fewer than 2000 events — coverage incomplete (see monkey.log)"; MONKEY_RC=1
fi
# logcat FATAL check (hunt 2026-12-31): Monkey's own // CRASH line misses
# crashes in a process Monkey does not watch / after its last event. Any
# FATAL EXCEPTION for OUR package in the Monkey window fails the gate;
# other processes' fatals are recorded but do not fail it.
timeout 60 adb logcat -d -b crash > logcat-crash.txt 2>/dev/null || true
timeout 60 adb logcat -d 2>/dev/null | grep -A 30 "FATAL EXCEPTION" > logcat-fatal.txt || true
if grep -q "Process: com.disel.launcher" logcat-fatal.txt logcat-crash.txt 2>/dev/null; then echo "::error::logcat FATAL EXCEPTION for com.disel.launcher during Monkey (see logcat-fatal.txt / logcat-crash.txt)"; MONKEY_RC=1; fi
if grep -qE "// CRASH|// NOT RESPONDING" monkey.log; then
  echo "::error::Monkey found a crash/ANR (see monkey.log)"; MONKEY_RC=1
  # v47 (gate run 48667330468): Monkey's own "anr traces" section
  # cannot read /data/anr/traces.txt (status 1 — the shell user cannot
  # read it on API 34), so that ANR's main-thread stack was never
  # captured and the culprit stayed unproven. The emulator is
  # userdebug, so adb root works: pull the traces + a meminfo + the
  # ANR slice of logcat so the next ANR names its culprit. All
  # guarded — a failed capture must never fail the gate itself.
  adb root >/dev/null 2>&1 || true
  # v47 (gate run 48673667735): the traces cat came back 0 bytes — adb
  # root restarts adbd, so the cat can race the restart; wait for the
  # device, then retry once if the file is still empty. The ANR also
  # lands in DropBox (data_app_anr) — pull that as a second source for
  # the main-thread stack. All guarded — a failed capture must never
  # fail the gate itself.
  adb wait-for-device >/dev/null 2>&1 || true
  adb shell cat /data/anr/traces.txt > anr-traces.txt 2>/dev/null || true
  if [ ! -s anr-traces.txt ]; then sleep 2; adb shell cat /data/anr/traces.txt > anr-traces.txt 2>/dev/null || true; fi
  adb shell dumpsys dropbox --print data_app_anr 2>/dev/null | head -400 > anr-dropbox.txt 2>/dev/null || true
  adb shell dumpsys meminfo com.disel.launcher > anr-meminfo.txt 2>/dev/null || true
  adb logcat -d 2>/dev/null | grep -A 80 "ANR in com.disel.launcher" | head -200 > anr-logcat.txt 2>/dev/null || true
fi

fi
echo "guide cold=$GUIDE_COLD search=$GUIDE_SEARCH episodes=$GUIDE_EP theme=$GUIDE_THEME nav=$GUIDE_NAV matches=$MATCHES_RC filter=$FILTER_RC design=$DESIGN_RC designb=$DESIGNB_RC dzol=$DZOL_RC iptv=$IPTV_RC horror=$HORROR_RC folder=$REST_FOLDER cw=$REST_CW grid=$GRID_RC monkey=$MONKEY_RC watch=$IPTV_WATCH_RC" | tee -a "$GITHUB_STEP_SUMMARY"

# v47 (gate run 48682307307): two flows failed on a launchApp that
# never brought the app forward (failure screenshots showed the Android
# launcher) — slow cold start or an intermittent start crash, not
# distinguishable from the Maestro log alone. Keep the last logcat
# FATAL/AndroidRuntime lines for the Disel package so the next such
# failure names a crash or exonerates the app. Guarded — never fails
# the gate itself.
timeout 60 adb logcat -d 2>/dev/null | grep -a "FATAL\|AndroidRuntime" | grep -a "com.disel" | tail -40 >> flow-failure-logcat.txt 2>/dev/null || true

# Maestro writes its per-step screenshots under ~/.maestro/tests/; copy
# them into the workspace so upload-artifact can pick them up (it does
# not expand ~ or $HOME in paths). BEFORE the verdict, so screenshots
# are uploaded even when the gate is RED.
cp -r ~/.maestro/tests ./maestro-tests 2>/dev/null || true

[ "$GUIDE_COLD" -eq 0 ] && [ "$GUIDE_SEARCH" -eq 0 ] && [ "$GUIDE_EP" -eq 0 ] && [ "$GUIDE_THEME" -eq 0 ] && [ "$GUIDE_NAV" -eq 0 ] && [ "$MATCHES_RC" -eq 0 ] && [ "$FILTER_RC" -eq 0 ] && [ "$DESIGN_RC" -eq 0 ] && [ "$DESIGNB_RC" -eq 0 ] && [ "$DZOL_RC" -eq 0 ] && [ "$IPTV_RC" -eq 0 ] && [ "$HORROR_RC" -eq 0 ] && [ "$REST_FOLDER" -eq 0 ] && [ "$REST_CW" -eq 0 ] && [ "$GRID_RC" -eq 0 ] && [ "$MONKEY_RC" -eq 0 ] && [ "$IPTV_WATCH_RC" -eq 0 ]
