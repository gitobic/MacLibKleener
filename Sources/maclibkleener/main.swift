import Foundation

let usage = """
MacLibKleener — find stale, orphaned and regenerable data in ~/Library.

USAGE
  maclibkleener [options]

The scanner never deletes or moves anything. It writes a report you browse and a
quarantine script you review and run yourself.

OPTIONS
  --home <dir>           Home directory to scan (default: your own). Point this at
                         a mounted disk or backup to audit another Mac's Library,
                         e.g. --home /Volumes/OldMac/Users/you
  --out <dir>            Where to write the report (default: reports)
  --stale-days <n>       Days without activity before an unattributed item counts
                         as stale (default: 180)
  --min-size <mb>        Omit items smaller than this from the report (default: 0)
  --include-containers   Let sandbox containers into the quarantine script. Off by
                         default: attribution there is unreliable and they often
                         hold real documents.
  --include-regenerable  Also quarantine caches, logs and saved state. Off by
                         default so the script stays focused on orphans.
  --fast                 Skip the Spotlight sweep for apps outside /Applications.
                         Faster, slightly weaker attribution.
  --json-only            Write report.json only, no HTML and no script.
  -h, --help             This message.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(1)
}

// MARK: - Arguments

var options = ScanOptions()
var arguments = Array(CommandLine.arguments.dropFirst())
var index = 0

func value(for flag: String) -> String {
    index += 1
    guard index < arguments.count else { fail("\(flag) needs a value") }
    return arguments[index]
}

while index < arguments.count {
    switch arguments[index] {
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--home":
        let raw = (value(for: "--home") as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: raw + "/Library", isDirectory: &isDirectory),
              isDirectory.boolValue
        else { fail("--home must point at a home directory containing a Library folder (got \(raw))") }
        options.homeDirectory = raw
    case "--out":
        options.outputDirectory = value(for: "--out")
    case "--stale-days":
        let raw = value(for: "--stale-days")
        guard let days = Int(raw), days >= 0 else { fail("--stale-days must be a non-negative integer") }
        options.staleDays = days
    case "--min-size":
        let raw = value(for: "--min-size")
        guard let megabytes = Double(raw), megabytes >= 0 else { fail("--min-size must be a non-negative number of MB") }
        options.minSizeBytes = Int64(megabytes * 1024 * 1024)
    case "--include-containers":
        options.includeContainers = true
    case "--include-regenerable":
        options.includeRegenerable = true
    case "--fast":
        options.fast = true
    case "--json-only":
        options.jsonOnly = true
    default:
        fail("unknown option \(arguments[index]) — try --help")
    }
    index += 1
}

// MARK: - Run

let start = Date()
let hasFDA = Scanner.hasFullDiskAccess(home: options.homeDirectory)
let scanningOtherMachine = options.homeDirectory != NSHomeDirectory()

FileHandle.standardError.write(Data("Building inventory of installed apps…\n".utf8))
let inventory = Inventory()
inventory.build(fast: options.fast, home: options.homeDirectory)

FileHandle.standardError.write(Data("Scanning ~/Library (sizing every candidate, this is the slow part)…\n".utf8))
let scanner = Scanner(options: options)
var (candidates, unscanned) = scanner.scan()

// Decide what file dates are worth here before judging anything by them.
let ageContext = AgeContext.infer(from: candidates, staleDays: options.staleDays)
let teamIDOwners = Classifier.inferTeamIDOwners(candidates: candidates, inventory: inventory)
let classifier = Classifier(
    inventory: inventory,
    options: options,
    ageContext: ageContext,
    teamIDOwners: teamIDOwners
)
for position in candidates.indices {
    classifier.classify(&candidates[position])
}

if options.minSizeBytes > 0 {
    candidates = candidates.filter { $0.sizeBytes >= options.minSizeBytes || $0.tier == .likelyOrphan }
}
candidates.sort { $0.sizeBytes > $1.sizeBytes }

let report = Report(
    generatedAt: Date(),
    scanRoot: scanningOtherMachine ? options.homeDirectory + "/Library" : "~/Library",
    options: options,
    ageContext: ageContext,
    hasFullDiskAccess: hasFDA,
    installedAppCount: inventory.apps.count,
    candidates: candidates,
    unscanned: unscanned
)

// MARK: - Output

let outputURL = URL(fileURLWithPath: options.outputDirectory)
try? FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
encoder.dateEncodingStrategy = .iso8601

guard let jsonData = try? encoder.encode(report),
      let json = String(data: jsonData, encoding: .utf8)
else { fail("could not encode the report as JSON") }

let jsonURL = outputURL.appendingPathComponent("report.json")
do {
    try json.write(to: jsonURL, atomically: true, encoding: .utf8)
} catch {
    fail("could not write \(jsonURL.path): \(error.localizedDescription)")
}

var written = [jsonURL.path]

if !options.jsonOnly {
    let htmlURL = outputURL.appendingPathComponent("report.html")
    let scriptURL = outputURL.appendingPathComponent("quarantine.sh")
    do {
        try HTMLReport.render(report, json: json).write(to: htmlURL, atomically: true, encoding: .utf8)
        try Quarantine.script(for: report).write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    } catch {
        fail("could not write the report: \(error.localizedDescription)")
    }
    written.append(htmlURL.path)
    written.append(scriptURL.path)
}

// MARK: - Summary

func line(_ tier: Tier) -> String {
    let group = report.candidates.filter { $0.tier == tier }
    let size = group.reduce(0) { $0 + $1.sizeBytes }
    return "  \(tier.title.padding(toLength: 18, withPad: " ", startingAt: 0)) \(String(format: "%5d", group.count)) items   \(Format.bytes(size))"
}

let quarantined = report.candidates.filter(\.quarantinable)
let elapsed = String(format: "%.1fs", Date().timeIntervalSince(start))

print("")
print("MacLibKleener — \(report.candidates.count) items under ~/Library in \(elapsed)")
print("")
for tier in Tier.allCases.sorted(by: { $0.order < $1.order }) {
    print(line(tier))
}
print("")
print("  Reclaimable (likely orphaned + regenerable): \(Format.bytes(report.reclaimableSize))")
print("  Quarantine script covers \(quarantined.count) item(s), \(Format.bytes(quarantined.reduce(0) { $0 + $1.sizeBytes }))")
if !ageContext.informative {
    print("")
    print("  ! Nothing under ~/Library is older than \(Format.age(ageContext.floorDays)) — this system was")
    print("    installed or migrated then, which rewrote every timestamp. File dates carry no")
    print("    signal here, so these findings rest on app attribution alone.")
}

let unreadable = report.candidates.filter { $0.tier == .unknown }.count
if !hasFDA, unreadable > 0 || !report.unscanned.isEmpty {
    print("")
    print("  ! No Full Disk Access: \(unreadable) item(s) and \(report.unscanned.count) directory(ies) were hidden")
    print("    by macOS and could not be judged. System Settings → Privacy & Security →")
    print("    Full Disk Access, add your terminal, then rerun.")
}
print("")
print("Wrote:")
for path in written { print("  \(path)") }
print("")
print("Nothing has been moved. Review the report, then edit the ITEMS list at the top of")
print("quarantine.sh — one line per item, delete or comment out anything you want to keep.")
print("Preview with:  \(outputURL.appendingPathComponent("quarantine.sh").path) --dry-run")
print("")
