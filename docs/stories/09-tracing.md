# Tracing

Stories 070–079: see where the time went, without slowing the app or sending what the person wrote. Spec:
[../superpowers/specs/2026-12-03-tracing-design.md](../superpowers/specs/2026-12-03-tracing-design.md).

## 070: Tracing is off until the app names a collector

**Summary**: an app that gives no collector address does no tracing work.

**From**: Igor, 2026-12-03, Cockpit thread igor2-88g.2026.

**Status**:
- `BugKitTracing`. Host: `TracingTests` and `FrameSamplerTests`. A device check is still to do, with the first app that adopts it.

**Use Case**: as the person, I want an app I didn't set up for tracing to behave as before.

**Acceptance Criteria**:
```gherkin
Scenario: No collector
  Given the app gives no collector address
  When it times a step and frames
  Then nothing is sent and nothing is kept
```

## 071: A step shows in the trace viewer, and never slows the app

**Summary**: steps go out in the background, in OTLP JSON. When the collector doesn't answer they are dropped.

**From**: Igor, 2026-12-03, igor2-88g.2026.

**Status**:
- `BugKitTracing`. Host: `TracingTests` and `LoopbackTests`, and Jaeger 2.23.0 on the Mac (nested steps, a failed step and a frames window read back, 2026-12-03). A device check is still to do.

**Use Case**: as the agent that fixes a slow app, I want each step's time, so I can see which one was slow.

**Acceptance Criteria**:
```gherkin
Scenario: The collector answers
  Given a step inside another step
  When both end
  Then both reach the collector in one trace, the inner under the outer

Scenario: The collector is out of reach
  Given the collector does not answer
  When steps end
  Then they are dropped, and nothing is shown or filed

Scenario: The collector refuses some steps
  Given the collector answers 200 and says it refused two steps
  Then those two are counted as dropped, and nothing is sent again

Scenario: The app goes to the background during a send
  Given steps wait behind a batch on its way
  When the app asks for a flush
  Then all the steps waiting at that moment follow, one batch at a time, with no new wait

Scenario: Too many steps
  Given 512 steps wait to go
  When another ends
  Then it is dropped and counted
```

## 072: A trace continues in the Cockpit, and nowhere else

**Summary**: only a request to the app's own Cockpit carries the trace's id.

**From**: Igor, 2026-12-03, igor2-88g.2026.

**Status**:
- `BugKitTracing`. Host: `TracingTests` and `LoopbackTests`. Cockpit joining the trace is not checked yet.

**Use Case**: as the agent that fixes a lost answer, I want one timeline from the phone into the Cockpit.

**Acceptance Criteria**:
```gherkin
Scenario: A request to the Cockpit
  When the app sends a step's request to its Cockpit
  Then the request carries the step's traceparent

Scenario: Any other request
  When the app sends a step's request to another host, port or scheme
  Then the request carries no traceparent

Scenario: The Cockpit redirects elsewhere
  Given the app sends the request with TraceRedirectDelegate
  When the Cockpit redirects it to another host, port or scheme
  Then the redirected request carries no traceparent
```

## 073: A trace holds nothing the person wrote

**Summary**: only listed names, with numbers, yes/no or words from the app's source, can go out.

**From**: Igor, 2026-12-03, igor2-88g.2026.

**Status**:
- `BugKitTracing`. Host: `TracingTests` (what goes out, read back) and `Tests/Adoption/TracingTextRefused.swift.fixture`
  (text made at run time does not compile), checked by
  `scripts/check-tracing.sh`.

**Use Case**: as the person, I want my words, recordings and keys to stay out of traces.

**Acceptance Criteria**:
```gherkin
Scenario: Text made while the app runs
  When the app's code gives a step such text
  Then the code does not compile

Scenario: A failed step
  When a step fails with an error that holds a key and an address
  Then only a fixed code for that failure goes out, from the app's source or BugKit's
```

## 074: Slow frames can be seen without slowing frames

**Summary**: every window of frames goes out as one span, with the slow frames and a few usual ones.

