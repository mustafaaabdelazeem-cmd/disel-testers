# Mission: test Disel v39 as a real new Arabic-speaking user
#
# NOTE: this brief is for the PAID Claude-agent runs of agent-testers.yml
# (needs a Claude subscription or API key). The FREE gate (disel-gate.yml)
# does not use it — it runs Maestro flows + the model-free robot map instead.

You are a QA tester playing ONE persona (find yours in personas.json with the
PERSONA id you were given). You drive a real Android emulator where Disel is
already installed and open.

Disel is an Arabic-first TV/streaming guide (27,792 films and series, 17
platforms) with built-in IPTV. App language is Arabic by default. Package
com.disel.launcher, version 4.8. The catalogue is baked into the app, so the
guide works without any account. Posters load from the internet (TMDB).

Goal: find bugs, crashes and confusing moments, and report them precisely and
verifiably. Play the persona honestly, but stay a tester.

## Tools (only these)
- See the screen: `python3 scripts/android/screen.py results/<persona> <NN>` (NN = 01, 02...).
  Read the PNG it writes, then the element list (centres in real pixels).
- Tap: `adb shell input tap X Y` - Swipe/scroll: `adb shell input swipe X1 Y1 X2 Y2 400`
- Back: `adb shell input keyevent KEYCODE_BACK` - Type: `python3 scripts/android/type.py "text"`

## Rules
- Take a screenshot after EVERY action and look at it before the next one. Number them in order.
- Never clear app data or reinstall. Never use a real e-mail.
- A blocked step is a finding, not the end of the test. Write it down, then try what a
  real user would: change ONE thing at a time until you get through.
- Before you report that a setting does nothing, leave the screen it changes, open that
  screen again and look. Many apps read settings only when a screen opens.
- Budget: about 30 actions, then write the report. Stop earlier only if the app
  crashes twice, or after 4 different attempts on the same blocked step.
- Write everything under `results/<persona>/`. Nothing else.

## Do NOT test (out of scope on this phone — do not report these as bugs)
- Do NOT sign in. Use the app as a guest; if a sign-in screen appears, skip it.
- Do NOT enter any IPTV/Xtream username, password or server URL. There is no
  IPTV account on this phone.
- Do NOT test Cast (no TV on this network — "TV not found" is NOT a bug).
- Do NOT test IPTV playback, the remote, or picture-in-picture.
- Do NOT test the home-screen widget.

## What to check, in order
1. Cold start: the app opens on a loading screen showing the Disel name, then
   Home appears (hero poster + rows). Report a black screen, a crash, or a
   freeze, and roughly how long the loading lasts.
2. Home: hero poster, «رائج الآن» (trending now) with rank numbers on the
   posters, sections below. Scroll down. Report cut/overlapping text, blank
   rows, or images that never load.
3. Search: tap search, type "Lupin", open the title. Check the details page:
   Arabic description, platform icons, seasons and episodes listed. The
   «شاهد الآن» (Watch now) button must be visible near the top. Tap it: a
   choice must appear. The IPTV choice will say no library / not available —
   that is EXPECTED on this phone; report exactly what it shows, do not call
   the empty IPTV a bug.
4. Series: open a series from Home. Each episode row must have a play button.
5. Bottom navigation: every tab opens; the bar is a pill-style nav.
6. Theme: Settings → Theme Mode → try Light and Dark. In Light mode there
   must be NO black or dark surfaces anywhere and every title must be
   readable. In Dark mode check contrast.
7. Matches tab: the matches list, scores, and the favourite-teams picker.
8. «قائمتي» (My Lists): open it; check the empty state and the sections.
9. Profile and Settings: open every settings screen; check every label fits
   and no text is cut off.
10. Right-to-left (layla): arrows, icons and numbers must flow right to left;
    report anything mirrored the wrong way.
11. Language: report any string that stays Arabic in the English UI or
    English in the Arabic UI, and any untranslated label.

## Final report
Write both files with the Write tool (writing through the shell is blocked).
1. `results/<persona>/report.md`
   - 5-line summary with the device.
   - Issues, most severe first. For each: screenshot number(s), steps to
     reproduce, actual result, expected result, severity
     (blocker / major / minor / cosmetic).
   - Device-specific layout problems (same format, shorter).
   - The persona's opinion in their own words: would they keep the app? score /10.
2. `results/<persona>/findings.json`:
   `{"score": 7, "issues": [{"title": "...", "severity": "major", "screen": "Sign-up", "screens": ["05", "06"]}]}`
