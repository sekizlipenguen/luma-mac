import XCTest
@testable import LumaCleanup

final class AppContainerTemporaryFileTests: XCTestCase {
    func testCatalogPlacesTheRuleLastAndOffTheDefaultSelection() {
        let ids = CleanupRuleCatalog.generalRules().map(\.id)
        XCTAssertEqual(ids.last, "app-container-temp")
        let rule = CleanupRuleCatalog.generalRules().first { $0.id == "app-container-temp" }
        XCTAssertEqual(rule?.title, AppContainerTemporaryFileRule.titleText)
        XCTAssertEqual(rule?.explanation, AppContainerTemporaryFileRule.explanationText)
        XCTAssertEqual(rule?.category, "General")
        XCTAssertEqual(rule?.riskLevel, .caution)
        let preselected = CleanupRuleCatalog.allRules()
            .filter { $0.category != "Developer" && $0.isAvailable }
            .prefix(3)
            .map(\.id)
        XCTAssertFalse(preselected.contains("app-container-temp"))
    }

    func testListsOnlyStaleTempChildrenAndLeavesAccountData() throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "Teams/Data/tmp/com.microsoft.edgemac.scoped_dir.ABC/cache.bin", bytes: 20_000)
        try write(root, "Teams/Data/Library/Application Support/Microsoft/account.json", text: "{\"keep\":true}\n")
        try write(root, "Teams/Data/tmp/fresh/cache.bin", bytes: 20_000)
        try write(root, "Teams/Data/tmp/small.bin", bytes: 8)
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))
        try age(file(root, "Teams/Data/tmp/fresh"), to: now.addingTimeInterval(-60))

        let options = AppContainerTemporaryFileFinder.Options(minimumByteCount: 10_000, now: now)
        let matches = try AppContainerTemporaryFileFinder.matches(in: root, options: options)
        let names = matches.map(\.url.lastPathComponent).sorted()
        XCTAssertEqual(names, ["com.microsoft.edgemac.scoped_dir.ABC"])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: file(root, "Teams/Data/Library/Application Support/Microsoft/account.json").path
        ))
    }

    func testDryRunDoesNotRemoveTheTempFolder() async throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "Teams/Data/tmp/scoped/cache.bin", bytes: 64)
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))
        let kept = file(root, "Teams/Data/tmp/scoped/cache.bin")

        let rule = AppContainerTemporaryFileRule(
            containersRoot: { root },
            options: .init(minimumByteCount: 1, now: now)
        )
        let result = try await rule.execute(mode: .dryRun)
        XCTAssertEqual(result.ruleID, "app-container-temp")
        XCTAssertEqual(result.recoveredBytes, 0)
        XCTAssertGreaterThan(result.estimatedBytes, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "luma-app-temp-\(UUID().uuidString)",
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
        try write(root, relative, data: Data((0..<bytes).map { UInt8($0 % 251) }))
    }

    private func write(_ root: URL, _ relative: String, text: String) throws {
        try write(root, relative, data: Data(text.utf8))
    }

    private func write(_ root: URL, _ relative: String, data: Data) throws {
        let url = file(root, relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func age(_ root: URL, to date: Date) throws {
        let fm = FileManager.default
        var urls = [root]
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL { urls.append(item) }
        }
        for url in urls {
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }
}
