import Darwin
import Foundation
import LumaCore
import LumaSupport

/// Large build leftovers under `/private/tmp`. Personal temp stays on its own rule.
enum TemporaryBuildLeftoverFinder {
    struct Match: Equatable, Sendable {
        var url: URL
        var byteCount: UInt64
    }

    struct Options: Sendable {
        var minimumByteCount: UInt64
        var freshInterval: TimeInterval
        var now: Date
        var maxScanDepth: Int
        var maxDirectoriesPerTree: Int
        var isProtected: @Sendable (String) -> Bool

        init(
            minimumByteCount: UInt64 = 32 * 1024 * 1024,
            freshInterval: TimeInterval = 6 * 60 * 60,
            now: Date = .now,
            maxScanDepth: Int = 8,
            maxDirectoriesPerTree: Int = 8_000,
            isProtected: @escaping @Sendable (String) -> Bool = { isProtectedPath($0) }
        ) {
            self.minimumByteCount = minimumByteCount
            self.freshInterval = freshInterval
            self.now = now
            self.maxScanDepth = maxScanDepth
            self.maxDirectoriesPerTree = maxDirectoriesPerTree
            self.isProtected = isProtected
        }
    }

    private struct Budget {
        var remaining: Int
        mutating func allow() -> Bool {
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }

    private enum Verdict {
        case include(UInt64)
        case fresh
        case skip
    }

    private static let artifactDirectoryNames: Set<String> = [
        "node_modules", ".gradle", "pods", ".cxx", ".externalnativebuild", "deriveddata"
    ]

    private static let manifestNames: Set<String> = [
        "package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml",
        "pubspec.yaml", "podfile", "build.gradle", "build.gradle.kts",
        "settings.gradle", "settings.gradle.kts", "composer.json", "cargo.toml",
        "go.mod", "pom.xml", "package.swift", "cmakelists.txt", "gradlew"
    ]

    private static let gradleOrXcodeNames: Set<String> = [
        "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"
    ]

    private static let artifactFileExtensions: Set<String> = ["apk", "aab", "img", "qcow2", "qcow"]

    private static let neverDelete: Set<String> = [
        "/", "/private", "/tmp", "/private/tmp", "/var", "/private/var",
        "/var/folders", "/private/var/folders"
    ]

