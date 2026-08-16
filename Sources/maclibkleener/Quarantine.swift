import Foundation

/// Emits a shell script that *moves* selected items into a dated quarantine
/// folder and writes its own undo script as it goes. Nothing is ever deleted by
/// MacLibKleener itself — the user reads the report, reads the script, and runs
/// it if they agree.
enum Quarantine {
    static func script(for report: Report) -> String {
        let items = report.candidates
            .filter(\.quarantinable)
            .sorted { $0.sizeBytes > $1.sizeBytes }

        let total = items.reduce(0) { $0 + $1.sizeBytes }
        var lines: [String] = []

        lines.append("#!/bin/bash")
        lines.append("# MacLibKleener quarantine script")
        lines.append("# Generated \(ISO8601DateFormatter().string(from: report.generatedAt))")
        lines.append("#")
        lines.append("# Moves \(items.count) item(s), \(Format.bytes(total)), out of ~/Library into a")
        lines.append("# timestamped quarantine folder. Nothing is deleted. An undo script is")
        lines.append("# written into that folder to put everything back.")
        lines.append("#")
        lines.append("# Read this file before running it. Delete any line you disagree with.")
        lines.append("")
        lines.append("set -uo pipefail")
        lines.append("")
        lines.append("QUARANTINE=\"$HOME/.maclibkleener/quarantine/$(date +%Y%m%d-%H%M%S)\"")
        lines.append("UNDO=\"$QUARANTINE/undo.sh\"")
        lines.append("")

        guard !items.isEmpty else {
            lines.append("echo 'Nothing was flagged for quarantine in this scan.'")
            lines.append("exit 0")
            lines.append("")
            return lines.joined(separator: "\n")
        }

        lines.append("echo \"About to move \(items.count) item(s) (\(Format.bytes(total))) to:\"")
        lines.append("echo \"  $QUARANTINE\"")
        lines.append("echo")
        lines.append("read -r -p 'Continue? [y/N] ' reply")
        lines.append("case \"$reply\" in [yY]*) ;; *) echo 'Aborted.'; exit 1 ;; esac")
        lines.append("")
        lines.append("mkdir -p \"$QUARANTINE\"")
        lines.append("printf '#!/bin/bash\\n# Undo MacLibKleener quarantine. Run to restore everything.\\nset -uo pipefail\\n\\n' > \"$UNDO\"")
        lines.append("chmod +x \"$UNDO\"")
        lines.append("")
        lines.append("moved=0")
        lines.append("failed=0")
        lines.append("")

        // Only collapse the home prefix to $HOME when the scan was of *this*
        // machine's home. Scanning a mounted disk or backup must keep literal
        // paths, or the script would rewrite the wrong Library.
        let scannedHome = report.options.homeDirectory
        let home = scannedHome == NSHomeDirectory() ? scannedHome : "\u{0}unused"

        for item in items {
            let source = shellQuote(item.path.replacingOccurrences(of: home, with: "$HOME"))
            // Mirror the ~/Library layout inside quarantine so restores are
            // unambiguous even when two apps share a leaf name.
            let relative = item.displayPath.hasPrefix("~/Library/")
                ? String(item.displayPath.dropFirst("~/Library/".count))
                : item.name
            let destination = shellQuote("$QUARANTINE/" + relative)
            let parent = shellQuote("$QUARANTINE/" + (relative as NSString).deletingLastPathComponent)
            let originalParent = shellQuote(
                (item.path as NSString).deletingLastPathComponent
                    .replacingOccurrences(of: home, with: "$HOME")
            )

            lines.append("# \(item.tier.title) · \(item.category.display) · \(Format.bytes(item.sizeBytes)) · last activity \(Format.date(item.lastActivity))")
            for reason in item.evidence {
                lines.append("#   \(reason)")
            }
            lines.append("if [ -e \(source) ]; then")
            lines.append("  mkdir -p \(parent)")
            lines.append("  if mv \(source) \(destination); then")
            lines.append("    moved=$((moved+1))")
            // %q re-quotes each path so the undo script survives spaces.
            lines.append("    printf 'mkdir -p %q\\nmv %q %q\\n' \(originalParent) \(destination) \(source) >> \"$UNDO\"")
            lines.append("  else")
            lines.append("    echo \"FAILED: \(item.displayPath)\" >&2")
            lines.append("    failed=$((failed+1))")
            lines.append("  fi")
            lines.append("else")
            lines.append("  echo \"SKIPPED (gone): \(item.displayPath)\"")
            lines.append("fi")
            lines.append("")
        }

        lines.append("echo")
        lines.append("echo \"Moved $moved item(s); $failed failure(s).\"")
        lines.append("echo \"Quarantine: $QUARANTINE\"")
        lines.append("echo \"Undo with: $UNDO\"")
        lines.append("echo")
        lines.append("echo 'Once you are satisfied, delete the quarantine folder to reclaim the space:'")
        lines.append("echo \"  rm -rf \\\"$QUARANTINE\\\"\"")
        lines.append("")

        return lines.joined(separator: "\n")
    }

    /// Single-quote for the shell, leaving $HOME and $QUARANTINE expandable by
    /// closing and reopening the quotes around them.
    private static func shellQuote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        var quoted = "'" + escaped + "'"
        for variable in ["$HOME", "$QUARANTINE"] where quoted.contains(variable) {
            quoted = quoted.replacingOccurrences(of: variable, with: "'\"\(variable)\"'")
        }
        // A path that begins or ends with a variable leaves empty '' pairs.
        quoted = quoted.replacingOccurrences(of: "''", with: "")
        return quoted.isEmpty ? "''" : quoted
    }
}
