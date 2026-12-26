// The camera feed both Mac apps had copied (story 080): Magic Monitor wrote it, Hand Control copied it. What differs
// between them is a parameter: the session queue's name, the callbacks, the session log and the os_log category, and
// which cameras the list hides.

#if os(macOS) || os(iOS)
  @_exported import BugKitCameraCore
  @preconcurrency import AVFoundation
  import CoreVideo
  import os

  /// A frame as it reaches an app: a BGRA, IOSurface-backed pixel buffer, its time on the host clock (the clock
  /// `CACurrentMediaTime` reads, so latency is a subtraction), and the ID of the camera it came from
  /// (`VideoFileSource.cameraID` for a clip), so results from a camera switched away from can be told apart.
  public typealias CameraFrameHandler = (CVPixelBuffer, CMTime, String) -> Void

  /// One session-log event: its type and fields, as each app's own `SessionLog.event` takes them.
  public typealias CameraEventLog = (String, [String: Any]) -> Void

  let bgraSettings: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
  ]

  /// The camera. Frames are delivered on the queue the app passes, which is its frame pipeline's.
  public final class CameraSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// What each app sets differently. Every callback defaults to doing nothing.
    public struct Options {
      /// The session queue's label (`com.idvorkin.<app>.session`).
      public var label: String
      /// Session-log events: `camera.use`, `camera.chose`, `camera.format`, `camera.error`, `camera.lockFailed`,
      /// `camera.session` (an interruption), `camera.rotation` (iPad). Called on the session queue.
      public var event: CameraEventLog
      /// The app's os_log category for the camera, which `just logs` streams.
      public var logger: Logger
      /// Called on the frame queue for every frame the output discards for arriving late.
      public var dropped: () -> Void
      /// Called on the main queue when the session stops delivering, with why: "runtime error", or on iOS the
      /// interruption reason's case name (`videoDeviceInUseByAnotherClient`).
      public var interrupted: (String) -> Void
      /// Called on the main queue when an iPad turns and the frames turn with it (never on the Mac).
      public var rotated: () -> Void

      public init(
        label: String = "bugkit.camera.session", event: @escaping CameraEventLog = { _, _ in },
        logger: Logger = Logger(subsystem: "BugKitCamera", category: "camera"),
        dropped: @escaping () -> Void = {}, interrupted: @escaping (String) -> Void = { _ in },
        rotated: @escaping () -> Void = {}
      ) {
        self.label = label
        self.event = event
        self.logger = logger
        self.dropped = dropped
        self.interrupted = interrupted
        self.rotated = rotated
      }
    }

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let sessionQueue: DispatchQueue
    private let deliver: CameraFrameHandler
    private let options: Options
    private var observers: [NSObjectProtocol] = []
    /// The camera in use, on `sessionQueue`, so a new quality can be applied to it.
    private var device: AVCaptureDevice?
    #if os(iOS)
      /// Which way up the iPad is, for the frames' rotation; on `sessionQueue`.
      private var rotation: AVCaptureDevice.RotationCoordinator?
      private var rotationObservation: NSKeyValueObservation?
    #endif

    /// Builds the session; no camera opens until `use`.
    public init(queue: DispatchQueue, options: Options = Options(), deliver: @escaping CameraFrameHandler) {
      self.deliver = deliver
      self.options = options
      sessionQueue = DispatchQueue(label: options.label)
      super.init()
      output.videoSettings = bgraSettings
      output.alwaysDiscardsLateVideoFrames = true
      output.setSampleBufferDelegate(self, queue: queue)
      logInterruptions()
      sessionQueue.async { [session, output] in
        session.beginConfiguration()
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
      }
    }

    deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// The camera stopping and starting under the app (an iPad leaving the screen, another app taking the camera, a
    /// capture error), so a session log that goes quiet says why. Observers live as long as the source.
    private func logInterruptions() {
      let center = NotificationCenter.default
      var names: [Notification.Name] = [AVCaptureSession.runtimeErrorNotification]
      #if os(iOS)
        names += [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.interruptionEndedNotification]
      #endif
      let interrupted = options.interrupted, event = options.event, logger = options.logger
      observers = names.map { name in
        center.addObserver(forName: name, object: session, queue: nil) { note in
          var fields: [String: Any] = ["event": name.rawValue]
          var reason = "runtime error"
          #if os(iOS)
            if let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int {
              reason = Self.interruptionName(raw)
              fields["reason"] = reason
            }
          #endif
          if let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error {
            fields["error"] = error.localizedDescription
          }
          event("camera.session", fields)
          logger.info("session \(name.rawValue, privacy: .public)")
          // The end of an interruption says nothing: the next frame does.
          #if os(iOS)
            if name == AVCaptureSession.interruptionEndedNotification { return }
          #endif
          DispatchQueue.main.async { interrupted(reason) }
        }
      }
    }

    #if os(iOS)
      /// `AVCaptureSession.InterruptionReason`'s case name.
      private static func interruptionName(_ raw: Int) -> String {
        switch AVCaptureSession.InterruptionReason(rawValue: raw) {
        case .videoDeviceNotAvailableInBackground: "videoDeviceNotAvailableInBackground"
        case .audioDeviceInUseByAnotherClient: "audioDeviceInUseByAnotherClient"
        case .videoDeviceInUseByAnotherClient: "videoDeviceInUseByAnotherClient"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "videoDeviceNotAvailableWithMultipleForegroundApps"
        case .videoDeviceNotAvailableDueToSystemPressure: "videoDeviceNotAvailableDueToSystemPressure"
        default: "reason \(raw)"
        }
      }
    #endif

    /// Every camera, in menu order: built-in, USB, iPhone; less any whose model ID is in `hiding` (OBSBOT's virtual
    /// camera repeats the real OBSBOT without its head).
    public static func devices(hiding: Set<String>) -> [AVCaptureDevice] {
      visible(
        AVCaptureDevice.DiscoverySession(
          deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video,
          position: .unspecified
        ).devices, modelID: \.modelID, hiding: hiding)
    }

    static func visible<T>(_ items: [T], modelID: (T) -> String, hiding: Set<String>) -> [T] {
      items.filter { !hiding.contains(modelID($0)) }
    }

    /// Opens `device` at `quality` (the nearest format it has) and starts the session.
    public func use(_ device: AVCaptureDevice, quality: CaptureQuality) {
      sessionQueue.async { [self, session] in
        self.device = device
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        do {
          let input = try AVCaptureDeviceInput(device: device)
          if session.canAddInput(input) {
            session.addInput(input)
          } else {
            options.event("camera.error", ["name": device.localizedName, "error": "the session refused the camera"])
          }
        } catch {
          options.logger.error(
            "input \(device.localizedName, privacy: .public): \(error.localizedDescription, privacy: .public)")
          options.event("camera.error", ["name": device.localizedName, "error": error.localizedDescription])
        }
        // Held across the commit and the start: on macOS both apply the session's preset to the device unless its
        // lock is held, which put 1920×1080 back over 4K (Magic Monitor, 2026-09-27).
        let locked = lock(device)
        if locked {
          if session.sessionPreset != .high { session.sessionPreset = .high }
          apply(quality, to: device)
        } else {
          // Without the lock the preset decides: 1080p.
          session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        }
        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }
        if locked { device.unlockForConfiguration() }
        #if os(iOS)
          followRotation(of: device)
        #endif
        options.logger.info(
          "using \(device.localizedName, privacy: .public) (\(device.uniqueID, privacy: .public))")
        options.event("camera.use", ["name": device.localizedName, "id": device.uniqueID])
        logFormat(device, quality: quality, preset: session.sessionPreset)
      }
    }

    #if os(iOS)
      /// An iPad camera delivers frames in its sensor's landscape whichever way the iPad stands, so the connection
      /// turns the frames themselves upright; everything downstream sees the same upright picture. Upright means
      /// level with gravity, which is the screen's way up unless rotation is locked. On `sessionQueue`.
      private func followRotation(of device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotation = coordinator
        rotationObservation = coordinator.observe(
          \.videoRotationAngleForHorizonLevelCapture, options: [.initial, .old, .new]
        ) {
          [weak self] c, change in
          let angle = c.videoRotationAngleForHorizonLevelCapture
          // The initial report (no old value) sets up a new camera's connection; only a later one is a turn.
          let turned = change.oldValue != nil
          self?.sessionQueue.async { self?.rotate(to: angle, turned: turned) }
        }
      }

      /// `turned`: the iPad turned, not a camera starting.
      private func rotate(to angle: CGFloat, turned: Bool) {
        guard let connection = output.connection(with: .video), connection.videoRotationAngle != angle else { return }
        guard connection.isVideoRotationAngleSupported(angle) else {
          options.logger.error("rotation \(angle) not supported")
          return
        }
        connection.videoRotationAngle = angle
        options.logger.info("rotation \(angle)")
        options.event("camera.rotation", ["angle": Double(angle)])
        if turned { DispatchQueue.main.async { [rotated = options.rotated] in rotated() } }
      }
    #endif

    /// A new resolution and frame rate on the camera in use; the frames change size a moment later.
    public func setQuality(_ quality: CaptureQuality) {
      sessionQueue.async { [self, session] in
        // No begin/commit: a commit would put the preset's format back.
        guard let device, lock(device) else { return }
        apply(quality, to: device)
        device.unlockForConfiguration()
        logFormat(device, quality: quality, preset: session.sessionPreset)
      }
    }

    public func stop() {
      sessionQueue.async { [session] in session.stopRunning() }
    }

    /// The camera's format nearest `quality` (`chooseFormat`) at the rate `chooseFrameRate` picks. The caller holds
    /// the device's lock.
    private func apply(_ quality: CaptureQuality, to device: AVCaptureDevice) {
      let formats = device.formats
      let offers = formats.map { f in
        let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        return FormatOffer(
          width: Int(dims.width), height: Int(dims.height),
          maxFPS: f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
          preferred: CMFormatDescriptionGetMediaSubType(f.formatDescription)
            == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
      }
      guard let i = chooseFormat(quality, offers: offers) else { return }
      let format = formats[i]
      let ranges = format.videoSupportedFrameRateRanges
      device.activeFormat = format
      var fps = 0.0
      switch chooseFrameRate(
        quality.fps, ranges: ranges.map { FrameRateRange(minFPS: $0.minFrameRate, maxFPS: $0.maxFrameRate) })
      {
      case .fastest(let r):
        device.activeVideoMinFrameDuration = ranges[r].minFrameDuration
        fps = ranges[r].maxFrameRate
      case .exactly(let rate):
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(rate))
        fps = rate
      case nil: break
      }
      options.event(
        "camera.chose",
        [
          "quality": quality.rawValue, "width": offers[i].width, "height": offers[i].height, "fps": fps,
          "offers": offers.count,
        ])
    }

    private func lock(_ device: AVCaptureDevice) -> Bool {
      do {
        try device.lockForConfiguration()
        return true
      } catch {
        options.logger.error(
          "lock \(device.localizedName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        options.event("camera.lockFailed", ["name": device.localizedName, "error": error.localizedDescription])
        return false
      }
    }

    /// The format and frame rate the camera is set to, on every camera switch and quality change. The size of the
    /// frames actually arriving is each app's own `camera.frames`.
    private func logFormat(_ device: AVCaptureDevice, quality: CaptureQuality, preset: AVCaptureSession.Preset) {
      let format = device.activeFormat
      let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      let minDuration = device.activeVideoMinFrameDuration, maxDuration = device.activeVideoMaxFrameDuration
      let maxFPS = minDuration.seconds > 0 ? 1 / minDuration.seconds : 0
      var fields: [String: Any] = [
        "name": device.localizedName, "quality": quality.rawValue, "preset": preset.rawValue,
        "width": Int(dims.width), "height": Int(dims.height), "minFrameDuration": minDuration.seconds,
        "maxFrameDuration": maxDuration.seconds, "maxFPS": maxFPS,
        "frameRateRanges": format.videoSupportedFrameRateRanges.map { [$0.minFrameRate, $0.maxFrameRate] },
      ]
      #if os(macOS)
        // A MacBook's camera with the lid closed is suspended and delivers nothing (Hand Control's story 031).
        fields["suspended"] = device.isSuspended
      #endif
      options.event("camera.format", fields)
      options.logger.info(
        "format \(dims.width)x\(dims.height), up to \(maxFPS, format: .fixed(precision: 1)) fps (asked \(quality.rawValue, privacy: .public), \(preset.rawValue, privacy: .public))"
      )
    }

    public func captureOutput(
      _ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
      options.dropped()
    }

    public func captureOutput(
      _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
      guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
      let camera = (connection.inputPorts.first?.input as? AVCaptureDeviceInput)?.device.uniqueID ?? ""
      deliver(pb, CMSampleBufferGetPresentationTimeStamp(sampleBuffer), camera)
    }
  }
#endif
