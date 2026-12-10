//  Story 076 (bug-7ah): the default collector is the Cockpit's host on port 8318. These are the cases Grabber's,
//  Exercise Analyzer's and Magic Monitor's own copies of the rule tested.

import XCTest

@testable import BugKitTracing

final class TraceCollectorTests: XCTestCase {
  let cockpit = "https://cockpit.example.ts.net"
  let expected = "https://cockpit.example.ts.net:8318/v1/traces"

  func testTheDefaultIsTheCockpitsHostOnPort8318() {
    XCTAssertEqual(TraceCollector.port, 8318)
    XCTAssertEqual(TraceCollector.defaultAddress(cockpit: cockpit), expected)
    XCTAssertEqual(TraceCollector.defaultAddress(cockpit: "https://cockpit.example.ts.net:8443/board/?x=1"), expected)
    XCTAssertEqual(TraceCollector.defaultAddress(cockpit: " https://Cockpit.Example.ts.net/ "), expected)
    XCTAssertEqual(TraceCollector.defaultAddress(cockpit: URL(string: cockpit)), expected)
    XCTAssertEqual(
      TraceCollector.defaultAddress(cockpit: URL(string: "https://Cockpit.Example.ts.net:8443/x")), expected)
  }

  func testTheDefaultIsAnAddressTracingAccepts() {
    let config = TracingConfig(endpoint: URL(string: expected), cockpit: URL(string: cockpit), service: "probe")
    XCTAssertNotNil(config.usableEndpoint)
  }

  func testNoCockpitMeansNoDefault() {
    for none in [
      "", "  ", "https://cockpit.invalid", "https://nowhere.invalid/", "cockpit.example", "http://cockpit.example",
      "https://",
    ] {
      XCTAssertEqual(TraceCollector.defaultAddress(cockpit: none), "", none)
      XCTAssertEqual(TraceCollector.defaultAddress(cockpit: URL(string: none)), "", none)
    }
    XCTAssertEqual(TraceCollector.defaultAddress(cockpit: nil), "")
  }

  func testASavedAddressWinsAndAClearedOneStaysCleared() {
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: cockpit), expected)
    XCTAssertEqual(TraceCollector.address(saved: "", cockpit: cockpit), "", "cleared stays off")
    XCTAssertEqual(TraceCollector.address(saved: "  ", cockpit: cockpit), "", "cleared stays off")
    XCTAssertEqual(TraceCollector.address(saved: " https://mine.example/ ", cockpit: cockpit), "https://mine.example/")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: ""), "")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: "https://nowhere.invalid"), "")

    let url = URL(string: cockpit)
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: url), expected)
    XCTAssertEqual(TraceCollector.address(saved: "", cockpit: url), "", "cleared stays off")
    XCTAssertEqual(TraceCollector.address(saved: " https://mine.example/ ", cockpit: url), "https://mine.example/")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: nil), "")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: URL(string: "https://nowhere.invalid")), "")
  }
}
