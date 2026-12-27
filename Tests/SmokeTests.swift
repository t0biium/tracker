import XCTest
@testable import RiderTracker
final class SmokeTests: XCTestCase { func testModelIsThere() { XCTAssertNotNil(Bundle.main.path(forResource: "efficientdet_lite0", ofType: "tflite")) } }
