import Foundation

enum Matching {
    static func normalize(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Reverse-DNS names are the strong signal; anything else we treat as a
    /// plain app or vendor name.
    static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".")
        return parts.count >= 3 && !name.contains(" ") && !name.hasPrefix(".")
    }

    static func vendorPrefix(of bundleID: String) -> String? {
        let parts = bundleID.lowercased().split(separator: ".")
        guard parts.count >= 2 else { return nil }
        return parts[0...1].joined(separator: ".")
    }

    /// Splits a leading 10-character Apple developer team id ("UBF8T346G9.…")
    /// off a container name. Team ids are uppercase alphanumeric and always
    /// contain at least one digit, which keeps this off names like
    /// "Powerpoint.something".
    static func splitTeamID(_ name: String) -> (teamID: String?, rest: String) {
        let head = name.prefix(while: { $0 != "." })
        guard head.count == 10,
              head.allSatisfy({ ($0.isUppercase && $0.isLetter) || $0.isNumber }),
              head.contains(where: \.isNumber),
              name.count > 11
        else { return (nil, name) }
        return (String(head), String(name.dropFirst(11)))
    }

    /// Database sidecars and store files. These belong to whatever process
    /// created them and say nothing about an app being gone.
    static func isDataSidecar(_ name: String) -> Bool {
        let lowered = name.lowercased()
        for suffix in ["-wal", "-shm", "-journal", ".store", ".sqlite", ".db", ".sqlite3", ".data"]
        where lowered.hasSuffix(suffix) {
            return true
        }
        return false
    }

    /// Names too common to attribute to any one vendor. Seeing one of these is
    /// a reason to demand review, not to recommend deletion.
    static let ambiguousNames: Set<String> = [
        "temp", "tmp", "cache", "caches", "data", "logs", "log", "media",
        "updates", "update", "crashreporter", "installer", "backup", "backups",
        "downloads", "screenshots", "fonts", "icons", "images", "audio",
        "video", "python", "node", "java", "go", "rust", "git", "ssh",
        "default", "defaults", "user", "users", "shared", "common", "misc",
    ]
}

/// Paths that must never be recommended for removal regardless of how stale
/// they look: live user data, credentials, and sync state.
enum Protected {
    static let fragments = [
        "/Keychains", "/Mail", "/Messages", "/Safari", "/Cookies",
        "/Mobile Documents", "/CloudStorage", "/Sync", "/SyncedPreferences",
        "/Accounts", "/AddressBook", "/Calendars", "/Reminders", "/Notes",
        "/Photos", "/PhotoBooth", "/IdentityServices", "/Suggestions",
        "/Application Support/com.apple.sharedfilelist", "/Autosave Information",
        "/Application Support/MobileSync", "/Passes", "/Trial",
        "/Application Support/CrashReporter", "/Assistant", "/Biome",
    ]

    static func covers(_ path: String) -> Bool {
        fragments.contains { path.contains($0) }
    }
}

struct Classifier {
    let inventory: Inventory
    let options: ScanOptions
    let ageContext: AgeContext
    /// Team id -> the installed vendor it belongs to, learned from whichever of
    /// that vendor's containers did resolve. Built once per scan.
    let teamIDOwners: [String: String]

    /// Learns which developer team ids belong to still-installed vendors, by
    /// resolving the container names that *can* be attributed and generalising
    /// to their siblings.
    static func inferTeamIDOwners(candidates: [Candidate], inventory: Inventory) -> [String: String] {
        var votes: [String: [String: Int]] = [:]

        for item in candidates where item.category.isSandboxed {
            var name = item.name
            if name.hasPrefix("group.") { name = String(name.dropFirst("group.".count)) }
            let (teamID, rest) = Matching.splitTeamID(name)
            guard let teamID else { continue }

            var body = rest
            if body.hasPrefix("group.") { body = String(body.dropFirst("group.".count)) }
            guard let owner = resolve(body, inventory: inventory) else { continue }
            votes[teamID, default: [:]][owner, default: 0] += 1
        }

        return votes.compactMapValues { $0.max { $0.value < $1.value }?.key }
    }

    /// Attribution used only for learning team ids: strict matches, no fuzzy
    /// name overlap, so one loose guess cannot mislabel a whole team id.
    private static func resolve(_ name: String, inventory: Inventory) -> String? {
        let lowered = name.lowercased()
        if let app = inventory.app(forBundleID: lowered) { return app.name }
        if inventory.receiptIDs.contains(lowered) { return name }
        if let vendor = Matching.vendorPrefix(of: lowered),
           inventory.vendorPrefixes.contains(vendor) {
            return vendor
        }
        if let app = inventory.app(forNormalizedName: Matching.normalize(name)) { return app.name }
        return nil
    }

    func classify(_ item: inout Candidate) {
        classifyCore(&item)

        // A tree we could not fully read still gets a verdict — the top-level
        // name is usually enough to attribute it — but its size is a floor and
        // we will not move something we could not fully inspect.
        if item.partiallyRead {
            item.evidence.append("Some contents could not be read, so the size is a lower bound; excluded from the quarantine script")
            item.quarantinable = false
        }
    }

