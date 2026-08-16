import Foundation

/// One directory under ~/Library and how to break it into candidates.
struct ScanRoot {
    enum Mode {
        /// Each child entry is one candidate.
        case children
        /// Each file with this extension is one candidate.
        case files(ext: String)
    }

    var relative: String
    var category: Category
    var mode: Mode
}

final class Scanner {
    private let home: String
    private let options: ScanOptions
    private var unscanned: [UnscannedPath] = []

    private var libraryRoot: String { home + "/Library" }

    static let roots: [ScanRoot] = [
        ScanRoot(relative: "Caches", category: .cache, mode: .children),
        ScanRoot(relative: "Logs", category: .log, mode: .children),
        ScanRoot(relative: "Application Support", category: .appSupport, mode: .children),
        ScanRoot(relative: "Preferences", category: .preference, mode: .files(ext: "plist")),
        ScanRoot(relative: "Preferences/ByHost", category: .preference, mode: .files(ext: "plist")),
        ScanRoot(relative: "LaunchAgents", category: .launchAgent, mode: .files(ext: "plist")),
        ScanRoot(relative: "Containers", category: .container, mode: .children),
        ScanRoot(relative: "Group Containers", category: .groupContainer, mode: .children),
        ScanRoot(relative: "Application Scripts", category: .appScripts, mode: .children),
        ScanRoot(relative: "Saved Application State", category: .savedState, mode: .children),
        ScanRoot(relative: "HTTPStorages", category: .httpStorage, mode: .children),
        ScanRoot(relative: "WebKit", category: .webKit, mode: .children),
        ScanRoot(relative: "Internet Plug-Ins", category: .other, mode: .children),
        ScanRoot(relative: "Services", category: .other, mode: .children),
        ScanRoot(relative: "QuickLook", category: .other, mode: .children),
        ScanRoot(relative: "Screen Savers", category: .other, mode: .children),
        ScanRoot(relative: "Widgets", category: .other, mode: .children),
    ]

    init(options: ScanOptions) {
        self.options = options
        self.home = options.homeDirectory
    }

    /// Probing a TCC-protected path tells us up front whether this run can see
    /// all of ~/Library or only part of it.
    static func hasFullDiskAccess(home: String) -> Bool {
        let probe = home + "/Library/Mail"
        guard FileManager.default.fileExists(atPath: probe) else {
            // No Mail directory at all — fall back to another protected path.
            return (try? FileManager.default.contentsOfDirectory(atPath: home + "/Library/Safari")) != nil
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: probe)) != nil
    }

    func scan() -> (candidates: [Candidate], unscanned: [UnscannedPath]) {
        var shells: [Candidate] = []

        for root in Scanner.roots {
            let directory = libraryRoot + "/" + root.relative
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else { continue }

            let entries: [String]
            do {
                entries = try FileManager.default.contentsOfDirectory(atPath: directory)
            } catch {
                unscanned.append(UnscannedPath(
                    displayPath: abbreviate(directory),
                    reason: "Permission denied — grant Full Disk Access to scan this directory"
                ))
                continue
            }

            for entry in entries where !entry.hasPrefix(".") {
                let full = directory + "/" + entry
                switch root.mode {
                case .children:
                    shells.append(makeShell(path: full, name: entry, category: root.category))
                case .files(let ext):
                    guard entry.hasSuffix("." + ext) else { continue }
                    shells.append(makeShell(path: full, name: entry, category: root.category))
                }
            }
        }

        measure(&shells)
        return (shells, unscanned)
    }

    // MARK: - Sizing

    /// Sizes dominate the runtime, so they run across all cores. Everything
    /// each worker touches is confined to its own element.
    private func measure(_ candidates: inout [Candidate]) {
        let count = candidates.count
        guard count > 0 else { return }

        var results = [Measurement?](repeating: nil, count: count)
        let lock = NSLock()
        let snapshot = candidates.map(\.path)

        DispatchQueue.concurrentPerform(iterations: count) { index in
            let measurement = Scanner.measure(path: snapshot[index])
            lock.lock()
            results[index] = measurement
            lock.unlock()
        }

        for index in 0..<count {
            guard let measurement = results[index] else { continue }
            candidates[index].sizeBytes = measurement.size
            candidates[index].fileCount = measurement.files
            candidates[index].lastAccess = measurement.access
            candidates[index].lastModified = measurement.modified
            candidates[index].created = measurement.created
            candidates[index].lastActivity = [measurement.access, measurement.modified, measurement.created]
                .compactMap { $0 }
                .max()
            candidates[index].accessible = measurement.accessible
            candidates[index].partiallyRead = measurement.accessible && !measurement.complete
        }
    }

    struct Measurement {
        var size: Int64 = 0
        var files: Int = 0
        var access: Date?
        var modified: Date?
        var created: Date?
        /// The item itself could be opened.
        var accessible = true
        /// Every descendant could be read too.
        var complete = true
    }

    /// Recursive size plus the newest timestamp anywhere inside. Directory
    /// mtimes alone lie — a folder can look ancient while its contents were
    /// written yesterday — so the walk takes the max over everything it sees.
    static func measure(path: String) -> Measurement {
        var result = Measurement()
        let manager = FileManager.default
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey,
            .contentAccessDateKey, .contentModificationDateKey, .creationDateKey,
        ]

        func absorb(_ values: URLResourceValues) {
            if let access = values.contentAccessDate {
                result.access = max(result.access ?? access, access)
            }
            if let modified = values.contentModificationDate {
                result.modified = max(result.modified ?? modified, modified)
            }
            if let created = values.creationDate {
                result.created = max(result.created ?? created, created)
            }
        }

        guard let top = try? url.resourceValues(forKeys: Set(keys)) else {
            result.accessible = false
            return result
        }
        absorb(top)

        if top.isDirectory != true {
            result.size = Int64(top.totalFileAllocatedSize ?? top.fileAllocatedSize ?? 0)
            result.files = 1
            return result
        }

        guard let enumerator = manager.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in
                result.complete = false
                return true  // keep going; partial sizes beat no sizes
            }
        ) else {
            result.accessible = false
            return result
        }

        for case let child as URL in enumerator {
            guard let values = try? child.resourceValues(forKeys: Set(keys)) else {
                result.complete = false
                continue
            }
            absorb(values)
            if values.isDirectory != true {
                result.size += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
                result.files += 1
            }
        }

        return result
    }

    // MARK: - Helpers

    private func makeShell(path: String, name: String, category: Category) -> Candidate {
        Candidate(
            path: path,
            displayPath: abbreviate(path),
            name: name,
            category: category,
            sizeBytes: 0,
            fileCount: 0,
            tier: .unknown,
            evidence: [],
            accessible: true,
            partiallyRead: false,
            quarantinable: false
        )
    }

    private func abbreviate(_ path: String) -> String {
        path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
