import XCTest
@testable import LumaCleanup

final class EditorAppCacheTests: XCTestCase {
    func testCatalogKeepsTheRuleOffTheDefaultSelection() {
        let ids = CleanupRuleCatalog.generalRules().map(\.id)
        XCTAssertTrue(ids.contains("editor-app-caches"))
        XCTAssertEqual(ids.suffix(2), ["temporary-build-leftovers", "app-container-temp"])
        let rule = CleanupRuleCatalog.generalRules().first { $0.id == "editor-app-caches" }
        XCTAssertEqual(rule?.title, EditorAppCacheRule.titleText)
        XCTAssertEqual(rule?.explanation, EditorAppCacheRule.explanationText)
        XCTAssertEqual(rule?.category, "General")
        XCTAssertEqual(rule?.riskLevel, .caution)
        XCTAssertFalse(CleanupRuleCatalog.developerRules().contains { $0.id == "editor-app-caches" })
        let preselected = CleanupRuleCatalog.allRules()
            .filter { $0.category != "Developer" && $0.isAvailable }
            .prefix(3)
            .map(\.id)
        XCTAssertFalse(preselected.contains("editor-app-caches"))
    }

    func testListsVersionAndBrowserCachesAndLeavesChats() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "Cursor/CachedData/old-version/cache.bin", bytes: 64)
        try write(root, "Cursor/User/globalStorage/state.vscdb", bytes: 64)
        try write(root, "Cursor/Partitions/cursor-browser/Cache/data.bin", bytes: 64)
        try write(root, "Cursor/Partitions/cursor-browser/Code Cache/js.bin", bytes: 64)
        try write(root, "Cursor/Partitions/cursor-browser/Local Storage/leveldb/data", bytes: 64)
        try write(root, "Cursor/Partitions/cursor-browser/Cookies", bytes: 64)
        try write(root, "Notes/CachedData/other-app/cache.bin", bytes: 64)
        try write(root, "Code/CachedData/vscode/cache.bin", bytes: 64)
        let link = file(root, "Cursor/CachedData/linked")
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: file(root, "Cursor/User")
        )

        let matches = try EditorAppCacheFinder.matches(in: root)
        let names = matches.map(\.url.lastPathComponent).sorted()
        XCTAssertEqual(names, ["Cache", "Code Cache", "old-version", "vscode"])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: file(root, "Cursor/User/globalStorage/state.vscdb").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: file(root, "Cursor/Partitions/cursor-browser/Local Storage/leveldb/data").path
        ))
    }

    func testDryRunDoesNotRemoveTheCache() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "Cursor/CachedData/old-version/cache.bin", bytes: 64)
        let kept = file(root, "Cursor/CachedData/old-version/cache.bin")

        let rule = EditorAppCacheRule(supportRoot: { root })
        let result = try await rule.execute(mode: .dryRun)
        XCTAssertEqual(result.ruleID, "editor-app-caches")
        XCTAssertEqual(result.recoveredBytes, 0)
        XCTAssertGreaterThan(result.estimatedBytes, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "luma-editor-cache-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ root: URL, _ relative: String) -> URL {
        relative.split(separator: "/").reduce(root) { partial, part in
            partial.appendingPathComponent(String(part))
        }
    }

    private func write(_ root: URL, _ relative: String, bytes: Int) throws {
        let url = file(root, relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
    }
}