**From**: Igor, 2026-12-03, igor2-88g.2026. The cap on slow frames: Larry, reporting Igor, 2026-12-03.

**Status**:
- `FrameSampler`. Host: `FrameSamplerTests`. Not used by an app yet.

**Use Case**: as the agent that fixes a stutter, I want the slow frames and what they were doing.

**Acceptance Criteria**:
```gherkin
Scenario: A window of frames
  Given frames were timed for five seconds
  Then one frames.window span carries P50, P90 and P99 of all of them
  And the frames slower than the last minute's P90 or over 16.7 ms, up to the slowest 20
  And frames.capped says how many slow frames came after those 20
  And two frames nearest P50 and two nearest P10, from the frames not already kept

Scenario: A bad stretch
  Given every frame in the window was over 16.7 ms
  Then the span still has two frames nearest P50 and two nearest P10

Scenario: The cost of one frame
  When a frame is timed
  Then nothing is allocated and no lock is taken

Scenario: Too many frames
  Given more frames than the buffer holds
  Then the span says how many were missed
```

## 075: Slow camera frames can be seen, with their own window

**Summary**: a camera app times every camera frame, and each window sends only the frames above P90 and a few usual
ones.

**From**: Igor, 2026-12-04, via Larry (context-grabber bead context-grabber-9q7x, bead bug-8wc).

**Status**:
- `FrameSampler(window:budgetMs:)`. Host: `FrameSamplerTests` (a camera window with real-looking frame times keeps
  only the frames above P90 and two each near P50 and P10; screen windows are unchanged).

**Use Case**: as the agent that fixes a slow camera or pose step, I want the slow camera frames and what they were
doing, apart from the screen's.

**Acceptance Criteria**:
```gherkin
Scenario: A window of camera frames
  Given camera frames were timed for five seconds with a camera sampler, most near 22 ms and a few much slower
  Then one span named for the camera carries P50, P90 and P99 of all of them
  And only the frames slower than the last minute's P90 are kept as slow, up to the slowest 20
  And two frames nearest P50 and two nearest P10 are kept too
  And no frame is kept only for being over 16.7 ms
```

## 076: Traces go to the Cockpit's machine unless the person says otherwise

**Summary**: apps use the shared Cockpit-derived collector default and let the person change or clear it.

**From**: Igor, 2026-12-04, via Larry (context-grabber beads context-grabber-9q7x and context-grabber-jh9z, bead
bug-7ah). Grabber, Exercise Analyzer and Magic Monitor each kept a copy of the rule; it lives here now.

**Status**:
- `TraceCollector`. Host: `TraceCollectorTests` (every case the three apps' copies tested).
- bug-rpa: a fully qualified placeholder (`cockpit.invalid.`) is no Cockpit, and an IPv6 Cockpit keeps its brackets.
  Host (Mac): `testNoCockpitMeansNoDefault`, `testAnIPv6CockpitKeepsItsBrackets`, `testATrailingDotOnARealCockpitIsKept`.

**Use Case**: as Igor, I want each app's traces to reach the trace viewer on my Cockpit's machine without typing an
address into each app, and to be able to turn them off.

**Acceptance Criteria**:
```gherkin
Scenario: Nothing saved
  Given the app's Cockpit is https://cockpit.example.ts.net:8443/board/
  And the person has saved no collector address
  Then traces go to https://cockpit.example.ts.net:8318/v1/traces

Scenario: The person saved an address
  When the person saves https://mine.example/
  Then traces go there

Scenario: The person cleared the address
  When the person clears the collector address
  Then tracing stays off, whatever the Cockpit

Scenario: The Cockpit is an IPv6 address
  Given the app's Cockpit is https://[2001:db8::10]:9443/
  And the person has saved no collector address
  Then traces go to https://[2001:db8::10]:8318/v1/traces

Scenario: No Cockpit to derive it from
  Given the app's Cockpit address is empty, not https, or a placeholder .invalid host (also written with the
    trailing root dot, cockpit.invalid.)
  And the person has saved no collector address
  Then tracing stays off
```
