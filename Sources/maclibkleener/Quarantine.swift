import Foundation

/// Emits a shell script that *moves* selected items into a dated quarantine
/// folder and writes its own undo script as it goes. Nothing is ever deleted by
/// MacLibKleener itself — the user reads the report, edits the list, and runs
/// it if they agree.
///
/// The script is deliberately split into a plain list of paths and a single
/// generic loop, so removing an item means deleting one line rather than
/// unpicking a block of shell.
enum Quarantine {
    static func script(for report: Report) -> String {
        let items = report.candidates
            .filter(\.quarantinable)
            .sorted { $0.sizeBytes > $1.sizeBytes }

        let total = items.reduce(0) { $0 + $1.sizeBytes }

        // Only collapse the home prefix to $HOME when the scan was of *this*
        // machine's home. Scanning a mounted disk or backup must keep literal
        // paths, or the script would rewrite the wrong Library.
        let scannedHome = report.options.homeDirectory
        let isLocal = scannedHome == NSHomeDirectory()
        let libraryRoot = quote(scannedHome + "/Library", home: scannedHome, collapse: isLocal)

        var lines: [String] = []

        lines.append("#!/bin/bash")
        lines.append("#")
        lines.append("# MacLibKleener quarantine script")
        lines.append("# Generated \(ISO8601DateFormatter().string(from: report.generatedAt))")
        lines.append("#")
        lines.append("# HOW TO EDIT THIS FILE")
        lines.append("#   Everything you might want to change is the ITEMS list below: one line")
        lines.append("#   per item, with its size, dates and evidence in the comments above it.")
        lines.append("#   To keep an item, delete its line or put a # in front of it. That is all")
        lines.append("#   — the logic underneath is generic and needs no edits.")
        lines.append("#")
        lines.append("# WHAT IT DOES")
        lines.append("#   Moves \(items.count) item(s), \(Format.bytes(total)), out of Library into a timestamped")
        lines.append("#   folder under ~/.maclibkleener/quarantine. Nothing is deleted. An undo")
        lines.append("#   script is written into that folder to put everything back.")
        lines.append("#")
        lines.append("#   Run with --dry-run to list what would move without moving anything.")
        lines.append("#")
        lines.append("")
        lines.append("set -uo pipefail")
        lines.append("")
        lines.append("LIBRARY_ROOT=\(libraryRoot)")
        lines.append("QUARANTINE=\"$HOME/.maclibkleener/quarantine/$(date +%Y%m%d-%H%M%S)\"")
        lines.append("")
        lines.append("DRY_RUN=0")
        lines.append("[ \"${1:-}\" = \"--dry-run\" ] && DRY_RUN=1")
        lines.append("")
        lines.append("# ─────────────────────────────────────────────────────────────────────")
        lines.append("#  Items to quarantine. Delete or comment out any line to keep that item.")
        lines.append("# ─────────────────────────────────────────────────────────────────────")
        lines.append("")
        lines.append("ITEMS=(")

        if items.isEmpty {
            lines.append("  # Nothing was flagged for quarantine in this scan.")
        }

        for item in items {
            lines.append("  # \(item.tier.title) · \(item.category.display) · \(Format.bytes(item.sizeBytes)) · last activity \(Format.date(item.lastActivity))")
            for reason in item.evidence {
                lines.append("  #   \(reason)")
            }
            lines.append("  \(quote(item.path, home: scannedHome, collapse: isLocal))")
            lines.append("")
        }

        lines.append(")")
        lines.append("")
        lines.append("# ─────────────────────────────────────────────────────────────────────")
        lines.append("#  No edits needed below here.")
        lines.append("# ─────────────────────────────────────────────────────────────────────")
        lines.append("")
        lines.append("if [ ${#ITEMS[@]} -eq 0 ]; then")
        lines.append("  echo 'Nothing selected — every item was removed from the list.'")
        lines.append("  exit 0")
        lines.append("fi")
        lines.append("")
        lines.append("echo \"MacLibKleener quarantine\"")
        lines.append("echo \"  ${#ITEMS[@]} item(s) selected\"")
        lines.append("echo \"  destination: $QUARANTINE\"")
        lines.append("echo")
        lines.append("")
        lines.append("if [ \"$DRY_RUN\" = 1 ]; then")
        lines.append("  for item in \"${ITEMS[@]}\"; do")
        lines.append("    if [ -e \"$item\" ]; then echo \"  would move: $item\"")
        lines.append("    else echo \"  already gone: $item\"; fi")
        lines.append("  done")
        lines.append("  echo")
        lines.append("  echo 'Dry run — nothing was moved.'")
        lines.append("  exit 0")
        lines.append("fi")
        lines.append("")
        lines.append("read -r -p 'Move these to quarantine? [y/N] ' reply")
        lines.append("case \"$reply\" in [yY]*) ;; *) echo 'Aborted.'; exit 1 ;; esac")
        lines.append("")
        lines.append("mkdir -p \"$QUARANTINE\" || { echo 'Could not create quarantine folder.' >&2; exit 1; }")
        lines.append("UNDO=\"$QUARANTINE/undo.sh\"")
        lines.append("printf '#!/bin/bash\\n# Undo MacLibKleener quarantine. Run to restore everything.\\nset -uo pipefail\\n\\n' > \"$UNDO\"")
        lines.append("chmod +x \"$UNDO\"")
        lines.append("")
        lines.append("moved=0")
        lines.append("failed=0")
        lines.append("skipped=0")
        lines.append("")
        lines.append("for item in \"${ITEMS[@]}\"; do")
        lines.append("  if [ ! -e \"$item\" ]; then")
        lines.append("    echo \"  skipped (already gone): $item\"")
        lines.append("    skipped=$((skipped+1))")
        lines.append("    continue")
        lines.append("  fi")
        lines.append("")
        lines.append("  # Mirror the Library layout inside quarantine so restores are")
        lines.append("  # unambiguous even when two apps share a leaf name.")
        lines.append("  rel=\"${item#\"$LIBRARY_ROOT\"/}\"")
        lines.append("  dest=\"$QUARANTINE/$rel\"")
        lines.append("")
        lines.append("  mkdir -p \"$(dirname \"$dest\")\"")
        lines.append("  if mv \"$item\" \"$dest\"; then")
        lines.append("    echo \"  moved: $rel\"")
        lines.append("    moved=$((moved+1))")
        lines.append("    # %q re-quotes each path so the undo script survives spaces.")
        lines.append("    printf 'mkdir -p %q\\nmv %q %q\\n' \"$(dirname \"$item\")\" \"$dest\" \"$item\" >> \"$UNDO\"")
        lines.append("  else")
        lines.append("    echo \"  FAILED: $item\" >&2")
        lines.append("    failed=$((failed+1))")
        lines.append("  fi")
        lines.append("done")
        lines.append("")
        lines.append("echo")
        lines.append("echo \"Moved $moved, skipped $skipped, failed $failed.\"")
        lines.append("echo \"Quarantine: $QUARANTINE\"")
        lines.append("echo \"Undo with:  $UNDO\"")
        lines.append("echo")
        lines.append("echo 'Use the machine for a while. If nothing breaks, reclaim the space with:'")
        lines.append("echo \"  rm -rf \\\"$QUARANTINE\\\"\"")
        lines.append("")

        return lines.joined(separator: "\n")
    }

    /// Double-quotes a path for the ITEMS list, collapsing the home prefix to
    /// $HOME when the scan was local so the list stays readable.
    private static func quote(_ path: String, home: String, collapse: Bool) -> String {
        let collapsing = collapse && path.hasPrefix(home)
        let body = collapsing ? String(path.dropFirst(home.count)) : path
        // Everything from the filesystem is escaped, including "$" — only the
        // "$HOME" we prepend ourselves is left expandable.
        let escaped = body
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        return collapsing ? "\"$HOME\(escaped)\"" : "\"\(escaped)\""
    }
}
