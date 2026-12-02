# Cockpit client: address, key and outbox in one place (S6)

Igor, 2026-12-02 ("Do them all", Cockpit thread igor2-88g.1989): the apps each talk to the Cockpit their own way.
Context Grabber, Exercise Analyzer and Think a Card each build requests, decide what an answer means, and (two of
them) keep sends that could not go yet. They disagree: Exercise Analyzer's workout sends carry no key at all, Think a
Card's ledger sends one, and only Think a Card stops sending when the Cockpit refuses the key. This is the shared piece.

## What it does, as the person sees it

- **Nothing is lost offline.** A send made with no network, or while the Cockpit is down, waits and goes out when the
  Cockpit answers again, in the order it was made. Quitting the app does not lose it.
- **Nothing is sent twice.** A send that reached the Cockpit is not repeated, even when the answer was lost on the way
  back: every send carries its own idempotency key (`Idempotency-Key`), and a 409 for a repeat counts as delivered.
  The Cockpit honouring that key per endpoint is a Cockpit change, asked for with each app's adoption; until then a
  repeat after a lost answer can land twice, as it can today.
- **A refused key stops the sends, it does not spin.** When the Cockpit answers 401 or 403, the client stops sending,
  keeps what is waiting, and says the app needs pairing again. It starts again once the app has a new key.
- **A busy Cockpit is waited on.** A 429 or 503 with Retry-After holds the outbox until that time.
- **A send the Cockpit can never take is dropped, and said so.** A 400, 413, 415 or 422 removes that one send and reports
  it, so one bad send does not block every send behind it. Any other answer, as a 404 from an endpoint the Cockpit does
  not have yet, keeps the send and holds the whole outbox for a short default, so the order is kept.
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

- A send made offline is delivered when the Cockpit is reachable again, in order, and only once.
- The same send repeated after a lost answer carries the same idempotency key.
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
