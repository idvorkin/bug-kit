//  Story 076 (bug-7ah): the default collector is the Cockpit's host on port 8318. These are the cases Grabber's,
//  Exercise Analyzer's and Magic Monitor's own copies of the rule tested.

import XCTest

@testable import BugKitTracing

final class TraceCollectorTests: XCTestCase {
  let cockpit = "https://cockpit.example.ts.net"
  let expected = "https://cockpit.example.ts.net:8318/v1/traces"

  func testTheDefaultIsTheCockpitsHostOnPort8318() {
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: cockpit), expected)
    XCTAssertEqual(
      TraceCollector.address(saved: nil, cockpit: "https://cockpit.example.ts.net:8443/board/?x=1"), expected)
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: " https://Cockpit.Example.ts.net/ "), expected)
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: URL(string: cockpit)), expected)
    XCTAssertEqual(
      TraceCollector.address(saved: nil, cockpit: URL(string: "https://Cockpit.Example.ts.net:8443/x")), expected)
  }

  func testTheDefaultIsAnAddressTracingAccepts() {
    let cockpit = URL(string: "https://other.example:9443/x?y=1")
    let address = TraceCollector.address(saved: nil, cockpit: cockpit)
    XCTAssertEqual(address, "https://other.example:8318/v1/traces")

    let config = TracingConfig(endpoint: URL(string: address), cockpit: cockpit, service: "probe")
    let tracing = Tracing()
    XCTAssertTrue(tracing.start(config))
  }

  func testNoCockpitMeansNoDefault() {
    for none in [
      "", "  ", "https://cockpit.invalid", "https://nowhere.invalid/", "cockpit.example", "http://cockpit.example",
      "https://", "https://cockpit.invalid./", "https://Cockpit.INVALID.", "https://nowhere.invalid../",
    ] {
      XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: none), "", none)
      XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: URL(string: none)), "", none)
    }
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: nil), "")
  }

  func testAnIPv6CockpitKeepsItsBrackets() {
    // bug-rpa: URL.host drops an IPv6 literal's brackets, and a host without them can't be put back in a URL, so this
    // derived "" (no tracing) instead of the Cockpit's own machine.
    XCTAssertEqual(
      TraceCollector.address(saved: nil, cockpit: "https://[2001:db8::10]:9443/"),
      "https://[2001:db8::10]:8318/v1/traces")
    XCTAssertEqual(
      TraceCollector.address(saved: nil, cockpit: URL(string: "https://[2001:DB8::10]/")),
      "https://[2001:db8::10]:8318/v1/traces")
  }

  func testATrailingDotOnARealCockpitIsKept() {
    // bug-rpa: only the placeholder check ignores the root dot; a real host is derived as written.
    XCTAssertEqual(
      TraceCollector.address(saved: nil, cockpit: "https://cockpit.example./"),
      "https://cockpit.example.:8318/v1/traces")
  }

  func testASavedAddressWinsAndAClearedOneStaysCleared() {
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: cockpit), expected)
    XCTAssertEqual(TraceCollector.address(saved: "", cockpit: cockpit), "", "cleared stays off")
    XCTAssertEqual(TraceCollector.address(saved: "  ", cockpit: cockpit), "", "cleared stays off")
    XCTAssertEqual(TraceCollector.address(saved: " https://mine.example/ ", cockpit: cockpit), "https://mine.example/")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: "https://nowhere.invalid"), "")

    let url = URL(string: cockpit)
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: url), expected)
    XCTAssertEqual(TraceCollector.address(saved: "", cockpit: url), "", "cleared stays off")
    XCTAssertEqual(TraceCollector.address(saved: " https://mine.example/ ", cockpit: url), "https://mine.example/")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: nil), "")
    XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: URL(string: "https://nowhere.invalid")), "")
  }

  func testSavedAddressResolutionWithUnusableCockpitText() {
    for cockpit in ["", " ", "not a url", "ht tp://x"] {
      XCTAssertEqual(TraceCollector.address(saved: nil, cockpit: cockpit), "", cockpit)
      XCTAssertEqual(TraceCollector.address(saved: "", cockpit: cockpit), "", cockpit)
      XCTAssertEqual(
        TraceCollector.address(saved: " https://mine.example/ ", cockpit: cockpit), "https://mine.example/", cockpit)
    }
  }
}
