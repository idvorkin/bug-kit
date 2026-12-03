#!/usr/bin/env python3
"""Follow the listener's inbox for inbox-monitor.sh, through a shortened, replaced or rewritten file (bug-5mh).

usage: inbox-follow.py <inbox> <checkpoint>

The checkpoint's first line is how many inbox lines were read; a second line, when there is one, holds the hashes of
the last ones read. Prints, per complete inbox line, `<lines read>\t<hash>\t<line>`, and `<lines read>\t-\t<hashes>`
when the place in the file is set without reading a line (at the start, and when the file changed under it).
`tail -f` can't do this: it stays on a replaced file, and reads a file cut in place again from the top.
"""

import hashlib
import os
import sys
import time

KEPT = 500
POLL_SECONDS = 0.5


def digest(line):
    return hashlib.sha256(line).hexdigest()[:16]


def place(lines, count, known):
    """How many of the file's lines were read already, given the count and the hashes of the last lines read."""
    if not known:  # a checkpoint from before hashes: only a file that is too short shows a change
        return count if count <= len(lines) else 0
    if count <= len(lines) and (count == 0 or digest(lines[count - 1]) == known[-1]):
        return count
    # Lines are only ever appended, so whatever follows the last line already read is new.
    for number in range(len(lines), 0, -1):
        if digest(lines[number - 1]) in known:
            return number
    return 0


def whole_lines(data):
    return data.split(b"\n")[:-1]


def emit(count, tag, text):
    sys.stdout.buffer.write(b"%d\t%s\t%s\n" % (count, tag.encode(), text))
    sys.stdout.buffer.flush()


def main(inbox, checkpoint):
    with open(checkpoint) as f:
        saved = f.read().splitlines()
    count, known = int(saved[0]), saved[1].split() if len(saved) > 1 else []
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
            start = place(lines, count, known)
            if first and not known:
                known = [digest(line) for line in lines[:start]][-KEPT:]
            if first or start != count:
                emit(start, "-", " ".join(known).encode())
            count, first, seen = start, False, look
            for line in lines[start:]:
                count += 1
                known = (known + [digest(line)])[-KEPT:]
                emit(count, known[-1], line)
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        main(sys.argv[1], sys.argv[2])
    except (BrokenPipeError, KeyboardInterrupt):
        os._exit(0)
