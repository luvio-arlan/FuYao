import XCTest
@testable import FuYaoKit

/// Only tests that actually display a window opt into this check. All
/// parsing, safety, interruption-on-lock and file tests still run on CI.
func requireTestDesktop() throws {
    try XCTSkipIf(ProcessInfo.processInfo.environment["FUYAO_HEADLESS"] == "1",
                  "This test needs a visible, interactive macOS window.")
    try XCTSkipIf(DesktopSession.unavailable, "Desktop locked or inactive. No test window opened.")
}
