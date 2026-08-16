import Foundation

/// How confident we are that an item can go away. Deliberately not a delete/keep
/// binary — every finding carries the evidence that produced its tier so the
/// user can overrule it.
enum Tier: String, Codable, CaseIterable {
    case likelyOrphan
    case safe
    case possibleOrphan
    case keep
    case unknown

    /// Display order in the report, most actionable first.
    var order: Int {
        switch self {
        case .likelyOrphan: return 0
        case .safe: return 1
        case .possibleOrphan: return 2
        case .keep: return 3
        case .unknown: return 4
        }
    }

    var title: String {
        switch self {
        case .likelyOrphan: return "Likely orphaned"
        case .safe: return "Regenerable"
        case .possibleOrphan: return "Possibly orphaned"
        case .keep: return "Keep"
        case .unknown: return "Unreadable"
        }
    }

    var blurb: String {
        switch self {
        case .likelyOrphan:
            return "No installed app claims these and they have not been touched in a while. Best candidates for removal."
        case .safe:
            return "Caches, logs and saved state. The owning app rebuilds these on demand, so removal costs at most a slower first launch."
        case .possibleOrphan:
            return "Attribution is uncertain — a generic name, a sandbox container, or recent activity. Review each one yourself."
        case .keep:
            return "Matched to an installed app, or protected user data. Left alone."
        case .unknown:
            return "Could not be read. Almost always macOS privacy protection rather than a real error — see the note about Full Disk Access."
        }
    }
}

enum Category: String, Codable, CaseIterable {
    case cache
    case log
    case appSupport
    case preference
    case launchAgent
    case container
    case groupContainer
    case appScripts
    case savedState
    case httpStorage
    case webKit
    case other

    var display: String {
        switch self {
        case .cache: return "Cache"
        case .log: return "Log"
        case .appSupport: return "Application Support"
        case .preference: return "Preference"
        case .launchAgent: return "Launch agent"
        case .container: return "Container"
        case .groupContainer: return "Group container"
        case .appScripts: return "Application script"
        case .savedState: return "Saved state"
        case .httpStorage: return "HTTP storage"
        case .webKit: return "WebKit data"
        case .other: return "Other"
        }
    }

    /// The app rebuilds these on its own, so removal is low-stakes even when
    /// the owner is still installed.
    var isRegenerable: Bool {
        self == .cache || self == .log || self == .savedState || self == .httpStorage
    }

    /// Sandbox data. Attribution is unreliable here and the payload is often
    /// real user documents, so these never reach the top tier.
    var isSandboxed: Bool {
        self == .container || self == .groupContainer || self == .appScripts
    }
}

struct Candidate: Codable {
    var path: String
    /// Tilde-abbreviated path, for display.
    var displayPath: String
    var name: String
    var category: Category
    var sizeBytes: Int64
    var fileCount: Int
    var lastAccess: Date?
    var lastModified: Date?
    var created: Date?
    /// Newest of the three dates above — what the staleness test uses.
    var lastActivity: Date?
    var tier: Tier
    /// Bundle identifier parsed out of the item's own name, when it has one.
    var identifier: String?
    /// Installed app we attributed this to, if any.
    var owner: String?
    var evidence: [String]
    /// False only when the item itself could not be read at all.
    var accessible: Bool
    /// True when the item was readable but something inside it was not, so the
    /// size is a lower bound. The item is still classified — one unreadable
    /// file deep in a tree is no reason to withhold judgement on the whole
    /// thing — but it never enters the quarantine script.
    var partiallyRead: Bool
    /// Whether the generated quarantine script will include this item.
    var quarantinable: Bool

    var ageDays: Int? {
        guard let lastActivity else { return nil }
        return Int(Date().timeIntervalSince(lastActivity) / 86_400)
    }
}

struct UnscannedPath: Codable {
    var displayPath: String
    var reason: String
}

struct ScanOptions: Codable {
    /// Home directory to scan. Overridable so the scanner can be pointed at a
    /// backup, another Mac's disk, or a test fixture.
    var homeDirectory: String = NSHomeDirectory()
    var staleDays: Int = 180
    var includeContainers = false
    var includeRegenerable = false
    var minSizeBytes: Int64 = 0
    var fast = false
    var outputDirectory = "reports"
    var jsonOnly = false
}

/// What file dates are worth on *this* machine.
///
/// A clean install or a Migration Assistant restore rewrites every timestamp in
/// ~/Library, so nothing predates the setup date. On such a machine an absolute
/// staleness threshold matches nothing and would silently suppress every
/// finding. We detect that up front and fall back to attribution alone.
struct AgeContext: Codable {
    /// True when some items are old enough for the staleness threshold to mean
    /// something.
    var informative: Bool
    /// Age of the oldest thing seen anywhere in the scan.
    var floorDays: Int
    var medianDays: Int

    static func infer(from candidates: [Candidate], staleDays: Int) -> AgeContext {
        let ages = candidates.compactMap(\.ageDays).sorted()
        guard !ages.isEmpty else {
            return AgeContext(informative: false, floorDays: 0, medianDays: 0)
        }
        let p95 = ages[min(ages.count - 1, Int(Double(ages.count) * 0.95))]
        return AgeContext(
            informative: p95 > staleDays,
            floorDays: ages.last ?? 0,
            medianDays: ages[ages.count / 2]
        )
    }

    /// Something newer than the floor was written by *something*, which is
    /// evidence of use even when absolute dates are meaningless.
    func isRecentlyActive(_ item: Candidate, staleDays: Int) -> Bool {
        guard let days = item.ageDays else { return false }
        return informative ? days <= staleDays : days < floorDays - 7
    }
}

struct Report: Codable {
    var generatedAt: Date
    var scanRoot: String
    var options: ScanOptions
    var ageContext: AgeContext
    var hasFullDiskAccess: Bool
    var installedAppCount: Int
    var candidates: [Candidate]
    var unscanned: [UnscannedPath]

    func totalSize(_ tier: Tier) -> Int64 {
        candidates.filter { $0.tier == tier }.reduce(0) { $0 + $1.sizeBytes }
    }

    var reclaimableSize: Int64 {
        candidates.filter { $0.tier == .likelyOrphan || $0.tier == .safe }
            .reduce(0) { $0 + $1.sizeBytes }
    }
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(value)
        var unit = 0
        while size >= 1024, unit < units.count - 1 {
            size /= 1024
            unit += 1
        }
        return unit == 0
            ? "\(Int(size)) B"
            : String(format: size >= 100 ? "%.0f %@" : "%.1f %@", size, units[unit])
    }

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: value)
    }

    /// Age phrased for mid-sentence use, where "today ago" would read wrong.
    static func ago(_ days: Int?) -> String {
        guard let days else { return "an unknown time ago" }
        return days < 1 ? "today" : "\(age(days)) ago"
    }

    static func age(_ days: Int?) -> String {
        guard let days else { return "—" }
        if days < 1 { return "today" }
        if days < 60 { return "\(days)d" }
        if days < 730 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }
}
