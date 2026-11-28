import XCTest
@testable import LumaSystem

final class BackgroundRegistrationTests: XCTestCase {
    func testSameAppAgentIsALeftoverAndADifferentHelperIsKept() {
        let items = [
            BackgroundRegistration(
                uuid: "app",
                name: "Luma",
                identifier: "2.dev.luma.app",
                type: 2,
                generation: 82,
                bundleIdentifier: "dev.luma.app",
                urlPath: "/Applications/Luma.app"
            ),
            BackgroundRegistration(
                uuid: "agent",
                name: "Luma",
                identifier: "8.dev.luma.app.schedule",
                type: 65_544,
                generation: 21,
                urlPath: "/Users/me/Library/LaunchAgents/dev.luma.app.schedule.plist",
                executablePath: "/Applications/Luma.app"
            ),
            BackgroundRegistration(
                uuid: "updater-app",
                name: "GoogleUpdater",
                identifier: "2.com.google.GoogleUpdater",
                type: 2,
                generation: 4,
                bundleIdentifier: "com.google.GoogleUpdater",
                urlPath: "/Users/me/Library/Application Support/Google/GoogleUpdater/152/GoogleUpdater.app"
            ),
            BackgroundRegistration(
                uuid: "updater-wake",
                name: "GoogleUpdater",
                identifier: "8.com.google.GoogleUpdater.wake",
                type: 65_544,
                generation: 9,
                urlPath: "/Users/me/Library/LaunchAgents/com.google.GoogleUpdater.wake.plist",
                executablePath: "/Users/me/Library/Application Support/Google/GoogleUpdater/Current/GoogleUpdater.app/Contents/MacOS/GoogleUpdater"
            ),
            BackgroundRegistration(
                uuid: "apple",
                name: "Xcode",
                identifier: "2.com.apple.dt.Xcode",
                type: 2,
                generation: 1,
                bundleIdentifier: "com.apple.dt.Xcode",
                urlPath: "/Applications/Xcode.app"
            )
        ]
        let exists: (String) -> Bool = { path in
            !path.contains("BitLocker")
        }
        let leftovers = BackgroundRegistrationCleaner.leftovers(in: items, fileExists: exists)
        XCTAssertEqual(leftovers.map(\.uuid), ["agent"])
        XCTAssertEqual(leftovers.first?.keepBundleIdentifier, "dev.luma.app")
        XCTAssertEqual(leftovers.first?.plistPath, "/Users/me/Library/LaunchAgents/dev.luma.app.schedule.plist")
    }

    func testRemovalNeverTargetsTheBackgroundDatabase() {
        let steps = BackgroundItemStore.removalSteps(for: [
            BackgroundLeftover(
                uuid: "agent",
                name: "Luma",
                identifier: "8.dev.luma.app.schedule",
                detail: BackgroundRegistrationCleaner.sameAppDetail,
                plistPath: "/Users/me/Library/LaunchAgents/dev.luma.app.schedule.plist",
                keepBundleIdentifier: "dev.luma.app"
            ),
            BackgroundLeftover(
                uuid: "gone",
                name: "BitLocker",
                identifier: "8.com.example.one",
                detail: BackgroundRegistrationCleaner.missingAppDetail,
                plistPath: "/Users/me/Library/LaunchAgents/com.example.one.plist"
            ),
            BackgroundLeftover(
                uuid: "ghost",
                name: "OldApp",
                identifier: "8.com.example.ghost",
                detail: BackgroundRegistrationCleaner.missingAppDetail
            ),
            BackgroundLeftover(
                uuid: "db",
                name: "Store",
                identifier: "btm",
                detail: BackgroundRegistrationCleaner.missingAppDetail,
                plistPath: "/private/var/db/com.apple.backgroundtaskmanagement/BackgroundItems-v18.btm"
            )
        ])
        XCTAssertEqual(steps, [
            .nest(path: "/Users/me/Library/LaunchAgents/dev.luma.app.schedule.plist", bundleIdentifier: "dev.luma.app"),
            .trash(path: "/Users/me/Library/LaunchAgents/com.example.one.plist"),
            .blocked(name: "OldApp"),
            .blocked(name: "Store")
        ])
    }

    func testMissingAppRowsAreLeftovers() {
        let items = [
            BackgroundRegistration(
                uuid: "a",
                name: "BitLocker",
                identifier: "8.com.example.one",
                type: 65_544,
                generation: 1,
                executablePath: "/Applications/BitLocker.app/Contents/MacOS/Loader"
            ),
            BackgroundRegistration(
                uuid: "b",
                name: "BitLocker",
                identifier: "8.com.example.two",
                type: 65_544,
                generation: 2,
                executablePath: "/Applications/BitLocker.app/Contents/MacOS/Menu"
            )
        ]
        let leftovers = BackgroundRegistrationCleaner.leftovers(in: items, fileExists: { _ in false })
        XCTAssertEqual(Set(leftovers.map(\.uuid)), ["a", "b"])
        XCTAssertEqual(leftovers.first?.detail, BackgroundRegistrationCleaner.missingAppDetail)
    }

