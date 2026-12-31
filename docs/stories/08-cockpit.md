# Talking to the Cockpit

Stories 060–069: one client every app uses to send to the Cockpit, with its address, its key and an outbox. Spec:
[../superpowers/specs/2026-12-02-cockpit-client-design.md](../superpowers/specs/2026-12-02-cockpit-client-design.md).

## 060: A send made offline goes out later, in order, once

**Summary**: a send the Cockpit could not take now waits on disk and goes out when it answers, in order. A repeat to a
Cockpit POST within 24 hours is not done twice.

**From**: S6 of the shared-code list; Think a Card's ledger outbox;
Exercise Analyzer's workout sends.

**Status**:
- `CockpitClient` with `FileCockpitOutboxStore` (S6). Host: `CockpitClientTests` (offline then online, order, the lost-answer
  repeat carrying one idempotency key, a file outbox surviving a new client).
- Against the Cockpit's idempotency (cockpit a7f25ef): a 2xx `Idempotent-Replay` is delivered and logged as a replay,
  409 keeps the send and backs off, a changed body gets a new key. Host: `CockpitClientTests`
  (`testALostAnswerIsRepeatedWithTheSameKeyAndAReplayIsDelivered`, `testA409KeepsTheSendAndBacksOff`,
  `testAChangedBodyGetsANewKey`, `testReplacingASendOnTheWireDoesNotSendBothBodies`,
  `testReplacingWithTheSameBodyKeepsTheKey`). A device check is still to do, with the
  first app that adopts it.

**Use Case**: as the person, I want what I did on the phone with no signal (a workout, a reply) to reach the Cockpit
later without my doing anything, so nothing I did is lost, and a repeat within 24 hours does not show up twice.

**Acceptance Criteria**:
```gherkin
Scenario: Offline, then back
  Given the Cockpit does not answer
  When the app sends A and then B
  Then both wait in the outbox
  When the Cockpit answers again and the outbox is flushed
  Then A is sent before B, and each once

Scenario: The answer was lost
  Given A reached the Cockpit but its answer did not come back
  When the outbox is flushed again
  Then A is sent with the same idempotency key as before
  And the Cockpit's replay of its first answer counts as delivered, logged as a replay

Scenario: The first attempt is still running
  Given A's first attempt has not finished on the Cockpit
  When A is sent again and the Cockpit answers 409
  Then A stays in the outbox and the client backs off before trying again

Scenario: The body changed before it went
  Given A waits in the outbox
  When the app replaces A's body
  Then the new body goes with a new idempotency key, never A's

Scenario: The body changed while it was being sent
  Given A is on its way to the Cockpit
  When the app replaces A's body and the Cockpit takes A
  Then only A is sent, and the app is told A is no longer waiting

Scenario: The body was replaced with the same body
  Given A's answer was lost and A waits in the outbox
  When the app replaces A's body with the same body
  Then A is sent with the same idempotency key as before

Scenario: The app was quit
  Given A waits in the outbox
  When the app is quit and opened again
  Then A still waits and goes out on the next flush
```

## 061: A refused key stops the sends

**Summary**: 401 or 403 stops sending, keeps the outbox, and says the app needs pairing again.

**From**: Think a Card's ledger standing down on 401/403 (story 074 there).

**Status**:
- `CockpitClient` (S6). Host: `CockpitClientTests` (401 keeps the queue and reports `needsPairing`; nothing is sent
  until a new key; then the queue drains).

**Use Case**: as the person, when the Cockpit no longer accepts this app's key, I want the app to stop hammering it and
tell me to pair again, and to send what waited once I have.

**Acceptance Criteria**:
```gherkin
Scenario: The key is refused
  Given A and B wait in the outbox
  When the Cockpit answers A with 401
  Then A and B stay in the outbox
  And the client reports that the app needs pairing
  And no further send is made until the app has a new key
```

## 062: A busy Cockpit is waited on; a send it can never take is dropped

**Summary**: 429/503 hold the outbox until Retry-After; 400/413/415/422 drop that one send and say so.

**From**: Think a Card's ledger (400 drops a batch; 503 stands down).

**Status**:
- `CockpitClient` (S6). Host: `CockpitClientTests` (Retry-After held; 400 drops one send and the next goes).

**Use Case**: as the person, I want a busy Cockpit given time, and one bad send not to hold up every send behind it.

**Acceptance Criteria**:
```gherkin
Scenario: Busy
  When the Cockpit answers 503 with Retry-After 30
  Then nothing more is sent for 30 seconds and the send stays queued

Scenario: Never takeable
  Given A and B wait in the outbox
  When the Cockpit answers A with 400
  Then A is dropped and reported, and B is sent
```

## 063: The key and the content never reach a log

**Summary**: the client's report for each send names method, path, status, time and id; never the key or a body.

**From**: the key rules in CockpitPairing (stories 042–045) and Voice KB's Deepgram key rule.

**Status**:
- `CockpitClient` (S6). Host: `CockpitClientTests` (every logged line, error and description is checked against the
  key and the body).

**Use Case**: as the person, I want my key and what I sent kept out of logs and bug reports, which agents read.

**Acceptance Criteria**:
```gherkin
Scenario: A send is logged
  When the client sends A with key K
  Then the log line names the method, path, status, time and A's id
  And it contains neither K nor A's body
```

## 064: Every request names its Cockpit, and its key when it has one

**Summary**: Origin always; `Authorization: Bearer` when the app has a key; an idempotency key on every send.

**From**: Exercise Analyzer's workout sends had no key (S6 finding); Grabber sends Origin only.

**Status**:
- `CockpitClient` (S6). Host: `CockpitClientTests` (headers with and without a key).

**Use Case**: as the person, I want every app to identify itself to the Cockpit the same way, so a direct, public
Cockpit endpoint can require a key without each app learning to send one.

**Acceptance Criteria**:
```gherkin
Scenario: With a key
  Given the app has key K
  When it sends A
  Then the request carries Origin, "Authorization: Bearer K" and A's idempotency key

Scenario: Without a key
  Given the app has no key
  When it sends A
  Then the request carries Origin and A's idempotency key, and no Authorization
```

## 065: A file goes from disk, not through the outbox

**Summary**: a send can name a file on this device. The outbox keeps only the file's path, and the file is uploaded from
disk.

**From**: Private Mic's marked moments, whose sound is several megabytes: too large for an outbox that is one JSON file,
written again at every change.

**Status**:
- `CockpitClient.enqueue(path:file:contentType:)` (bead bug-nj25). Host: `CockpitClientTests` (the outbox holds the path
  and no content; order and key are kept across a quit; a missing file is dropped and reported; a file that can't be
  opened yet waits; a file is found after its app's folder moved) and `CockpitClientURLSessionTests` (URLSession uploads
  from the file). A check against a real Cockpit is still to do, with the first app that sends a file.

**Use Case**: as the person, I want a recording I chose to share to reach the Cockpit as surely as a small send does,
without slowing or filling the app's outbox.

**Acceptance Criteria**:
```gherkin
Scenario: A file waits and goes
  Given the Cockpit is busy
  When the app sends a file and then A
  Then the outbox holds the file's path and none of its content
  When the Cockpit answers again
  Then the file's content is sent before A, under the same idempotency key as before
  And the file is still on the device

Scenario: The file is gone
  Given a file and then A wait in the outbox
  When the file is deleted and the outbox is flushed
  Then the file's send is dropped and reported as missing its file, and A is sent

Scenario: The file can't be opened yet
  Given a file waits in the outbox and the device does not let the app open it now
  When the outbox is flushed
  Then the send stays in the outbox and goes on a later flush
```
