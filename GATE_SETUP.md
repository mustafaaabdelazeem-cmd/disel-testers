# Disel test gate — setup

This repo is the **free test gate for Disel**. It runs BEFORE any build is
sent to Mostafa: Maestro scripted flows + a poster-count check + Monkey
stress, plus a model-free robot map. RED means fix, rebuild, re-run the
gate — never send a red build to him. GREEN means the build may go to him
for design. Cost: $0 (public repo, Linux runners, no Claude key, no payment).

Repo: `mustafaaabdelazeem-cmd/disel-testers` (public — required for free
runners). It is created from the `pierridotite/mobile-agent-testers`
template, plus the gate additions below. **No Disel source anywhere in it**
(it contains the TMDB key) — APK + flows + briefs only.

## Contents

| Path | What it is |
|---|---|
| `maestro/` | 8 Maestro flows (Layer 1). See `maestro/README.md` in the research report for per-flow notes; each flow file carries its own TUNING notes. |
| `.github/workflows/disel-gate.yml` | The gate workflow: Maestro job (flows + grid counts + Monkey) + robot-map job (dispatches `agent-testers.yml` with `map=robot`) + summary. |
| `.github/workflows/agent-testers.yml` | From the template. Used ONLY for the robot map (`map=robot`, model-free). The paid Claude-agent runs need a Claude key and are NOT part of the gate. |
| `briefs/disel-v39.md` | Agent brief for future PAID Claude runs. Not used by the free gate. |
| `results_public.pem` | The repo's OWN results key (created in step 3). The template ships its own key — the `plan` job fails closed if it is still the template key. |
| `GATE_SETUP.md` | This file. |

## Setup sequence (run on the VM, in order)

### 0. What is already done
- The template is cloned and the gate files are staged locally
  (`workspace/goals/custom-tv-launcher-with-built-in-iptv/files/disel-testers/`).
- The sacrificial IPTV account is selected (step 5): account **#7** in
  `workspace/user/files/x23_IboGold_XTREAM_Codes_03-12-2026.txt`,
  verified **Active** on 2026-12-08 (exp 2027-06-11). Accounts #1, #2, #4,
  #5, #6 are Banned, #3 is Expired; #8–#23 were not checked. If #7 dies,
  re-run the check in `hidden_files/set_iptv_secrets.py` with the next
  index. **No credential value is written anywhere in this repo or in any
  report** — the values are read from the accounts file at setup time only.

### 1. GitHub sign-in (the one interactive step — needs Mostafa)
`gh auth login` in the browser, as **`mustafaaabdelazeem-cmd`**
(recommended, his active account). Muse cannot log in as him. The saved
GitHub login + Gmail device-verification code flow was proven on 2026-12-07.

### 2. Create the repo from the template
```bash
gh repo create disel-testers --public --template pierridotite/mobile-agent-testers --clone
cd disel-testers
```
Then clone that new repo and copy ONLY the gate additions staged locally
into it (never push from the staging dir itself):
`maestro/`, `.github/workflows/disel-gate.yml`, `briefs/disel-v39.md`,
`GATE_SETUP.md`. Commit and push.

### 3. Robot-only setup — keypair + passphrase, NO Claude token
`setup.sh` loops until a Claude token is pasted. For robot-only use, do its
other steps manually and skip the token block entirely:
```bash
# from inside the disel-testers repo, after `gh auth login`
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner)
KEYDIR="$HOME/.mobile-agent-testers"; mkdir -p "$KEYDIR"; chmod 700 "$KEYDIR"
PRIV="$KEYDIR/${REPO//\//_}.pem"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out "$PRIV" 2>/dev/null
chmod 600 "$PRIV"
openssl pkey -in "$PRIV" -pubout -out results_public.pem
openssl rand -hex 32 | gh secret set ARTIFACT_PASSPHRASE
git add results_public.pem && git commit -qm "Add results public key" && git push -q
```
Verify the key is yours, not the template's (the `plan` job fails closed
on the template key, sha256 `3852fd09efc2d4fca26e8154e0595b241b82b850ddcc78bbee2961b03fb3a551`):
```bash
sha256sum results_public.pem
```
The private key stays on this VM (`~/.mobile-agent-testers/<owner>_<repo>.pem`).
**Collecting robot-map results later must run on this same VM**
(`bash scripts/collect.sh <run id>`).