    func testRemovingARecordDropsItFromTheArchive() throws {
        let appUUID = UUID(uuidString: "DC31EC3C-F42D-49E3-BA9F-2BA887D719F5")!
        let agentUUID = UUID(uuidString: "3C2AEAF2-0981-4777-BE57-559AC0D9D09B")!
        let xml = archiveXML(app: appUUID, agent: agentUUID)
        let xmlURL = FileManager.default.temporaryDirectory.appendingPathComponent("luma-btm-test-\(UUID().uuidString).plist")
        try xml.write(to: xmlURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: xmlURL) }
        let binary = FileManager.default.temporaryDirectory.appendingPathComponent("luma-btm-test-\(UUID().uuidString).btm")
        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        convert.arguments = ["-convert", "binary1", "-o", binary.path, xmlURL.path]
        try convert.run()
        convert.waitUntilExit()
        XCTAssertEqual(convert.terminationStatus, 0)
        defer { try? FileManager.default.removeItem(at: binary) }

        let data = try Data(contentsOf: binary)
        let before = try BackgroundItemStore.registrations(from: data)
        XCTAssertEqual(Set(before.map(\.uuid)), [appUUID.uuidString.lowercased(), agentUUID.uuidString.lowercased()])

        let edited = try BackgroundItemStore.removing(uuids: [agentUUID.uuidString.lowercased()], from: data)
        let after = try BackgroundItemStore.registrations(from: edited)
        XCTAssertEqual(after.map(\.uuid), [appUUID.uuidString.lowercased()])
    }

    private func archiveXML(app: UUID, agent: UUID) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>$archiver</key><string>NSKeyedArchiver</string>
        <key>$version</key><integer>100000</integer>
        <key>$objects</key>
        <array>
          <string>$null</string>
          <dict>
            <key>records</key><dict><key>CF$UID</key><integer>2</integer></dict>
            <key>userIdentifier</key><dict><key>CF$UID</key><integer>0</integer></dict>
          </dict>
          <dict>
            <key>NS.objects</key>
            <array>
              <dict><key>CF$UID</key><integer>3</integer></dict>
              <dict><key>CF$UID</key><integer>4</integer></dict>
            </array>
          </dict>
          <dict>
            <key>name</key><dict><key>CF$UID</key><integer>5</integer></dict>
            <key>identifier</key><dict><key>CF$UID</key><integer>6</integer></dict>
            <key>type</key><integer>2</integer>
            <key>generation</key><integer>82</integer>
            <key>uuid</key><dict><key>CF$UID</key><integer>7</integer></dict>
            <key>url</key><dict><key>NS.relative</key><dict><key>CF$UID</key><integer>8</integer></dict></dict>
            <key>executablePath</key><dict><key>CF$UID</key><integer>0</integer></dict>
            <key>bundleIdentifier</key><dict><key>CF$UID</key><integer>9</integer></dict>
          </dict>
          <dict>
            <key>name</key><dict><key>CF$UID</key><integer>5</integer></dict>
            <key>identifier</key><dict><key>CF$UID</key><integer>10</integer></dict>
            <key>type</key><integer>65544</integer>
            <key>generation</key><integer>21</integer>
            <key>uuid</key><dict><key>CF$UID</key><integer>11</integer></dict>
            <key>url</key><dict><key>NS.relative</key><dict><key>CF$UID</key><integer>12</integer></dict></dict>
            <key>executablePath</key><dict><key>CF$UID</key><integer>8</integer></dict>
          </dict>
          <string>Luma</string>
          <string>2.dev.luma.app</string>
          <dict><key>NS.uuidbytes</key><data>\(app.uuidBytesBase64)</data></dict>
          <string>file:///Applications/Luma.app/</string>
          <string>dev.luma.app</string>
          <string>8.dev.luma.app.schedule</string>
          <dict><key>NS.uuidbytes</key><data>\(agent.uuidBytesBase64)</data></dict>
          <string>file:///Users/me/Library/LaunchAgents/dev.luma.app.schedule.plist</string>
        </array>
        <key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
        </dict></plist>
        """
    }
}

private extension UUID {
    var uuidBytesBase64: String {
        withUnsafeBytes(of: uuid) { Data($0).base64EncodedString() }
    }
}
