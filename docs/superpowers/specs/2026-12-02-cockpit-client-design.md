# Cockpit client: address, key and outbox in one place (S6)

S6 of the shared-code list: the apps each talk to the Cockpit their own way.
Context Grabber, Exercise Analyzer and Think a Card each build requests, decide what an answer means, and (two of
them) keep sends that could not go yet. They disagree: Exercise Analyzer's workout sends carry no key at all, Think a
Card's ledger sends one, and only Think a Card stops sending when the Cockpit refuses the key. This is the shared piece.

## What it does, as the person sees it

- **Nothing is lost offline.** A send made with no network, or while the Cockpit is down, waits and goes out when the
  Cockpit answers again, in the order it was made. Quitting the app does not lose it.
- **Nothing is sent twice, to a Cockpit POST.** A send that reached the Cockpit is not done again, even when the
  answer was lost on the way back. Every send carries its own idempotency key (`Idempotency-Key`), and the Cockpit
  honours it on every POST (from 2026-12-02): a repeat of a send it took gets the first answer back, marked as a
  replay, and the client counts that as delivered (and logs it as a replay). While the first attempt is still running
  on the Cockpit, a repeat is answered 409: the send stays queued and the client backs off, as for a busy Cockpit.
  Any other failure frees the key, so the retry runs again. The Cockpit keeps a key for 24 hours: a lost
  answer retried later than that can land twice.
- **One key, one body.** The key is a random UUID made with the send, never derived from the device or its address
  (behind the Tailscale front door every device can look like one address). An app cannot choose it. A waiting
  send whose body changes (edited or replaced) gets a new key, because the Cockpit answers a reused key with the first
  body's answer; the same body keeps its key. A replace waits for a running flush, so a send on the wire is never
  swapped. If an earlier attempt's answer was lost, the Cockpit may already have the old body, and the new one then
  lands beside it.
- **Not covered.** The practice ledger (memdeck-ledger, on its own port), the whiteboard's suggest stream and board
  asset uploads (PUT) don't take idempotency keys: a repeat there after a lost answer can still land twice.
- **A refused key stops the sends, it does not spin.** When the Cockpit answers 401 or 403, the client stops sending,
  keeps what is waiting, and says the app needs pairing again. It starts again once the app has a new key.
- **A busy Cockpit is waited on.** A 429 or 503 with Retry-After holds the outbox until that time.
- **A send the Cockpit can never take is dropped, and said so.** A 400, 413, 415 or 422 removes that one send and reports
  it, so one bad send does not block every send behind it. Any other answer, as a 404 from an endpoint the Cockpit does
  not have yet, keeps the send and holds the whole outbox for a short default, so the order is kept.
- **A large send stays a file.** A send can name a file on the device instead of holding a body. The outbox, one JSON
  file written again at every change, then keeps only the path, and the file is uploaded from disk with the same key,
  order and stops. A send whose file is gone is dropped and reported.
- **Nothing goes in the clear.** An address that is not https is refused before anything is sent, as in CockpitPairing;
  what waits is kept. A redirect is never followed: it is not a delivery.
- **An outbox that can't be read is never written over.** Nothing is sent or queued until it can be read; a corrupt file
  is moved aside and reported.
- **The key and the content never reach a log.** What the client reports for each send is its method, path, status,
  time taken and its own id. Never the key, a body or a reply.

## Where the key comes from

The app hands the client a key provider. An app paired through the Cockpit (CockpitPairing) gives its stored
`CockpitKey`; an app on the tailnet with no key yet gives none and is sent with its Origin only, as today. Every request
carries the Origin of the Cockpit's address; a key, when there is one, goes as `Authorization: Bearer`.

## Acceptance

- A send made offline is delivered when the Cockpit is reachable again, in order; a repeat of a Cockpit POST within 24
  hours is not done twice.
- The same send repeated after a lost answer carries the same idempotency key; a 2xx replay of it is delivered and
  logged as a replay.
- 409 (the same key still running) keeps the send queued and backs off.
- A changed or replaced body, or a different send under a waiting key, goes with a new key.
- 401/403 keeps the outbox and reports "needs pairing"; nothing more is sent until a new key.
- 429/503 with Retry-After holds sends until that time; no Retry-After holds for a short default.
- 400/413/415/422 drops that one send and reports it; the rest go out.
- Overlapping flushes send each item once.
- A failed read or save of the outbox is reported; a send whose save failed is not queued.
- A non-https address sends nothing; a redirect leaves the send queued.
- No log line, error or description contains the key or a body.
- The client builds for an app extension (no UIApplication) and on Linux.

## Not in it

Reading data from the Cockpit stays with each app (chat lists, builds, stats); pairing stays in CockpitPairing. The
client sends; it is the one place that decides what an answer means for a send.