### 4. IPTV secrets (sacrificial account)
On the VM, after `gh auth login`:
```bash
python3 ~/workspace/goals/custom-tv-launcher-with-built-in-iptv/hidden_files/set_iptv_secrets.py \
  --repo mustafaaabdelazeem-cmd/disel-testers --index 7
```
The script parses the accounts file, re-verifies the account against the
panel (prints status only, never the values), and sets the three secrets
`IPTV_SERVER`, `IPTV_USER`, `IPTV_PASS` via `gh secret set` (values go
through stdin, never the command line or any file). Manual fallback: read
account #7 from the same file and run the three `gh secret set` commands
by hand. Never use his main/only IPTV account here — the gate account is
sacrificial by the user's own word (accounts are near expiry; he uses one).

### 5. Publish the v39 APK as a release asset
```bash
gh release create v39 --title "Disel v39 (4.8)" \
  ~/workspace/goals/custom-tv-launcher-with-built-in-iptv/files/DiselApp/Disel-v39.apk
```
Public download URL for the runners:
`https://github.com/mustafaaabdelazeem-cmd/disel-testers/releases/download/v39/Disel-v39.apk`
(The APK is already distributed via MediaFire/Drive; the release asset only
lets the runner download it.)

### 6. Trial gate run
```bash
gh workflow run disel-gate.yml
gh run watch
```
Then read the results:
- `maestro-results` artifact: JUnit XML per batch, `window_dump_films.xml`
  / `window_dump_horror.xml` (poster counts), `monkey.log`.
- `maestro-screenshots` artifact: Maestro's per-step screenshots
  (also under `~/.maestro/tests/` on the runner).
- Robot map: the dispatched `agent-testers.yml` run's results are
  encrypted — collect on this VM with `bash scripts/collect.sh <run id>`
  (writes `runs/<id>/SUMMARY.md` + per-persona reports).

### 7. First-run tuning (expected, normal)
The flows are written against the real UI, but the first gate run will
need 1–2 rounds of selector fixes: exact Arabic labels, waits for the
library fetch, the two point taps in `cw-double-tap.yaml`, the folder row
text («رعب Horror» comes from the panel data). Tune, commit, re-run.
A red first run is a setup signal, not a product verdict.

## What the gate can and cannot test (honest limits)

**Can:** cold start/Home, guide browsing, search (Lupin), title details,
«شاهد الآن» + WatchChoice state, per-episode play buttons, pill bottom
nav, Settings/Profile/«قائمتي», Matches tab, light/dark theme (screenshots
reviewed by Muse), Arabic RTL, the IPTV library load + grid counts +
folder names (with the sacrificial account), the CW double-tap → single
player, crashes/ANRs on any screen (robot map + Monkey).

**Cannot:** his real TV, Cast (no TV on the runner network), the HyperOS
widget, real panel first-byte latency / playback smoothness on a real
network (the emulator shows "starts playing vs stuck on loading", not true
playback quality), the PiP double window as it happens on a real phone
under real timing (partially scriptable — flow 7), validating the v39 OOM
fix (the OOM needed the ~66,500-item IPTV cache on a 256 MB heap; the
emulator starts with an empty cache and 4 GB RAM), Google Sign-In (the
Firebase console step is pending), and **design taste** — that stays
Mostafa's job, by his own words.

## Things still needed from Mostafa (precise list)

1. `gh auth login` in the browser, as `mustafaaabdelazeem-cmd` — the one
   interactive step; everything after it runs from this VM.
2. Confirm the repo: `mustafaaabdelazeem-cmd/disel-testers`, public.
3. Confirm the APK may be published as a public release asset on that
   repo (already distributed via MediaFire/Drive).
4. Nothing else. No Claude key, no subscription, no payment, no API key.
   The sacrificial IPTV account is already selected (account #7) and the
   user authorized sacrificing accounts from that file.