    /// `/tmp` and `/private/tmp` are the same folder. Firmlinks need `realpath`.
    static func canonicalPath(_ path: String) -> String {
        let resolved = path.withCString { pointer -> String? in
            guard let buffer = realpath(pointer, nil) else { return nil }
            defer { free(buffer) }
            return String(cString: buffer)
        }
        var result = resolved ?? (path as NSString).standardizingPath
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// System temp only. The personal temporary directory is never a root here.
    static func scanRoots() -> [URL] {
        var seen = Set<String>()
        var roots: [URL] = []

        func consider(_ raw: String) {
            let path = canonicalPath(raw)
            guard seen.insert(path).inserted else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
            guard !isProtectedPath(path) else { return }
            roots.append(URL(fileURLWithPath: path, isDirectory: true))
        }

        consider("/private/tmp")
        consider("/tmp")
        if let env = ProcessInfo.processInfo.environment["TMPDIR"], !env.isEmpty {
            consider(env)
        }
        return roots
    }

    static func matches(in roots: [URL], options: Options = .init()) throws -> [Match] {
        var found: [Match] = []
        for root in roots {
            found.append(contentsOf: try matches(in: root, options: options))
        }
        return dropNested(found)
    }

    private static func matches(in root: URL, options: Options) throws -> [Match] {
        let rootPath = canonicalPath(root.path)
        guard !options.isProtected(rootPath) else { return [] }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        guard isDirectory(rootURL) else { return [] }

        var found: [Match] = []
        for child in children(of: rootURL) {
            try Task.checkCancellation()
            found.append(contentsOf: try matches(forTopLevel: child, root: rootPath, options: options))
        }
        return found
    }

    /// A stale copy is one item. A fresh tree contributes only the stale artifacts inside it.
    private static func matches(forTopLevel url: URL, root: String, options: Options) throws -> [Match] {
        if isSymlink(url) { return [] }
        let path = canonicalPath(url.path)
        guard canOffer(path, root: root, options: options) else { return [] }
        let canonical = URL(fileURLWithPath: path, isDirectory: isDirectory(url))

        if isRegularFile(canonical) {
            guard isArtifactFile(canonical) else { return [] }
            guard case .include(let bytes) = try verdict(canonical, options: options) else { return [] }
            return [Match(url: canonical, byteCount: bytes)]
        }
        guard isDirectory(canonical) else { return [] }

        var budget = Budget(remaining: options.maxDirectoriesPerTree)
        let anchored = isArtifactDirectory(canonical, root: root)
            || containsAnchor(canonical, depth: 0, root: root, options: options, budget: &budget)
        guard anchored else { return [] }

        switch try verdict(canonical, options: options) {
        case .include(let bytes):
            return [Match(url: canonical, byteCount: bytes)]
        case .fresh where !isArtifactDirectory(canonical, root: root):
            var harvestBudget = Budget(remaining: options.maxDirectoriesPerTree)
            return try harvest(canonical, depth: 0, root: root, options: options, budget: &harvestBudget)
        default:
            return []
        }
    }

    private static func harvest(
        _ url: URL,
        depth: Int,
        root: String,
        options: Options,
        budget: inout Budget
    ) throws -> [Match] {
        guard budget.allow(), depth < options.maxScanDepth else { return [] }
        var found: [Match] = []
        for child in children(of: url) {
            try Task.checkCancellation()
            if isSymlink(child) || shouldPrune(child) { continue }
            if !isDirectory(child), !isArtifactFile(child) { continue }
            let path = canonicalPath(child.path)
            guard canOffer(path, root: root, options: options) else { continue }
            let canonical = URL(fileURLWithPath: path, isDirectory: isDirectory(child))

            if isRegularFile(canonical) {
                if isArtifactFile(canonical), case .include(let bytes) = try verdict(canonical, options: options) {
                    found.append(Match(url: canonical, byteCount: bytes))
                }
                continue
            }
            guard isDirectory(canonical) else { continue }

            if isArtifactDirectory(canonical, root: root) {
                if case .include(let bytes) = try verdict(canonical, options: options) {
                    found.append(Match(url: canonical, byteCount: bytes))
                }
                continue
            }

            if directoryHasProjectManifest(canonical) {
                switch try verdict(canonical, options: options) {
                case .include(let bytes):
                    found.append(Match(url: canonical, byteCount: bytes))
                    continue
                case .fresh:
                    found.append(contentsOf: try harvest(canonical, depth: depth + 1, root: root, options: options, budget: &budget))
                    continue
                case .skip:
                    continue
                }
            }

            found.append(contentsOf: try harvest(canonical, depth: depth + 1, root: root, options: options, budget: &budget))
        }
        return found
    }

    private static func containsAnchor(
        _ url: URL,
        depth: Int,
        root: String,
        options: Options,
        budget: inout Budget
    ) -> Bool {
        guard budget.allow() else { return false }
        if isArtifactDirectory(url, root: root) || isProjectManifest(url) { return true }
        let kids = children(of: url)
        for child in kids {
            if isSymlink(child) { continue }
            if !isDirectory(child), !isArtifactFile(child), !isProjectManifest(child) { continue }
            let path = canonicalPath(child.path)
            guard canOffer(path, root: root, options: options) else { continue }
            if isProjectManifest(child) || isArtifactFile(child) { return true }
            if isDirectory(child), isArtifactDirectory(URL(fileURLWithPath: path, isDirectory: true), root: root) {
                return true
            }
        }
        guard depth + 1 < options.maxScanDepth else { return false }
        for child in kids {
            if isSymlink(child) || shouldPrune(child) || !isDirectory(child) { continue }
            let path = canonicalPath(child.path)
            guard canOffer(path, root: root, options: options) else { continue }
            let canonical = URL(fileURLWithPath: path, isDirectory: true)
            if isArtifactDirectory(canonical, root: root) { continue }
            if containsAnchor(canonical, depth: depth + 1, root: root, options: options, budget: &budget) {
                return true
            }
        }
        return false
    }

    private static func verdict(_ url: URL, options: Options) throws -> Verdict {
        try Task.checkCancellation()
        if isSymlink(url) { return .skip }
        let cutoff = options.now.addingTimeInterval(-options.freshInterval)
        if let modified = modificationDate(of: url), modified >= cutoff {
            return .fresh
        }
        if !isDirectory(url) {
            let bytes = fileByteCount(url)
            return bytes >= options.minimumByteCount ? .include(bytes) : .skip
        }

        var total: UInt64 = 0
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            .totalFileAllocatedSizeKey, .fileSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return .skip
        }
        while let item = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try? item.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true { continue }
            if let modified = values?.contentModificationDate, modified >= cutoff {
                return .fresh
            }
            if values?.isRegularFile == true {
                let size = values?.totalFileAllocatedSize ?? values?.fileSize ?? 0
                if size > 0 { total += UInt64(size) }
            }
        }
        return total >= options.minimumByteCount ? .include(total) : .skip
    }

