# Tracing: where the time went, across the app and the Cockpit

From Igor (2026-12-03, Cockpit thread igor2-88g.2026): one timeline per request across his apps, and for per-frame
work "keep all of the ones above P90, keep a couple of samples at P50, keep some at P10".

## Goals
- A step worth timing (launch, a network call, a save, a model or speech call, a share, a send) shows in a trace viewer.
- A request to the Cockpit continues the app's trace there.
- Slow frames can be seen without slowing frames.
- Nothing the person wrote, said or opened leaves the device in a trace.

## Non-goals
- Metrics, logs, automatic instrumentation, gRPC, sampling of spans, keeping traces across launches.

## Behaviour
- **Off unless the app gives a collector address.** Off means no network, no timers and no buffers.
- The address must be `https`, or `http` to this device. Any other address leaves tracing off.
- **The default collector is `https://<cockpit-host>:8318/v1/traces`** (Igor, 2026-12-04, via Larry).
  For an HTTPS Cockpit URL with a host, BugKit lowercases the host and drops the Cockpit's port, path and query.
  The host is kept as the URL writes it, so an IPv6 literal keeps its brackets and a trailing dot stays.
  The saved collector setting takes precedence after trimming whitespace and newlines. A cleared setting stays
  empty. With no `https` Cockpit address, or only a placeholder one (a `.invalid` host, with or without a trailing
  dot), there is no default and tracing stays off. Apps use BugKit's `TraceCollector` to apply this rule.
- `http` to this device goes direct, never through a proxy. Where that can't be guaranteed (FoundationNetworking),
  `http` leaves tracing off.
- Spans go in batches, from a background queue, as OTLP JSON over HTTP. The wait is at most five seconds. Spans that
  have waited that long go back to back, one request at a time. A flush sends everything queued at that moment.
- The queue holds 512 spans. Past that, new spans are dropped and counted.
- Success is a whole 200 answer of at most 64 KB. Spans it says were refused count as dropped.
- A failed batch and everything waiting behind it are dropped, never retried, and tracing pauses for a minute. The
  person sees nothing and no bug is filed.
- The W3C `traceparent` header goes only on a request to the app's own Cockpit: same scheme (http or
  https), host and port. `TraceRedirectDelegate` takes it off when a redirect goes elsewhere. Background sessions follow
  redirects without asking, so they must not propagate.
- **Privacy:** an attribute's name comes from a fixed list. Its value is a number, a yes/no, or words written in the
  app's source. A value made while the app runs, such as a message, a file name, an address or an error's text, can't
  be given. The app's version is the only exception, and only if it looks like a version.

## Frames
- Frames never get spans. Timing a frame allocates nothing, takes no lock and writes no log.
- Every five seconds in which frames were timed, one `frames.window` span carries the number of frames, how many were
  over 16.7 ms, and P50, P90 and P99 over **all** frames in the window (nearest rank).
- Kept as events, with the stage the app named: frames slower than the last minute's P90 or over 16.7 ms, the slowest
  20 at most (Larry, reporting Igor, 2026-12-03). `frames.capped` counts the other slow frames. Then two frames each
  nearest P50 and P10, picked from all frames not already kept, so a bad stretch has them too.
- If frames arrive faster than the buffer holds (2,048 a window), the span says how many were missed. A
  window with only missed frames has no percentiles.
- One thread times frames for one sampler.
- Camera frames (Igor, 2026-12-04, via Larry; bead bug-8wc): an app can time camera frames with a sampler of their own,
  whose window has its own name, so camera and screen windows never mix. A camera window keeps only the frames slower
  than the last minute's P90, the slowest 20 at most, then two each nearest P50 and P10. It has no 16.7 ms rule, since
  a camera frame with its pose or analysis step routinely takes longer than a screen frame, and that rule would keep
  20 frames from nearly every window. Without a budget, the window doesn't count frames over one. Each stage a
  camera frame is timed through (capture to processed, the pose step) gets its own sampler, so its percentiles are its
  own.

## Why our own sender
Measured 2026-12-03 in a small iOS release program: opentelemetry-swift 3.0.0 with its HTTP exporter 5.7 MB and
opentelemetry-swift-core 2.6.0 2.5 MB, against 0.07 MB without. We send traces only, so a small sender in the same open
format is enough (Larry, 2026-12-03). It is a separate product: an app or extension that doesn't link it pays nothing.
