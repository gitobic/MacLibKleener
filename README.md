# MacLibKleener

Finds stale, orphaned and regenerable data in `~/Library` and explains its reasoning,
so you can decide what to delete.

It never deletes anything. A scan produces three files:

| File | What it is |
| --- | --- |
| `reports/report.html` | Browsable report, grouped by confidence, with a flat sortable/filterable table |
| `reports/report.json` | The same findings, machine-readable, for diffing runs |
| `reports/quarantine.sh` | A script you read and run yourself — it *moves* flagged items to a dated folder and writes an undo script |

## Install

### Download the release binary

One self-contained ~400 KB executable. Apple silicon, macOS 11 or later. It links
only against libraries that ship with macOS, so nothing else needs installing —
no Swift toolchain, no Xcode.

With the GitHub CLI:

```sh
gh release download --repo gitobic/MacLibKleener -p maclibkleener-macos-arm64
chmod +x maclibkleener-macos-arm64
./maclibkleener-macos-arm64
```

Or with curl:

```sh
curl -L -o maclibkleener \
  https://github.com/gitobic/MacLibKleener/releases/latest/download/maclibkleener-macos-arm64
chmod +x maclibkleener
./maclibkleener
```

Both of these avoid Gatekeeper. The binary is ad-hoc signed rather than notarized,
so macOS blocks it if it arrives carrying the quarantine attribute — which is what
happens when you download it through a browser or receive it by AirDrop. `curl` and
`gh release download` do not set that attribute. If you do get "cannot be opened
because the developer cannot be verified", clear it:

```sh
xattr -d com.apple.quarantine maclibkleener
```

To copy it to another Mac, `scp` preserves both the executable bit and the absence
of the quarantine attribute:

```sh
scp maclibkleener othermac:~/bin/
```

### Or build from source

Requires Swift 6 (Xcode Command Line Tools are enough — no Xcode, no package
dependencies, no npm).

```sh
swift build -c release
./.build/release/maclibkleener
open reports/report.html
```

## How it decides

Findings are grouped into tiers, and every item lists the evidence behind its tier.

- **Likely orphaned** — the item's name identifies a specific vendor (a reverse-DNS
  bundle id) and no trace of that vendor remains, or a launch agent points at a
  program that no longer exists. Only these go into the quarantine script by default.
- **Regenerable** — caches, logs, saved state, HTTP storage. The owning app rebuilds
  them; removal costs at most a slower first launch.
- **Possibly orphaned** — unmatched, but the name doesn't identify anything (a bare
  word, a sqlite sidecar, a daemon-style name), or it is a sandbox container, or
  something is still writing to it. Review these yourself.
- **Keep** — matched to an installed app, an installer receipt, a still-present
  vendor, a macOS system executable, or on the protected list (Keychains, Mail,
  Messages, Safari, iCloud, Photos and similar).
- **Unreadable** — macOS privacy protection blocked the read. Not judged either way.

Attribution draws on installed `.app` bundles and their `CFBundleIdentifier`s, a
Spotlight sweep for apps outside `/Applications`, installer receipts in
`/var/db/receipts`, loaded `launchctl` labels, and the names of macOS's own system
executables.

**Failing to match is not treated as evidence of an orphan.** Plenty of legitimate
things (system stores, sqlite sidecars, daemon folders) carry names nothing can match
against — so reaching the top tier requires positive identification of an absent
vendor, not merely the absence of a match.

### A note on file dates

Dates are a weak signal and the tool says so when they are worthless. A clean install
or a Migration Assistant restore rewrites every timestamp under `~/Library`, so
nothing predates the setup date and an absolute staleness threshold can never match.
MacLibKleener detects that condition, reports it prominently, and falls back to
attribution alone. Where dates *are* meaningful, `--stale-days` applies.

Access times are also unreliable in the other direction — Spotlight indexing and
backups touch files without you doing anything — so activity is taken as the newest
of access, modification and creation time across an item's whole subtree.

## Full Disk Access

Without it, macOS hides parts of `~/Library` (Mail, Safari, Messages and more) and
those show up as *Unreadable* rather than being silently skipped. For a complete
scan: System Settings → Privacy & Security → Full Disk Access → add your terminal,
then rerun.

## Options

```
--home <dir>           Home directory to scan (default: your own). Point at a mounted
                       disk or backup to audit another Mac:
                       --home /Volumes/OldMac/Users/you
--out <dir>            Where to write the report (default: reports)
--stale-days <n>       Days without activity before an unattributed item counts as
                       stale (default: 180)
--min-size <mb>        Omit items smaller than this (likely orphans are always kept)
--include-containers   Let sandbox containers into the quarantine script. Off by
                       default — attribution there is unreliable and they often hold
                       real documents.
--include-regenerable  Also quarantine caches, logs and saved state.
--fast                 Skip the Spotlight sweep. Faster, slightly weaker attribution.
--json-only            Write report.json only.
```

When `--home` points elsewhere, apps and receipts are read from *that* volume, and
the quarantine script uses literal paths rather than `$HOME` so it cannot rewrite the
wrong Library.

## The quarantine workflow

1. Read `reports/report.html`.
2. Open `reports/quarantine.sh`. Everything editable is the `ITEMS` list at the top —
   one line per path, with its size, dates and evidence in the comments above it. To
   keep something, delete its line or comment it out. The logic below the list is
   generic and needs no edits.
3. `./reports/quarantine.sh --dry-run` to see exactly what would move.
4. Run it for real. It prompts once, then moves items to
   `~/.maclibkleener/quarantine/<timestamp>/`, mirroring the `~/Library` layout.
5. Use the machine for a while. If something breaks, run the `undo.sh` written into
   that folder.
6. Once satisfied, `rm -rf` the quarantine folder to actually reclaim the space.
