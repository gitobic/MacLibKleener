import Foundation

struct InstalledApp {
    var name: String
    var bundleID: String?
    var path: String
}

/// Everything we know about what is actually installed on this machine.
/// Built once, then queried per candidate.
final class Inventory {
    private(set) var apps: [InstalledApp] = []
    private(set) var bundleIDs: Set<String> = []
    /// First two components of every installed bundle id ("com.google"), so a
    /// vendor's leftovers aren't flagged while the vendor is still present.
    private(set) var vendorPrefixes: Set<String> = []
    /// Normalized app names, for items named after the app rather than its id.
    private(set) var normalizedNames: Set<String> = []
    /// Bundle ids from installer receipts — catches pkg-installed software with
    /// no .app bundle at all (drivers, VPN clients, printer software).
    private(set) var receiptIDs: Set<String> = []
    /// Labels currently known to launchd.
    private(set) var loadedAgentLabels: Set<String> = []
    /// Names of macOS system executables. Many system components write to
    /// ~/Library under their plain daemon name (sharedfilelistd,
    /// locationaccessstored) with no bundle id anywhere in sight, so matching
    /// against the OS's own binaries keeps them out of the removal tiers.
    private(set) var systemBinaryNames: Set<String> = []

    /// Volume root of the system being audited. "" for this machine; something
    /// like "/Volumes/OldMac" when scanning a mounted disk, so we compare a
    /// Library against *its own* installed apps rather than ours.
    private var root = ""
    private var home = NSHomeDirectory()
    private var isLocal = true

    private var searchPaths: [String] {
        [
            root + "/Applications",
            root + "/Applications/Utilities",
            root + "/System/Applications",
            root + "/System/Applications/Utilities",
            home + "/Applications",
            root + "/Library/PreferencePanes",
            home + "/Library/PreferencePanes",
        ]
    }

    func build(fast: Bool, home: String) {
        self.home = home
        self.isLocal = home == NSHomeDirectory()
        // A home like /Volumes/OldMac/Users/bob implies volume root /Volumes/OldMac.
        if !isLocal, let range = home.range(of: "/Users/") {
            root = String(home[home.startIndex..<range.lowerBound])
        }

        for path in searchPaths {
            collectBundles(in: path, depth: 0)
        }
        // Spotlight and launchd describe the running system only.
        if !fast, isLocal {
            collectSpotlightApps()
        }
        collectReceipts()
        if isLocal {
            collectLaunchd()
        }
        collectSystemBinaries()
        index()
    }

    // MARK: - Sources

    /// Walks a directory for .app / .prefPane bundles. Shallow by design: app
    /// bundles nested more than a couple of levels deep are almost always
    /// helpers inside another app, which we do not want counted separately.
    private func collectBundles(in directory: String, depth: Int) {
        guard depth <= 2,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: directory)
        else { return }

        for entry in entries {
            let full = directory + "/" + entry
            if entry.hasSuffix(".app") || entry.hasSuffix(".prefPane") {
                apps.append(readBundle(at: full))
            } else if !entry.hasPrefix(".") {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory),
                   isDirectory.boolValue {
                    collectBundles(in: full, depth: depth + 1)
                }
            }
        }
    }

    private func readBundle(at path: String) -> InstalledApp {
        let name = (path as NSString).lastPathComponent
            .replacingOccurrences(of: ".app", with: "")
            .replacingOccurrences(of: ".prefPane", with: "")
        let plistPath = path + "/Contents/Info.plist"
        var bundleID: String?
        if let data = FileManager.default.contents(atPath: plistPath),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
           let dict = plist as? [String: Any] {
            bundleID = dict["CFBundleIdentifier"] as? String
        }
        return InstalledApp(name: name, bundleID: bundleID, path: path)
    }

    /// Catches apps living outside the standard directories.
    private func collectSpotlightApps() {
        let output = Shell.run(
            "/usr/bin/mdfind",
            ["kMDItemContentType == 'com.apple.application-bundle'"],
            timeout: 20
        )
        let known = Set(apps.map(\.path))
        for line in output.split(separator: "\n") {
            let path = String(line)
            // Skip bundles nested inside other bundles or system frameworks.
            guard path.hasSuffix(".app"), !known.contains(path),
                  !path.contains(".app/"), !path.hasPrefix("/System/Library"),
                  !path.contains("/Library/Frameworks/")
            else { continue }
            apps.append(readBundle(at: path))
        }
    }

    private func collectReceipts() {
        let directory = root + "/var/db/receipts"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory)
        else { return }
        for entry in entries where entry.hasSuffix(".plist") {
            receiptIDs.insert(String(entry.dropLast(6)).lowercased())
        }
    }

    private func collectLaunchd() {
        let output = Shell.run("/bin/launchctl", ["list"], timeout: 10)
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: "\t")
            if let label = columns.last {
                loadedAgentLabels.insert(String(label).lowercased())
            }
        }
    }

    private func collectSystemBinaries() {
        let directories = [
            "/usr/libexec", "/usr/sbin", "/usr/bin",
            "/System/Library/CoreServices",
            "/System/Library/LaunchDaemons", "/System/Library/LaunchAgents",
        ].map { root + $0 }
        for directory in directories {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory)
            else { continue }
            for entry in entries {
                var name = entry
                for suffix in [".plist", ".app", ".bundle"] where name.hasSuffix(suffix) {
                    name = String(name.dropLast(suffix.count))
                }
                systemBinaryNames.insert(name.lowercased())
            }
        }
    }

    private func index() {
        for app in apps {
            if let id = app.bundleID?.lowercased(), !id.isEmpty {
                bundleIDs.insert(id)
                let parts = id.split(separator: ".")
                if parts.count >= 2 {
                    vendorPrefixes.insert(parts[0...1].joined(separator: "."))
                }
            }
            normalizedNames.insert(Matching.normalize(app.name))
        }
        for id in receiptIDs {
            let parts = id.split(separator: ".")
            if parts.count >= 2 {
                vendorPrefixes.insert(parts[0...1].joined(separator: "."))
            }
        }
    }

    // MARK: - Queries

    func app(forBundleID id: String) -> InstalledApp? {
        apps.first { $0.bundleID?.lowercased() == id.lowercased() }
    }

    func app(forNormalizedName name: String) -> InstalledApp? {
        apps.first { Matching.normalize($0.name) == name }
    }

    /// Looser name match, used only as corroborating evidence: an installed app
    /// whose name contains (or is contained by) the candidate's name.
    func appLooselyMatching(_ normalized: String) -> InstalledApp? {
        guard normalized.count >= 5 else { return nil }
        return apps.first {
            let appName = Matching.normalize($0.name)
            guard appName.count >= 5 else { return false }
            return appName.contains(normalized) || normalized.contains(appName)
        }
    }
}

enum Shell {
    /// Runs a command, returning stdout. Returns "" on any failure or timeout —
    /// every caller treats shelling out as best-effort corroboration.
    static func run(_ launchPath: String, _ arguments: [String], timeout: TimeInterval) -> String {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else { return "" }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return ""
        }

        // Read concurrently with the wait so a large stdout cannot fill the pipe
        // buffer and deadlock the child.
        var data = Data()
        let lock = NSLock()
        let reader = Thread {
            let chunk = pipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            data = chunk
            lock.unlock()
        }
        reader.start()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            process.terminate()
            return ""
        }
        while reader.isExecuting, Date() < deadline.addingTimeInterval(2) {
            usleep(20_000)
        }

        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
