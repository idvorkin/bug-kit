# Reports do not pile up forever

Bead bug-4w0. From the bug-kit review of 2026-12-14, finding 9, approved by Igor the same day.

## Summary

Nothing on the device, in iCloud or on the Mac was ever pruned except session logs no report names. Every report's
folder (screenshot, copied session log, clips) and its index line stayed on the device for good, and errors on screen
file a report by themselves. The Mac's reader listed every report ever uploaded on every five-minute poll.

## Goals

- On the device, a report is kept until iCloud has confirmed it, and for 30 days after it was saved; then its folder
  and its index line go. A report not yet confirmed is never pruned, however old.
- The Mac's reader asks iCloud only for reports uploaded since its last good poll, not for all of them.

## Non-goals

- Deleting records from iCloud (a follow-up: the Mac's copy would be the only one left).
- Reports in apps without iCloud delivery, and reports saved before an app opted in: they stay until the cable pull,
  as today, because nothing confirms they left the device.
- The Mac's inbox and the listener's state.

## What happens

- **On the device, at launch:** reports whose iCloud upload was confirmed (the server acknowledged the save) and that
  were saved more than 30 days ago lose their folder and their line in the report index. The log has one
  `bug_reports_pruned` line with the count and the bytes freed, also when nothing went. Their session logs then fall
  under the usual log retention: a log no remaining report names goes after 30 days.
- A report whose upload is pending, failed, skipped or never tried is kept, at any age.
- An index line the app cannot read is kept as it is.
- A report saved while the prune runs is never lost.
- **On the Mac:** each poll asks iCloud for reports uploaded since the last poll that finished without a failure,
  less an hour's margin. The first poll asks for all of them. A poll that fails on any report does not move that
  point, so the next poll asks again from the last good one. When iCloud cannot
  answer by upload time (the container has no index for it), the reader asks for all of them, as today, and says so
  once in that poll's events (`cloudkit_query_by_date_unavailable`).

## Acceptance criteria

- **Given** a report confirmed in iCloud and saved 31 days ago, and one confirmed and saved 29 days ago **When** the
  app launches **Then** the first one's folder and index line are gone and the second's are kept.
- **Given** a report saved 90 days ago whose upload never succeeded **When** the app launches **Then** it is kept.
- **Given** the Mac's reader finished a good poll at 10:00 **When** it polls at 10:05 **Then** it asks only for
  reports uploaded since 09:00.
- **Given** the 10:05 poll failed on one report **When** the reader polls at 10:10 **Then** it still asks from 09:00.
- **Given** iCloud refuses a query by upload time **Then** the reader lists everything and logs that once.
