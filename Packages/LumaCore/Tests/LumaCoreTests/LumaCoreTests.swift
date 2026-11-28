import XCTest
@testable import LumaCore

final class LumaCorePackageTests: XCTestCase {
    func testDestinations() {
        XCTAssertFalse(AppDestination.allCases.isEmpty)
    }

    func testSidebarSectionsCoverEveryDestination() {
        let listed = AppDestination.SidebarSection.allCases.flatMap(\.destinations)
        XCTAssertEqual(Set(listed), Set(AppDestination.allCases))
        XCTAssertEqual(listed.count, Set(listed).count)
    }

    func testCleanupRemindersAreExclusive() throws {
        var prefs = LumaPreferences()
        prefs.enableWeeklyReminder(true)
        prefs.enableMonthlyReminder(true)
        XCTAssertFalse(prefs.weeklyCleanupEnabled)
        XCTAssertTrue(prefs.monthlyCleanupEnabled)
        prefs.enableWeeklyReminder(true)
        XCTAssertTrue(prefs.weeklyCleanupEnabled)
        XCTAssertFalse(prefs.monthlyCleanupEnabled)

        let data = Data(#"{"weeklyCleanupEnabled":true,"monthlyCleanupEnabled":true}"#.utf8)
        let decoded = try JSONDecoder().decode(LumaPreferences.self, from: data)
        XCTAssertTrue(decoded.weeklyCleanupEnabled)
        XCTAssertFalse(decoded.monthlyCleanupEnabled)
    }
}
