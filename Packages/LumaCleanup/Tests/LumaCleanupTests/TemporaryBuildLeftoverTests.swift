import XCTest
@testable import LumaCleanup

final class TemporaryBuildLeftoverTests: XCTestCase {
    func testCatalogKeepsTheRuleOffTheDefaultSelection() {
        let general = CleanupRuleCatalog.generalRules()
        let ids = general.map(\.id)
        XCTAssertEqual(Array(ids.prefix(3)), ["user-caches", "system-tmp-user", "diagnostic-reports"])
        XCTAssertEqual(ids.suffix(2), ["temporary-build-leftovers", "app-container-temp"])
        let rule = general.first { $0.id == "temporary-build-leftovers" }
        XCTAssertEqual(rule?.title, TemporaryBuildLeftoverRule.titleText)
        XCTAssertEqual(rule?.explanation, TemporaryBuildLeftoverRule.explanationText)
        XCTAssertEqual(rule?.category, "General")
        XCTAssertEqual(rule?.riskLevel, .caution)
        XCTAssertEqual(rule?.riskLevel.rawValue, "caution")
        XCTAssertEqual(
            CleanupRuleCatalog.allRules().filter { $0.id == "temporary-build-leftovers" }.count,
            1
        )
        XCTAssertFalse(CleanupRuleCatalog.developerRules().contains { $0.id == "temporary-build-leftovers" })
        let preselected = CleanupRuleCatalog.allRules()
            .filter { $0.category != "Developer" && $0.isAvailable }
            .prefix(3)
            .map(\.id)
        XCTAssertFalse(preselected.contains("temporary-build-leftovers"))
        let userTemp = general.first { $0.id == "system-tmp-user" }
        XCTAssertEqual(userTemp?.title, "User Temporary Files")
        XCTAssertEqual(userTemp?.riskLevel, .safe)
    }

    func testScanRootsUseSystemTempNotPersonalTemp() throws {
        let personal = TemporaryBuildLeftoverFinder.canonicalPath(NSTemporaryDirectory())
        XCTAssertNotEqual(personal, "/private/tmp")
        XCTAssertTrue(personal.hasPrefix("/private/var/folders/"), personal)
        XCTAssertEqual(TemporaryBuildLeftoverFinder.canonicalPath("/tmp"), "/private/tmp")

        let options = TemporaryBuildLeftoverFinder.Options()
        XCTAssertTrue(options.isProtected(personal))
        XCTAssertFalse(options.isProtected("/private/tmp"))
        XCTAssertFalse(options.isProtected("/private/tmp/juan-copy"))

        let roots = TemporaryBuildLeftoverFinder.scanRoots().map(\.path)
        XCTAssertEqual(roots, ["/private/tmp"])
        let personalMatches = try TemporaryBuildLeftoverFinder.matches(
            in: [URL(fileURLWithPath: personal, isDirectory: true)]
        )
        XCTAssertTrue(personalMatches.isEmpty)
    }

    func testProtectedRootIsNotScanned() throws {
        let matches = try TemporaryBuildLeftoverFinder.matches(in: [URL(fileURLWithPath: "/System")])
        XCTAssertTrue(matches.isEmpty)
    }

