#!/usr/bin/env python3
"""Follow the listener's inbox for inbox-monitor.sh, through a shortened, replaced or rewritten file (bug-5mh).

usage: inbox-follow.py <inbox> <checkpoint>

The checkpoint is three lines: how many inbox lines were read, the ids of the last 500 lines read, and a hash of all the
lines read. While that hash still fits the file, only the lines after the count are looked at. When it doesn't, the file
was changed, and every line is looked at. A line is shown unless its id is remembered, wherever it is in the file. The
id is the bundle (or the app, when there is no bundle) and the key, as in the listener's delivery index; a line with no
key is known by its content. Only 500 ids are kept (more until a changed file was read to its end), counting every app's
lines, so a report older than that can be shown again after the file is rewritten: missing one is worse than repeating.

Prints `<lines read>\t<hash of them>\t<id>\t<line>` per line to show, and `<lines read>\t<hash of them>\t-\t<ids>` to
set the whole checkpoint: at the start, when the file changed, and when the end was reached.
`tail -f` can't do this: it stays on a replaced file, and reads a file cut in place again from the top.
"""

import hashlib
import json
import os
import sys
import time

KEPT = 500
POLL_SECONDS = 0.5


def line_id(line):
    try:
        record = json.loads(line)
    except (ValueError, RecursionError):
        record = None
    if isinstance(record, dict) and record.get("key"):
        line = json.dumps([record.get("bundle") or record.get("app"), record["key"]]).encode()
    return hashlib.sha256(line).hexdigest()[:16]


def hash_of(lines):
    return hashlib.sha256(b"".join(line + b"\n" for line in lines))


def whole_lines(data):
    return data.split(b"\n")[:-1]


def emit(count, read, tag, text):
    sys.stdout.buffer.write(b"%d\t%s\t%s\t%s\n" % (count, read.hexdigest().encode(), tag.encode(), text))
    sys.stdout.buffer.flush()


def main(inbox, checkpoint):
    with open(checkpoint) as f:
        saved = f.read().splitlines()
    count = int(saved[0])
    read_hash = saved[2] if len(saved) > 2 else ""  # none: a first run, or a checkpoint that is only a count
    known = dict.fromkeys(saved[1].split()) if read_hash else {}
    first = True
    seen = None  # the file, its size and its change time at the last look
    while True:
        try:
            with open(inbox, "rb") as f:
                stat = os.fstat(f.fileno())
                look = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
                lines = whole_lines(f.read()) if look != seen else None
        except FileNotFoundError:  # between a replace's two steps
            lines = None
        if lines is not None:
            start, read = count, hash_of(lines[:count])
            if count > len(lines) or (read_hash and read.hexdigest() != read_hash):
                start, read = 0, hash_of([])
            if not read_hash:
                known = dict.fromkeys([line_id(line) for line in lines[:start]][-KEPT:])
            if first or start != count:
                emit(start, read, "-", " ".join(known).encode())
            count, first, seen = start, False, look
            for line in lines[start:]:
                count += 1
                read.update(line + b"\n")
                name = line_id(line)
                show = name not in known
                known.pop(name, None)
                known[name] = None
                if show:
                    emit(count, read, name, line)
            read_hash = read.hexdigest()
            if count > start:
                known = dict.fromkeys(list(known)[-KEPT:])
                emit(count, read, "-", " ".join(known).encode())
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        main(sys.argv[1], sys.argv[2])
    except (BrokenPipeError, KeyboardInterrupt):
        os._exit(0)