    private func classifyCore(_ item: inout Candidate) {
        var evidence: [String] = []
        let (bare, teamID) = strippedName(item.name, category: item.category)
        let normalized = Matching.normalize(bare)
        let isBundleID = Matching.looksLikeBundleID(bare)
        if isBundleID { item.identifier = bare }

        // 1. Protected user data outranks every other signal.
        if Protected.covers(item.path) {
            item.tier = .keep
            item.evidence = ["Protected: live user data or credentials, never recommended for removal"]
            item.quarantinable = false
            return
        }

        // 2. Unreadable items can't be judged at all.
        if !item.accessible {
            item.tier = .unknown
            item.evidence = ["Could not be read — macOS privacy protection, or the item vanished mid-scan"]
            item.quarantinable = false
            return
        }

        // 3. Apple's own components. Their caches are still fair game.
        if isBundleID, bare.lowercased().hasPrefix("com.apple.") {
            evidence.append("Apple system component")
            item.owner = "macOS"
            item.tier = item.category.isRegenerable ? .safe : .keep
            item.evidence = evidence + regenerableNote(item.category)
            item.quarantinable = quarantinable(item)
            return
        }

        // 4. Components of macOS itself, named after their daemon rather than a
        // bundle id. These never carry a reverse-DNS name to match on.
        if inventory.systemBinaryNames.contains(bare.lowercased()) {
            evidence.append("Matches the macOS system executable \"\(bare)\" — written by the OS, not by an app")
            item.owner = "macOS"
            item.tier = item.category.isRegenerable ? .safe : .keep
            item.evidence = evidence + regenerableNote(item.category)
            item.quarantinable = quarantinable(item)
            return
        }

        // 5. Launch agents get a direct test: does the thing they launch exist?
        if item.category == .launchAgent {
            classifyLaunchAgent(&item, evidence: &evidence)
            return
        }

        // 6. Attribution against what's installed.
        let match = attribute(
            bare: bare,
            normalized: normalized,
            isBundleID: isBundleID,
            teamID: teamID,
            into: &evidence
        )

        if let match {
            item.owner = match
            item.tier = item.category.isRegenerable ? .safe : .keep
            item.evidence = evidence + regenerableNote(item.category)
            item.quarantinable = quarantinable(item)
            return
        }

        evidence.append("No installed app, receipt or vendor matches \"\(bare)\"")

        // 7. Nothing claims it. Failing to match is *not* by itself evidence of
        // an orphan — plenty of legitimate things (system stores, sqlite
        // sidecars, daemon folders) carry names nothing can be matched against.
        // Reaching the top tier requires positive identity: a reverse-DNS name
        // that points at a specific vendor which is demonstrably absent.
        if item.category.isRegenerable {
            item.tier = .safe
            evidence.append(contentsOf: regenerableNote(item.category))
            item.evidence = evidence
            item.quarantinable = quarantinable(item)
            return
        }

        let active = ageContext.isRecentlyActive(item, staleDays: options.staleDays)
        let generic = Matching.ambiguousNames.contains(normalized) || normalized.count < 4
        let sidecar = Matching.isDataSidecar(bare)

        if isBundleID, !generic, !sidecar, !active, !item.category.isSandboxed {
            item.tier = .likelyOrphan
            evidence.append("\"\(bare)\" names a specific vendor, and no trace of that vendor remains on this system")
            evidence.append(ageContext.informative
                ? "Last activity \(Format.ago(item.ageDays)), past the \(options.staleDays)-day staleness threshold"
                : "Untouched since the system-install floor (\(Format.ago(ageContext.floorDays)))")
        } else {
            item.tier = .possibleOrphan
            if active {
                evidence.append(ageContext.informative
                    ? "Touched \(Format.ago(item.ageDays)) — recent activity despite no matching app"
                    : "Written \(Format.ago(item.ageDays)), more recently than the \(Format.age(ageContext.floorDays)) system-install floor — something is still updating it")
            }
            if sidecar {
                evidence.append("Database or sidecar file (sqlite WAL/journal/store) — belongs to whatever process created it")
            }
            if generic {
                evidence.append("Name is too generic to attribute to a single app")
            }
            if item.category.isSandboxed {
                evidence.append("Sandbox container — attribution is unreliable and it may hold real documents")
            }
            if !isBundleID, !generic, !sidecar {
                evidence.append("Name does not identify a vendor, so absence of a match proves nothing — review before removing")
            }
        }

        item.evidence = evidence
        item.quarantinable = quarantinable(item)
    }

    // MARK: - Attribution