    /// Personal temp lives under `/var/folders`. `PathSafety` rewrites that prefix and misses it.
    private static func isProtectedPath(_ path: String) -> Bool {
        if PathSafety.isDenied(path) { return true }
        if path == "/var/folders" || path.hasPrefix("/var/folders/") { return true }
        if path == "/private/var/folders" || path.hasPrefix("/private/var/folders/") { return true }
        return false
    }

    private static func canOffer(_ path: String, root: String, options: Options) -> Bool {
        guard path != root, path.hasPrefix(root + "/") else { return false }
        guard !neverDelete.contains(path) else { return false }
        guard !options.isProtected(path) else { return false }
        return true
    }

    private static func isArtifactDirectory(_ url: URL, root: String) -> Bool {
        guard isDirectory(url) else { return false }
        let name = url.lastPathComponent.lowercased()
        if artifactDirectoryNames.contains(name) || name == "avd" || name.hasSuffix(".avd") || name.hasSuffix(".xcarchive") {
            return true
        }
        if isDerivedDataTree(url) { return true }
        guard name == "build" else { return false }
        let parts = url.pathComponents.map { $0.lowercased() }
        if parts.dropLast().contains("android") || parts.dropLast().contains("ios") {
            return true
        }
        return hasGradleOrXcodeMarkerAbove(url, root: root)
    }

    /// Adı DerivedData olmayan Xcode türev klasörü (`Index.noindex` ve önbellek).
    private static func isDerivedDataTree(_ url: URL) -> Bool {
        let names = Set(children(of: url).map { $0.lastPathComponent.lowercased() })
        guard names.contains("index.noindex") else { return false }
        return names.contains("compilationcache.noindex")
            || names.contains("modulecache.noindex")
            || names.contains("sdkstatcaches.noindex")
    }

    private static func hasGradleOrXcodeMarkerAbove(_ url: URL, root: String) -> Bool {
        var parent = url.deletingLastPathComponent()
        while true {
            let parentPath = canonicalPath(parent.path)
            if parentPath == root || !parentPath.hasPrefix(root + "/") { break }
            if directoryHasGradleOrXcodeMarker(URL(fileURLWithPath: parentPath, isDirectory: true)) {
                return true
            }
            let next = parent.deletingLastPathComponent()
            if next.path == parent.path { break }
            parent = next
        }
        return false
    }

    private static func directoryHasGradleOrXcodeMarker(_ url: URL) -> Bool {
        for child in children(of: url) {
            let name = child.lastPathComponent.lowercased()
            if gradleOrXcodeNames.contains(name) { return true }
            let ext = child.pathExtension.lowercased()
            if ext == "xcodeproj" || ext == "xcworkspace" { return true }
        }
        return false
    }

    private static func directoryHasProjectManifest(_ url: URL) -> Bool {
        children(of: url).contains(where: isProjectManifest)
    }

    private static func isProjectManifest(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if manifestNames.contains(name) { return true }
        let ext = url.pathExtension.lowercased()
        return ext == "xcodeproj" || ext == "xcworkspace"
    }

    private static func isArtifactFile(_ url: URL) -> Bool {
        artifactFileExtensions.contains(url.pathExtension.lowercased())
    }

    private static func shouldPrune(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name == ".git" || name == ".hg" || name == ".svn"
    }

