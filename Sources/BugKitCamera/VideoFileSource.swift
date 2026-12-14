#if os(macOS) || os(iOS)
  @preconcurrency import AVFoundation
  import CoreVideo
  import os

  /// A video file played on a loop in place of the camera (story 081): each app's `just run-video` and self-test, the
  /// whole app without a camera or hands. Frames arrive as the camera's do, BGRA on the app's queue, each stamped with
  /// the host clock's time when it was handed on and the camera ID `cameraID`.
  public final class VideoFileSource: @unchecked Sendable {  // reader and timer live on `queue`
    /// The camera ID a clip's frames carry.
    public static let cameraID = "file"

    private let url: URL
    private let queue: DispatchQueue
    public let deliver: CameraFrameHandler
    private let event: CameraEventLog
    private let logger: Logger
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var timer: DispatchSourceTimer?
    private var stopped = false

    /// `event` gets `camera.use` (the file and its frame rate) once playing, or `camera.error` when it has no video.
    public init(
      url: URL, queue: DispatchQueue, event: @escaping CameraEventLog = { _, _ in },
      logger: Logger = Logger(subsystem: "BugKitCamera", category: "camera"),
      deliver: @escaping CameraFrameHandler
    ) {
      self.url = url
      self.queue = queue
      self.event = event
      self.logger = logger
      self.deliver = deliver
    }

    public func start() {
      Task {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
          logger.error("no video track in \(self.url.path, privacy: .public)")
          event("camera.error", ["file": url.path, "error": "no video track"])
          return
        }
        let fps = (try? await track.load(.nominalFrameRate)).map(Double.init) ?? 30
        queue.async { self.run(asset: asset, track: track, fps: fps > 0 ? fps : 30) }
      }
    }

    /// No frame is handed on after this returns to `queue`.
    public func stop() {
      queue.async { [self] in
        stopped = true
        timer?.cancel()
        timer = nil
        reader?.cancelReading()
      }
    }

    private func openReader(asset: AVAsset, track: AVAssetTrack) {
      guard let reader = try? AVAssetReader(asset: asset) else { return }
      let out = AVAssetReaderTrackOutput(track: track, outputSettings: bgraSettings)
      reader.add(out)
      reader.startReading()
      self.reader = reader
      self.output = out
    }

    private func run(asset: AVAsset, track: AVAssetTrack, fps: Double) {
      guard !stopped else { return }
      openReader(asset: asset, track: track)
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now(), repeating: 1 / fps)
      timer.setEventHandler { [weak self] in
        guard let self, !self.stopped else { return }
        var sample = self.output?.copyNextSampleBuffer()
        if sample == nil {  // loop
          self.openReader(asset: asset, track: track)
          sample = self.output?.copyNextSampleBuffer()
        }
        guard let sample, let pb = CMSampleBufferGetImageBuffer(sample) else { return }
        self.deliver(pb, CMClockGetTime(CMClockGetHostTimeClock()), Self.cameraID)
      }
      timer.resume()
      self.timer = timer
      logger.info("playing \(self.url.lastPathComponent, privacy: .public) at \(fps) fps in place of the camera")
      event("camera.use", ["file": url.lastPathComponent, "fps": fps])
    }
  }
#endif
