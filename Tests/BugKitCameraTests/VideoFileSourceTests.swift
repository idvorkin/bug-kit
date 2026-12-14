#if os(macOS) || os(iOS)
  @preconcurrency import AVFoundation
  import Foundation
  import XCTest

  @testable import BugKitCamera

  /// Story 081: a clip played in place of the camera, as both apps' self-tests run.
  final class VideoFileSourceTests: XCTestCase {
    /// A short H.264 clip of `frames` solid frames at `fps`, written with AVAssetWriter into a temporary folder.
    private func makeClip(frames: Int, fps: Int32 = 30) throws -> URL {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bugkit-camera-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
      let url = dir.appendingPathComponent("clip.mov")
      let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
      let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
      let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48,
        ])
      writer.add(input)
      XCTAssertTrue(writer.startWriting())
      writer.startSession(atSourceTime: .zero)
      for k in 0..<frames {
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &pb)
        let buffer = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
          memset(base, Int32(k * 20 % 255), CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: fps)))
      }
      input.markAsFinished()
      let done = expectation(description: "written")
      writer.finishWriting { done.fulfill() }
      wait(for: [done], timeout: 10)
      XCTAssertEqual(writer.status, .completed, writer.error.map(String.init(describing:)) ?? "")
      return url
    }

    /// Collects what the source hands on, on its own queue.
    fileprivate final class Received: @unchecked Sendable {
      private let lock = NSLock()
      private var frames: [(format: OSType, time: Double, camera: String)] = []
      private var events: [(String, [String: Any])] = []
      func add(_ pb: CVPixelBuffer, _ time: CMTime, _ camera: String) {
        lock.withLock { frames.append((CVPixelBufferGetPixelFormatType(pb), time.seconds, camera)) }
      }
      func log(_ type: String, _ fields: [String: Any]) { lock.withLock { events.append((type, fields)) } }
      var frameList: [(format: OSType, time: Double, camera: String)] { lock.withLock { frames } }
      var eventList: [(String, [String: Any])] { lock.withLock { events } }
    }

    func testAClipLoopsInPlaceOfTheCameraAsBGRAOnTheHostClock() throws {
      let url = try makeClip(frames: 6)
      let got = Received()
      let queue = DispatchQueue(label: "test.frames")
      let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
      let source = VideoFileSource(url: url, queue: queue, event: got.log) { got.add($0, $1, $2) }
      source.start()
      // Six frames at 30 fps: fifteen frames only arrive if the clip loops.
      let deadline = Date().addingTimeInterval(5)
      while got.frameList.count < 15, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
      source.stop()
      let frames = got.frameList
      XCTAssertGreaterThanOrEqual(frames.count, 15, "the clip plays again from the start when it ends")
      XCTAssertTrue(frames.allSatisfy { $0.format == kCVPixelFormatType_32BGRA })
      XCTAssertTrue(frames.allSatisfy { $0.camera == VideoFileSource.cameraID })
      XCTAssertGreaterThanOrEqual(frames.first?.time ?? 0, start, "times are on the host clock, when handed on")
      XCTAssertEqual(frames.map(\.time), frames.map(\.time).sorted())
      let use = got.eventList.first { $0.0 == "camera.use" }
      XCTAssertEqual(use?.1["file"] as? String, "clip.mov")
      XCTAssertEqual(use?.1["fps"] as? Double ?? 0, 30, accuracy: 0.5)
    }

    func testStopEndsTheFrames() throws {
      let url = try makeClip(frames: 6)
      let got = Received()
      let source = VideoFileSource(url: url, queue: DispatchQueue(label: "test.frames")) { got.add($0, $1, $2) }
      source.start()
      let deadline = Date().addingTimeInterval(5)
      while got.frameList.isEmpty, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      source.stop()
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
      let after = got.frameList.count
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
      XCTAssertGreaterThan(after, 0)
      XCTAssertEqual(got.frameList.count, after, "no frame after stop")
    }

    func testAFileWithoutVideoSaysSoInTheLog() throws {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bugkit-camera-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
      let url = dir.appendingPathComponent("not-a-clip.mov")
      try Data("not a movie".utf8).write(to: url)
      let got = Received()
      let source = VideoFileSource(url: url, queue: DispatchQueue(label: "test.frames"), event: got.log) {
        got.add($0, $1, $2)
      }
      source.start()
      let deadline = Date().addingTimeInterval(5)
      while got.eventList.isEmpty, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      let error = got.eventList.first { $0.0 == "camera.error" }
      XCTAssertEqual(error?.1["file"] as? String, url.path)
      XCTAssertEqual(error?.1["error"] as? String, "no video track")
      XCTAssertTrue(got.frameList.isEmpty)
    }
  }

  /// Story 080: which cameras the list leaves out, and what each app's own event hook receives.
  final class CameraSourceTests: XCTestCase {
    func testHiddenModelsAreLeftOutOfTheList() {
      let models = ["FaceTime HD Camera", "OBSBOT Camera Extension", "UVC Camera VendorID_13668"]
      XCTAssertEqual(
        CameraSource.visible(models, modelID: { $0 }, hiding: ["OBSBOT Camera Extension"]),
        ["FaceTime HD Camera", "UVC Camera VendorID_13668"])
      XCTAssertEqual(CameraSource.visible(models, modelID: { $0 }, hiding: []), models)
    }

    func testANewSourceOpensNothingUntilUse() {
      // No camera is opened until `use`: an app can build its source before it has permission.
      let got = VideoFileSourceTests.Received()
      let source = CameraSource(
        queue: DispatchQueue(label: "test.frames"), options: .init(label: "test.session", event: got.log)
      ) { got.add($0, $1, $2) }
      source.stop()
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
      XCTAssertEqual(got.eventList.map(\.0), [], "no camera.use or camera.format before use")
      XCTAssertTrue(got.frameList.isEmpty)
    }
  }
#endif
