import XCTest
@testable import LumaApps

final class LumaAppsPackageTests: XCTestCase {
    func testModuleVersion() {
        XCTAssertFalse(LumaAppsModule.version.isEmpty)
    }

    func testPrivilegedTrashAllowsOnlySelectedAppsAndHomeFiles() {
        XCTAssertTrue(PrivilegedTrash.allows("/Applications/Adobe Photoshop 2022/Adobe Photoshop 2022.app", home: "/Users/me"))
        XCTAssertTrue(PrivilegedTrash.allows("/Users/me/Library/Caches/com.adobe.Photoshop", home: "/Users/me"))
        XCTAssertFalse(PrivilegedTrash.allows("/Applications", home: "/Users/me"))
        XCTAssertFalse(PrivilegedTrash.allows("/System/Applications/Calculator.app", home: "/Users/me"))
        XCTAssertFalse(PrivilegedTrash.allows("/Users/me", home: "/Users/me"))
        XCTAssertFalse(PrivilegedTrash.allows("/Users/me/Library/Keychains", home: "/Users/me"))
    }
}
