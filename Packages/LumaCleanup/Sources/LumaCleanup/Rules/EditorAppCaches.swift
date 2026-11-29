import Darwin
import Foundation
import LumaCore
import LumaSupport

/// Eski editör sürüm önbelleği ve gömülü tarayıcı önbelleği. Sohbet ve kayıtlı sayfa dahil değil.
enum EditorAppCacheFinder {
    struct Match: Equatable, Sendable {
        var url: URL
        var byteCount: UInt64
    }

    /// Bu düzeni kullanan editörler. Başka uygulama destek klasörüne girilmez.
    static let appFolderNames = ["Cursor", "Code", "Code - Insiders", "VSCodium", "Windsurf"]

    /// Tarayıcı profilinin yeniden oluşan önbellek klasörleri. Local Storage burada yok.
    static let browserCacheNames: Set<String> = [
        "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "Shared Dictionary"
    ]

    static func supportRoot() -> URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    static func matches(in supportRoot: URL) throws -> [Match] {
        guard isDirectory(supportRoot), !PathSafety.isDenied(supportRoot.path) else { return [] }
        var found: [Match] = []
        for name in appFolderNames {
            try Task.checkCancellation()
            let app = supportRoot.appendingPathComponent(name, isDirectory: true)
            guard isDirectory(app), !isSymlink(app), !PathSafety.isDenied(app.path) else { continue }
            try appendVersionCaches(in: app, to: &found)
            try appendBrowserCaches(in: app, to: &found)
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    /// `CachedData` altındaki sürüm klasörleri. Üst klasörün kendisi silinmez.
    private static func appendVersionCaches(in app: URL, to found: inout [Match]) throws {
        let cached = app.appendingPathComponent("CachedData", isDirectory: true)
        guard isDirectory(cached), !isSymlink(cached), !PathSafety.isDenied(cached.path) else { return }
        for child in children(of: cached) {
            try Task.checkCancellation()
            guard let match = try cacheMatch(child) else { continue }
            found.append(match)
        }
    }

    /// Her gömülü tarayıcı profilinde yalnız önbellek klasörleri.
    private static func appendBrowserCaches(in app: URL, to found: inout [Match]) throws {
        let partitions = app.appendingPathComponent("Partitions", isDirectory: true)
        guard isDirectory(partitions), !isSymlink(partitions), !PathSafety.isDenied(partitions.path) else { return }
        for profile in children(of: partitions) {
            try Task.checkCancellation()
            guard isDirectory(profile), !isSymlink(profile) else { continue }
            for child in children(of: profile) where browserCacheNames.contains(child.lastPathComponent) {
                try Task.checkCancellation()
                guard let match = try cacheMatch(child) else { continue }
                found.append(match)
            }
        }
    }

    private static func cacheMatch(_ url: URL) throws -> Match? {
        if isSymlink(url) || PathSafety.isDenied(url.path) { return nil }
        let bytes = try FileIO.measureSize(at: url)
        guard bytes > 0 else { return nil }
        return Match(url: url, byteCount: bytes)
    }

    private static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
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
}

/// Editörün eski sürüm ve gömülü tarayıcı önbelleği. Sohbetler seçili gelmez.
public struct EditorAppCacheRule: CleanupRule {
    public static let titleText = "Editor Caches"
    public static let explanationText = "Old editor version caches and the built-in browser cache. Chats, extensions, and saved pages stay."

    public let id = "editor-app-caches"
    public let title = EditorAppCacheRule.titleText
    public let explanation = EditorAppCacheRule.explanationText
    public let riskLevel: CleanupRiskLevel = .caution
    public let category = "General"
    public let isAvailable: Bool
    public let unavailableReason: String?

    private let supportRoot: @Sendable () -> URL

    public init() {
        self.init(supportRoot: { EditorAppCacheFinder.supportRoot() })
    }

    init(supportRoot: @escaping @Sendable () -> URL) {
        self.supportRoot = supportRoot
        let root = supportRoot()
        let available = FileIO.directoryExists(root)
        self.isAvailable = available
        self.unavailableReason = available ? nil : "No matching paths found on this Mac."
    }

    public func estimate() async throws -> CleanupEstimate {
        let root = supportRoot()
        let explanation = explanation
        return try await Task.detached(priority: .utility) {
            let found = try EditorAppCacheFinder.matches(in: root)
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
