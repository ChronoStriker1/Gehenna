import XCTest
@testable import GehennaHID

final class GehennaHIDTests: XCTestCase {
  func testMatchDictionaryEmpty() {
    let match = HIDMatch()
    XCTAssertNil(match.toMatchingDictionary())
  }

  func testFilterPreservesSplitFlagsAcrossMultipleCalls() {
    var filter = HIDFilter()
    let args = ["--product", "0x0244", "--index", "0", "--vendor", "0x1532", "--usagePage", "7", "--usage", "6"]

    let (afterProduct, firstError) = filter.parseArguments(args, from: 0)
    XCTAssertNil(firstError)
    XCTAssertEqual(afterProduct, 2)
    XCTAssertEqual(filter.productId, 0x0244)

    let (afterVendor, secondError) = filter.parseArguments(args, from: 4)
    XCTAssertNil(secondError)
    XCTAssertEqual(afterVendor, 10)
    XCTAssertEqual(filter, HIDFilter(vendorId: 0x1532, productId: 0x0244, usagePage: 7, usage: 6))
  }

  func testFilterPreservesDefaultVendorWhenOnlyProductIsPassed() {
    var filter = HIDFilter(vendorId: 0x1532)
    let (nextIndex, error) = filter.parseArguments(["--product", "0x0244"], from: 0)

    XCTAssertNil(error)
    XCTAssertEqual(nextIndex, 2)
    XCTAssertEqual(filter, HIDFilter(vendorId: 0x1532, productId: 0x0244))
  }
}
