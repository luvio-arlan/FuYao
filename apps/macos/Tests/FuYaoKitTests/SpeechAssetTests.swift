import XCTest
@testable import FuYaoKit

final class SpeechAssetTests: XCTestCase {
    func testPrefersInstalledAssetAndNeverFallsBackToNetwork() {
        func selection(_ a: SpeechAssets.Status, _ b: SpeechAssets.Status) -> Bool {
            SpeechAssets.useCompatibility(standard:a, compatible:b, english:false)
        }
        XCTAssertTrue(SpeechAssets.useCompatibility(standard:.available, compatible:.available, english:true))
        XCTAssertFalse(SpeechAssets.useCompatibility(standard:.available, compatible:.missing, english:true))
        XCTAssertFalse(selection(.available, .available))
        XCTAssertFalse(selection(.available, .missing))
        XCTAssertFalse(selection(.available, .unavailable))
        XCTAssertTrue(selection(.missing, .available))
        XCTAssertFalse(selection(.missing, .missing))
        XCTAssertFalse(selection(.missing, .unavailable))
        XCTAssertTrue(selection(.unavailable, .available))
        XCTAssertTrue(selection(.unavailable, .missing))
        XCTAssertFalse(selection(.unavailable, .unavailable))
    }
}
