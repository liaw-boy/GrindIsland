import XCTest
@testable import GrindIsland

final class LaunchArgsTests: XCTestCase {
    func testReleaseDropsCheckSwitches() {
        let args = ["/x/GrindIsland", "--test-record=/tmp/r", "--simulate-idle", "--expanded", "--tab=4"]
        XCTAssertEqual(LaunchArgs.withoutCheckSwitches(args), ["/x/GrindIsland", "--expanded", "--tab=4"])
    }
}