    private static func dropNested(_ matches: [Match]) -> [Match] {
        let sorted = matches.sorted { $0.url.path.count < $1.url.path.count }
        var kept: [Match] = []
        for match in sorted {
            let path = match.url.path
            let nested = kept.contains { existing in
                let parent = existing.url.path
                return path == parent || path.hasPrefix(parent + "/")
            }
            if !nested { kept.append(match) }
        }
        return kept.sorted { $0.url.path < $1.url.path }
    }

    private static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
            options: []
        )) ?? []
    }

    private static func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func isDirectory(_ url: URL) -> Bool {
        if isSymlink(url) { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        if isSymlink(url) { return false }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return exists && !isDir.boolValue
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func fileByteCount(_ url: URL) -> UInt64 {
        guard let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        let size = values.totalFileAllocatedSize ?? values.fileSize ?? 0
        return size > 0 ? UInt64(size) : 0
    }
}

/// Large build leftovers in the system temp folder. Not part of the default selection.
public struct TemporaryBuildLeftoverRule: CleanupRule {
    public static let titleText = "Temporary Build Leftovers"
    public static let explanationText = "Large build leftovers in the system temporary folder, separate from your personal temp folder: copied projects, package folders, Android or iOS build output, DerivedData, archives, and emulator images. Small system files and anything changed in the last few hours are left out."

    public let id = "temporary-build-leftovers"
    public let title = TemporaryBuildLeftoverRule.titleText
    public let explanation = TemporaryBuildLeftoverRule.explanationText
    public let riskLevel: CleanupRiskLevel = .caution
    public let category = "General"
    public let isAvailable: Bool
    public let unavailableReason: String?

    private let roots: @Sendable () -> [URL]
    private let options: TemporaryBuildLeftoverFinder.Options

    public init() {
        self.init(roots: { TemporaryBuildLeftoverFinder.scanRoots() })
    }

    init(roots: @escaping @Sendable () -> [URL], options: TemporaryBuildLeftoverFinder.Options = .init()) {
        self.roots = roots
        self.options = options
        let available = !roots().isEmpty
        self.isAvailable = available
        self.unavailableReason = available ? nil : "No matching paths found on this Mac."
    }

    public func estimate() async throws -> CleanupEstimate {
        let roots = roots()
        let options = options
        let explanation = explanation
        return try await Task.detached(priority: .utility) {
            let found = try TemporaryBuildLeftoverFinder.matches(in: roots, options: options)
            let items = found.map {
                CleanupPreviewItem(path: $0.url.path, byteCount: $0.byteCount, explanation: explanation)
            }
            let total = items.reduce(UInt64(0)) { $0 + $1.byteCount }
            return CleanupEstimate(itemCount: items.count, estimatedBytes: total, items: items)
        }.value
    }

    public func execute(mode: CleanupExecutionMode) async throws -> CleanupResult {
        let started = Date()
        let estimate = try await estimate()
        guard mode != .dryRun else {
            return CleanupResult(
                ruleID: id,
                mode: .dryRun,
                estimatedBytes: estimate.estimatedBytes,
                recoveredBytes: 0,
                movedToTrash: [],
                deletedPaths: [],
                failedPaths: [],
                startedAt: started,
                finishedAt: .now
            )
        }

        var moved: [String] = []
        var deleted: [String] = []
        var failed: [String] = []
        var recovered: UInt64 = 0
        for item in estimate.items {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: item.path)
            do {
                try PathSafety.assertSafeForDeletion(item.path)
                if mode == .trash {
                    try await MainActor.run { try FileIO.moveToTrash(url) }
                    moved.append(item.path)
                } else {
                    try FileIO.removePermanently(url)
                    deleted.append(item.path)
                }
                recovered += item.byteCount
            } catch {
                failed.append(item.path)
                LumaLog.cleanup.error("Failed \(item.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return CleanupResult(
            ruleID: id,
            mode: mode,
            estimatedBytes: estimate.estimatedBytes,
            recoveredBytes: recovered,
            movedToTrash: moved,
            deletedPaths: deleted,
            failedPaths: failed,
            startedAt: started,
            finishedAt: .now
        )
    }
}