    func testListsStaleCopiedProjectAsOneItem() throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "JuanCopy/package.json", text: "{\"name\":\"juan\"}\n")
        try write(root, "JuanCopy/node_modules/pkg/index.js", bytes: 64)
        try write(root, "JuanCopy/android/app/build/out.bin", bytes: 64)
        try write(root, "JuanCopy/public/build/app.js", bytes: 64)
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))

        let suffixes = try listed(root, now: now)
        XCTAssertEqual(suffixes, ["JuanCopy"])
    }

    func testListsArtifactShapesAndSkipsPlainBuildFolder() throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "native/android/app/build/out.bin", bytes: 64)
        try write(root, "ioslib/ios/build/App", bytes: 64)
        try write(root, "podsapp/ios/Pods/A/file.bin", bytes: 64)
        try write(root, "gradleapp/build.gradle", text: "apply plugin: 'com.android.application'\n")
        try write(root, "gradleapp/app/build/out.bin", bytes: 64)
        try write(root, "emulator/Pixel.avd/config.ini", bytes: 64)
        try write(root, "node_modules/pkg/index.js", bytes: 64)
        try write(root, ".gradle/caches/a.bin", bytes: 64)
        try write(root, "shipped.apk", bytes: 64)
        try write(root, "disk.img", bytes: 64)
        try write(root, "web/public/build/app.js", bytes: 64)
        try write(root, "build/out.bin", bytes: 64)
        try write(root, "note.txt", text: "leave me\n")
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))

        let suffixes = try listed(root, now: now)
        XCTAssertEqual(
            suffixes,
            [".gradle", "disk.img", "emulator", "gradleapp", "ioslib", "native", "node_modules", "podsapp", "shipped.apk"]
        )
    }

    func testListsDerivedDataAndArchives() throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "JuanCopy/DerivedData/Build/out.bin", bytes: 64)
        try write(root, "shiniq-derived/Index.noindex/data", bytes: 64)
        try write(root, "shiniq-derived/CompilationCache.noindex/data", bytes: 64)
        try write(root, "gratis-sim/Index.noindex/data", bytes: 64)
        try write(root, "gratis-sim/ModuleCache.noindex/data", bytes: 64)
        try write(root, "ios-out/App.xcarchive/Info.plist", bytes: 64)
        try write(root, "notes/Build/out.bin", bytes: 64)
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))

        let suffixes = try listed(root, now: now)
        XCTAssertEqual(suffixes, ["JuanCopy", "gratis-sim", "ios-out", "shiniq-derived"])
    }

    func testSkipsFreshDerivedData() throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "DerivedData/Index.noindex/data", bytes: 64)
        try write(root, "DerivedData/CompilationCache.noindex/data", bytes: 64)
        try write(root, "App.xcarchive/Info.plist", bytes: 64)

        XCTAssertTrue(try listed(root, now: now).isEmpty)
    }

    func testHarvestsStaleArtifactsWhenTheTreeIsFresh() throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "JuanCopy/package.json", text: "{\"name\":\"juan\"}\n")
        try write(root, "JuanCopy/running.log", text: "running\n")
        try write(root, "JuanCopy/node_modules/pkg/index.js", bytes: 64)
        try write(root, "JuanCopy/public/build/app.js", bytes: 64)
        try write(root, "gradleapp/build.gradle", text: "\n")
        try write(root, "gradleapp/running.log", text: "running\n")
        try write(root, "gradleapp/app/build/out.bin", bytes: 64)
        try write(root, "hot/node_modules/pkg/index.js", bytes: 64)
        try write(root, "androidproj/android/build/out.bin", bytes: 64)
        try write(root, "androidproj/running.log", text: "running\n")
        try write(root, "iosproj/ios/Pods/A/file.bin", bytes: 64)
        try write(root, "iosproj/running.log", text: "running\n")
        try write(root, "gcache/.gradle/cache.bin", bytes: 64)
        try write(root, "gcache/running.log", text: "running\n")
        try write(root, "plain/build/out.bin", bytes: 64)
        try write(root, "plain/running.log", text: "running\n")
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))
        for relative in [
            "JuanCopy/running.log",
            "gradleapp/running.log",
            "hot/node_modules/pkg/index.js",
            "androidproj/running.log",
            "iosproj/running.log",
            "gcache/running.log",
            "plain/running.log"
        ] {
            try FileManager.default.setAttributes(
                [.modificationDate: now],
                ofItemAtPath: file(root, relative).path
            )
        }

        let suffixes = try listed(root, now: now)
        XCTAssertEqual(
            suffixes,
            [
                "JuanCopy/node_modules",
                "androidproj/android/build",
                "gcache/.gradle",
                "gradleapp/app/build",
                "iosproj/ios/Pods"
            ]
        )
    }

    func testSkipsSmallPayloadsAndSymlinks() throws {
        let now = Date()
        let root = try makeRoot()
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("luma-build-leftover-outside-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try write(root, "tiny/node_modules/pkg/index.js", bytes: 64)
        try write(outside, "real/index.js", bytes: 20_000)
        try FileManager.default.createSymbolicLink(
            at: file(root, "node_modules"),
            withDestinationURL: outside
        )
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))
        try age(outside, to: now.addingTimeInterval(-7 * 60 * 60))

        let belowFloor = try TemporaryBuildLeftoverFinder.matches(in: [root], options: relaxed(now: now, minimum: 8_000))
        XCTAssertTrue(suffixes(belowFloor, root: root).isEmpty)

        let linked = try TemporaryBuildLeftoverFinder.matches(in: [root], options: relaxed(now: now, minimum: 1))
        XCTAssertEqual(suffixes(linked, root: root), ["tiny"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file(outside, "real/index.js").path))

        let bigRoot = try makeRoot()
        defer { try? FileManager.default.removeItem(at: bigRoot) }
        try write(bigRoot, "big/node_modules/pkg/index.js", bytes: 20_000)
        try age(bigRoot, to: now.addingTimeInterval(-7 * 60 * 60))
        XCTAssertEqual(try listed(bigRoot, now: now, minimum: 8_000), ["big"])
    }

    func testDryRunKeepsTheCopiedProject() async throws {
        let now = Date()
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "JuanCopy/package.json", text: "{\"name\":\"juan\"}\n")
        try write(root, "JuanCopy/node_modules/pkg/index.js", bytes: 64)
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))
        let kept = file(root, "JuanCopy/node_modules/pkg/index.js")

        let rule = TemporaryBuildLeftoverRule(roots: { [root] }, options: relaxed(now: now, minimum: 1))
        let result = try await rule.execute(mode: .dryRun)
        XCTAssertEqual(result.mode, .dryRun)
        XCTAssertEqual(result.recoveredBytes, 0)
        XCTAssertGreaterThan(result.estimatedBytes, 0)
        XCTAssertEqual(result.ruleID, "temporary-build-leftovers")
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    }

    func testProductionFloorAndAge() throws {
        let now = Date()
        let defaults = TemporaryBuildLeftoverFinder.Options()
        XCTAssertEqual(defaults.minimumByteCount, 32 * 1024 * 1024)
        XCTAssertEqual(defaults.freshInterval, 6 * 60 * 60)

        let small = try makeRoot()
        let recent = try makeRoot()
        let stale = try makeRoot()
        defer {
            try? FileManager.default.removeItem(at: small)
            try? FileManager.default.removeItem(at: recent)
            try? FileManager.default.removeItem(at: stale)
        }
        try write(small, "node_modules/pkg/index.js", bytes: 64)
        try write(recent, "node_modules/pkg/index.js", bytes: 64)
        try write(stale, ".gradle/cache.bin", bytes: 64)
        try age(small, to: now.addingTimeInterval(-7 * 60 * 60))
        try age(recent, to: now.addingTimeInterval(-5 * 60 * 60))
        try age(stale, to: now.addingTimeInterval(-7 * 60 * 60))

        let production = TemporaryBuildLeftoverFinder.Options(now: now, isProtected: { _ in false })
        let smallMatches = try TemporaryBuildLeftoverFinder.matches(in: [small], options: production)
        XCTAssertTrue(smallMatches.isEmpty)

        let aged = TemporaryBuildLeftoverFinder.Options(minimumByteCount: 1, now: now, isProtected: { _ in false })
        XCTAssertEqual(aged.freshInterval, 6 * 60 * 60)
        let recentMatches = try TemporaryBuildLeftoverFinder.matches(in: [recent], options: aged)
        let staleMatches = try TemporaryBuildLeftoverFinder.matches(in: [stale], options: aged)
        XCTAssertTrue(suffixes(recentMatches, root: recent).isEmpty)
        XCTAssertEqual(suffixes(staleMatches, root: stale), [".gradle"])
    }

    func testEngineTrashesByRuleID() async throws {
        let now = Date()
        let root = try makeRoot()
        let name = "Leftover-\(UUID().uuidString)"
        let history = FileManager.default.temporaryDirectory.appendingPathComponent(
            "luma-leftover-history-\(UUID().uuidString)",
            isDirectory: true
        )
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: history)
            if let trash = try? FileManager.default.url(
                for: .trashDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: false
            ),
               let leftovers = try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
                for item in leftovers where item.lastPathComponent.hasPrefix(name) {
                    try? FileManager.default.removeItem(at: item)
                }
            }
        }
        try write(root, "\(name)/node_modules/pkg/index.js", bytes: 64)
        try write(root, "\(name)/note.txt", text: "leave me\n")
        try age(root, to: now.addingTimeInterval(-7 * 60 * 60))
        let kept = file(root, "\(name)/node_modules/pkg/index.js")

        let rule = TemporaryBuildLeftoverRule(roots: { [root] }, options: relaxed(now: now, minimum: 1))
        let engine = CleanupEngine(rules: [rule], history: OperationHistoryStore(directory: history))
        let dry = try await engine.execute(ruleIDs: ["temporary-build-leftovers"], mode: .dryRun)
        XCTAssertEqual(dry.first?.recoveredBytes, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))

        let trashed = try await engine.execute(ruleIDs: [rule.id], mode: .trash)
        let result = try XCTUnwrap(trashed.first)
        XCTAssertEqual(result.mode, .trash)
        XCTAssertEqual(result.failedPaths, [])
        XCTAssertEqual(result.deletedPaths, [])
        XCTAssertEqual(result.movedToTrash.count, 1)
        XCTAssertTrue(result.movedToTrash[0].hasSuffix("/\(name)"))
        XCTAssertGreaterThan(result.recoveredBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
    }

    private func listed(_ root: URL, now: Date, minimum: UInt64 = 1) throws -> [String] {
        let matches = try TemporaryBuildLeftoverFinder.matches(in: [root], options: relaxed(now: now, minimum: minimum))
        return suffixes(matches, root: root)
    }

    private func suffixes(_ matches: [TemporaryBuildLeftoverFinder.Match], root: URL) -> [String] {
        let prefix = TemporaryBuildLeftoverFinder.canonicalPath(root.path) + "/"
        return matches.map { match in
            match.url.path.hasPrefix(prefix) ? String(match.url.path.dropFirst(prefix.count)) : match.url.path
        }.sorted()
    }

    private func relaxed(now: Date, minimum: UInt64) -> TemporaryBuildLeftoverFinder.Options {
        .init(minimumByteCount: minimum, freshInterval: 6 * 60 * 60, now: now, isProtected: { _ in false })
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "luma-build-leftovers-\(UUID().uuidString)",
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
        try write(root, relative, data: payload(bytes))
    }

    private func write(_ root: URL, _ relative: String, text: String) throws {
        try write(root, relative, data: Data(text.utf8))
    }

    private func write(_ root: URL, _ relative: String, data: Data) throws {
        let url = file(root, relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func payload(_ count: Int) -> Data {
        Data((0..<count).map { UInt8($0 % 251) })
    }

    private func age(_ root: URL, to date: Date) throws {
        let fm = FileManager.default
        var urls: [URL] = []
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                urls.append(item)
            }
        }
        urls.append(root)
        for url in urls {
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }
}
