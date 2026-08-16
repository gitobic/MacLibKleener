# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```sh
swift build -c release                  # release build; debug is ~3x slower to scan
./.build/release/maclibkleener          # scan ~/Library, write reports/
./.build/release/maclibkleener --help   # full flag list
```

There is no test target. Verification is done against **fixture homes**: build a
directory tree containing a `Library/` and point the scanner at it.

```sh
FIX=/tmp/fx
mkdir -p "$FIX/Library/Application Support/com.acmecorp.WidgetMaker"
./.build/release/maclibkleener --home "$FIX" --out "$FIX/out" --fast
python3 -c "import json;[print(i['tier'], i['displayPath']) for i in json.load(open('$FIX/out/report.json'))['candidates']]"
```

`--fast` skips the Spotlight sweep and keeps fixture runs quick. Any behaviour
change to `Classifier` should be re-checked against a fixture covering: a
bundle-id-named leftover from an absent vendor, its cache, a launch agent
pointing at a missing binary, one pointing at a live binary, a folder named
after a system daemon, a sqlite sidecar, and a `com.apple.*` item.

`$HOME` cannot be overridden for testing — `NSHomeDirectory()` reads the passwd
entry and ignores the environment variable. That is why `--home` exists.

The report's embedded JavaScript can be syntax-checked without Node by
evaluating it through JavaScriptCore from a small Swift script (`new Function(...)`
compiles without executing). This project must never take an npm/bun dependency.

## Architecture

A single-pass pipeline in `main.swift`:

```
Inventory.build()  ──►  Scanner.scan()  ──►  AgeContext.infer()  ──►  Classifier
                                                                          │
                                          Report ──► JSON / HTMLReport / Quarantine
```

- **`Inventory`** — what is installed: `.app` bundles and their `CFBundleIdentifier`s,
  a Spotlight sweep, `/var/db/receipts`, `launchctl list` labels, and the names of
  macOS system executables (`/usr/libexec`, `/System/Library/CoreServices`, …).
  The last of these exists because many OS components write to `~/Library` under a
  bare daemon name with no bundle id to match on.
- **`Scanner`** — walks a fixed list of `~/Library` subdirectories (`Scanner.roots`),
  turning each child into a `Candidate`, then sizes them in parallel.
- **`Classifier`** — assigns a `Tier` and the evidence behind it. This is where all
  the judgement lives; the rest is plumbing.
- **`HTMLReport` / `Quarantine`** — presentation only, no decisions.

### Invariants

These are load-bearing. Several were added after the tool recommended deleting
real system data, so change them deliberately, not incidentally.

**The tool never deletes or moves anything.** It emits `quarantine.sh`, which the
user edits and runs. That script *moves* items to a dated folder and writes its
own `undo.sh`. Keep it that way — the whole design assumes the user makes the
final call.

**Failing to match is not evidence of an orphan.** Reaching `likelyOrphan`
requires *positive* identity: a reverse-DNS name whose vendor is demonstrably
absent, or a launch agent whose program no longer exists. Bare words, sqlite
sidecars and daemon-style names go to `possibleOrphan` instead. An earlier
version treated "unmatched" as "orphaned" and flagged `MobileMeAccounts.plist`
(iCloud account preferences) for deletion.

**Age is a confidence modifier, not a gate.** A clean install or Migration
Assistant restore rewrites every timestamp under `~/Library`, so nothing predates
setup and an absolute staleness threshold matches nothing. `AgeContext.infer`
detects this (95th-percentile age below the threshold), reports it prominently,
and falls back to attribution alone. Never let a date test silently suppress all
findings.

**Readability and completeness are separate.** An item that could be opened but
whose subtree hit an error is `partiallyRead`: still classified, size reported as
a lower bound, never quarantinable. Only a top-level read failure yields
`.unknown`. Conflating the two once hid 597 MB of plainly attributable data.

**Sandbox containers never reach the top tier** and stay out of the script unless
`--include-containers`. Attribution there is unreliable and they often hold real
documents. Their names need unwrapping first (`group.` prefix, 10-character team
id); team ids are learned from whichever of a vendor's containers *do* resolve,
using strict matches only so one fuzzy guess cannot mislabel a whole team id.

**`Protected.fragments` outranks everything** — Keychains, Mail, Messages,
Safari, iCloud, Photos and similar are always `keep`.

### Scanning another machine

`--home` points at a mounted disk or backup. When it does: the app/receipt/system
inventory is read from *that* volume (root derived from the `/Users/` prefix),
`launchctl` and Spotlight are skipped as they describe the running system only,
and `quarantine.sh` emits literal paths rather than `$HOME` so it cannot rewrite
the wrong Library.

## Conventions

- Zero package dependencies, Swift 5 language mode (`Package.swift`), deployment
  target macOS 11 so a release binary copied to an older Mac just runs.
- Every finding carries human-readable `evidence` strings explaining *why*. A new
  rule that changes a tier without appending evidence is incomplete.
- The HTML report is one self-contained file: inline CSS/JS, no external requests,
  light/dark via `prefers-color-scheme`. The JSON payload is embedded with every
  `<` replaced by its JSON unicode escape so it cannot terminate the script element.
- `reports/` is gitignored and must stay that way — `report.json` is a full
  inventory of installed apps and Library paths, effectively a machine fingerprint.
