import Darwin
import Foundation
import LumaCore
import LumaSupport

/// Large leftovers in an app container's own temporary folder. Account data stays.
enum AppContainerTemporaryFileFinder {
    struct Match: Equatable, Sendable {
        var url: URL
        var byteCount: UInt64
    }

    struct Options: Sendable {
        var minimumByteCount: UInt64
        var freshInterval: TimeInterval
        var now: Date

        init(
            minimumByteCount: UInt64 = 32 * 1024 * 1024,
            freshInterval: TimeInterval = 6 * 60 * 60,
            now: Date = .now
        ) {
            self.minimumByteCount = minimumByteCount
            self.freshInterval = freshInterval
            self.now = now
        }
    }

    /// `~/Library/Containers`. Missing folder yields no matches.
    static func containersRoot() -> URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Containers", isDirectory: true)
    }

    static func matches(in containersRoot: URL, options: Options = .init()) throws -> [Match] {
        guard isDirectory(containersRoot), !PathSafety.isDenied(containersRoot.path) else { return [] }
        var found: [Match] = []
        for container in children(of: containersRoot) {
            try Task.checkCancellation()
            guard isDirectory(container), !isSymlink(container) else { continue }
            let tmp = container
                .appendingPathComponent("Data", isDirectory: true)
                .appendingPathComponent("tmp", isDirectory: true)
            guard isDirectory(tmp), !isSymlink(tmp), !PathSafety.isDenied(tmp.path) else { continue }
            let tmpPath = canonical(tmp.path)
            for child in children(of: tmp) {
                try Task.checkCancellation()
                if isSymlink(child) { continue }
                let path = canonical(child.path)
                guard path.hasPrefix(tmpPath + "/") else { continue }
                guard !PathSafety.isDenied(path) else { continue }
                guard let bytes = try byteCountIfStale(child, options: options) else { continue }
                found.append(Match(url: URL(fileURLWithPath: path, isDirectory: isDirectory(child)), byteCount: bytes))
            }
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    /// `nil` when the item is fresh, small, or not a file or directory.
    private static func byteCountIfStale(_ url: URL, options: Options) throws -> UInt64? {
        try Task.checkCancellation()
        let cutoff = options.now.addingTimeInterval(-options.freshInterval)
        if let modified = modificationDate(of: url), modified >= cutoff { return nil }
        if isRegularFile(url) {
            let bytes = fileByteCount(url)
            return bytes >= options.minimumByteCount ? bytes : nil
        }
        guard isDirectory(url) else { return nil }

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
        ) else { return nil }
        while let item = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try? item.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true { continue }
            if let modified = values?.contentModificationDate, modified >= cutoff { return nil }
            if values?.isRegularFile == true {
                let size = values?.totalFileAllocatedSize ?? values?.fileSize ?? 0
                if size > 0 { total += UInt64(size) }
            }
        }
        return total >= options.minimumByteCount ? total : nil
    }

    private static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
            options: []
        )) ?? []
    }

    private static func canonical(_ path: String) -> String {
        let resolved = path.withCString { pointer -> String? in
            guard let buffer = realpath(pointer, nil) else { return nil }
            defer { free(buffer) }
            return String(cString: buffer)
        }
        return resolved ?? (path as NSString).standardizingPath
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

/// Large temp leftovers inside app containers. Account data is not included. Not selected by default.
public struct AppContainerTemporaryFileRule: CleanupRule {
    public static let titleText = "App Temporary Files"
    public static let explanationText = "Large temporary files left inside an app, such as leftover browser data. Account data, documents, and anything changed in the last few hours stay."

    public let id = "app-container-temp"
    public let title = AppContainerTemporaryFileRule.titleText
    public let explanation = AppContainerTemporaryFileRule.explanationText
    public let riskLevel: CleanupRiskLevel = .caution
    public let category = "General"
    public let isAvailable: Bool
    public let unavailableReason: String?

    private let containersRoot: @Sendable () -> URL
    private let options: AppContainerTemporaryFileFinder.Options

    public init() {
        self.init(containersRoot: { AppContainerTemporaryFileFinder.containersRoot() })
    }

    init(
        containersRoot: @escaping @Sendable () -> URL,
        options: AppContainerTemporaryFileFinder.Options = .init()
    ) {
        self.containersRoot = containersRoot
        self.options = options
        let root = containersRoot()
        let available = FileIO.directoryExists(root)
        self.isAvailable = available
        self.unavailableReason = available ? nil : "No matching paths found on this Mac."
    }

    public func estimate() async throws -> CleanupEstimate {
        let root = containersRoot()
        let options = options
        let explanation = explanation
        return try await Task.detached(priority: .utility) {
            let found = try AppContainerTemporaryFileFinder.matches(in: root, options: options)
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