    /// Returns the name of the installed thing that claims this item, if any.
    private func attribute(
        bare: String,
        normalized: String,
        isBundleID: Bool,
        teamID: String?,
        into evidence: inout [String]
    ) -> String? {
        // A developer's team id is shared across all of their containers. If
        // any sibling container resolved to an installed app, the vendor is
        // present and this one belongs to them too — which is the only way to
        // attribute names like "UBF8T346G9.Office" that match no app name.
        if let teamID, let owner = teamIDOwners[teamID] {
            evidence.append("Developer team id \(teamID) belongs to \(owner), which is still installed — inferred from its other containers")
            return owner
        }

        if isBundleID {
            let lowered = bare.lowercased()
            if let app = inventory.app(forBundleID: lowered) {
                evidence.append("Bundle id matches installed app \(app.name) (\(app.path))")
                return app.name
            }
            if inventory.receiptIDs.contains(lowered) {
                evidence.append("Installer receipt present in /var/db/receipts")
                return bare
            }
            if let vendor = Matching.vendorPrefix(of: lowered),
               inventory.vendorPrefixes.contains(vendor) {
                evidence.append("Vendor \"\(vendor)\" is still present on this system via another app or package")
                return vendor
            }
            // A bundle-id-shaped folder whose last component names an app.
            if let last = bare.split(separator: ".").last {
                let leaf = Matching.normalize(String(last))
                if let app = inventory.app(forNormalizedName: leaf) {
                    evidence.append("Trailing component matches installed app \(app.name)")
                    return app.name
                }
            }
            return nil
        }

        if let app = inventory.app(forNormalizedName: normalized) {
            evidence.append("Name matches installed app \(app.name) (\(app.path))")
            return app.name
        }
        if let app = inventory.appLooselyMatching(normalized) {
            evidence.append("Name overlaps installed app \(app.name) — partial match only")
            return app.name
        }
        if inventory.vendorPrefixes.contains(where: { $0.split(separator: ".").last.map(String.init).map(Matching.normalize) == normalized }) {
            evidence.append("Matches a vendor that is still present on this system")
            return normalized
        }
        return nil
    }

    private func classifyLaunchAgent(_ item: inout Candidate, evidence: inout [String]) {
        let agent = LaunchAgent(path: item.path)
        item.identifier = agent.label

        if let label = agent.label {
            if inventory.loadedAgentLabels.contains(label.lowercased()) {
                evidence.append("Currently loaded in launchd as \(label)")
                item.tier = .keep
                item.evidence = evidence
                item.quarantinable = false
                return
            }
            evidence.append("Label \(label) is not loaded in launchd")
        }

        if let program = agent.programPath {
            if FileManager.default.fileExists(atPath: program) {
                evidence.append("Launches \(program), which exists")
                item.tier = .possibleOrphan
                evidence.append("Program is present but the agent is not loaded — disabled rather than orphaned")
            } else {
                evidence.append("Launches \(program), which no longer exists")
                item.tier = .likelyOrphan
            }
        } else {
            evidence.append("Could not read a program path from the plist")
            item.tier = .possibleOrphan
        }

        if let label = agent.label, label.lowercased().hasPrefix("com.apple.") {
            item.tier = .keep
            evidence.append("Apple system agent")
        }

        item.evidence = evidence
        item.quarantinable = quarantinable(item)
    }

    // MARK: - Helpers

    private func regenerableNote(_ category: Category) -> [String] {
        guard category.isRegenerable else { return [] }
        return ["\(category.display) data is rebuilt automatically by the owning app"]
    }

    /// Returns the name with wrappers peeled off, plus the developer team id if
    /// the name carried one.
    private func strippedName(_ name: String, category: Category) -> (bare: String, teamID: String?) {
        var bare = name
        for suffix in [".plist", ".savedState", ".binarycookies", ".sfl3", ".sfl2"] {
            if bare.hasSuffix(suffix) { bare = String(bare.dropLast(suffix.count)) }
        }

        // Sandbox groups are named "group.com.vendor.app" or prefixed with the
        // developer's 10-character team id ("UBF8T346G9.Office"). Both hide the
        // vendor from every match we do, so peel them off first.
        guard category.isSandboxed else { return (bare, nil) }

        if bare.hasPrefix("group.") {
            bare = String(bare.dropFirst("group.".count))
        }
        let (teamID, rest) = Matching.splitTeamID(bare)
        bare = rest
        if bare.hasPrefix("group.") {
            bare = String(bare.dropFirst("group.".count))
        }
        return (bare, teamID)
    }

    private func quarantinable(_ item: Candidate) -> Bool {
        guard item.accessible, !Protected.covers(item.path) else { return false }
        if item.category.isSandboxed, !options.includeContainers { return false }
        switch item.tier {
        case .likelyOrphan: return true
        case .safe: return options.includeRegenerable
        default: return false
        }
    }
}

/// Minimal reader for the fields of a LaunchAgent plist we actually judge on.
struct LaunchAgent {
    var label: String?
    var programPath: String?

    init(path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = plist as? [String: Any]
        else { return }

        label = dict["Label"] as? String
        if let program = dict["Program"] as? String {
            programPath = program
        } else if let arguments = dict["ProgramArguments"] as? [String], let first = arguments.first {
            programPath = first
        } else if let bundle = dict["BundleProgram"] as? String {
            programPath = bundle
        }
    }
}
