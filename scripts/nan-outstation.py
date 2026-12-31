#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""A scripted outstation whose analog input is not a finite number.

    nan-outstation.py [port]

Not a reference implementation: a fixed peer for one check of scripts/smoke.sh.
It answers every READ with one g30v5 point, index 0, whose value is NaN, and
every other request with a null response (IEEE 1815-2012: link frames 9.2.4,
transport header 8.2, application header 4.2.2). A master's result document
cannot carry NaN as JSON, so the adapter must fail the operation (exit 1, ok
false) instead of printing no document, a line that is no JSON, or null as if
the read had succeeded.

Link address 1024, master 1. No link confirms, no unsolicited responses, no
confirm asked for. Serves one connection after another until it is stopped.
"""

import socket
import struct
import sys


def crc(data):
    """CRC-16/DNP (IEEE 1815-2012 9.2.4.1.6, Annex E), little-endian on the wire."""
    c = 0
    for b in data:
        c ^= b
        for _ in range(8):
            c = (c >> 1) ^ 0xA6BC if c & 1 else c >> 1
    return struct.pack("<H", c ^ 0xFFFF)


def frame(ctrl, user):
    """A link frame from 1024 to 1 with its CRCs."""
    header = bytes([0x05, 0x64, 5 + len(user), ctrl]) + struct.pack("<HH", 1, 1024)
    out = header + crc(header)
    for i in range(0, len(user), 16):
        out += user[i : i + 16] + crc(user[i : i + 16])
    return out


def read_exactly(conn, n):
    data = b""
    while len(data) < n:
        chunk = conn.recv(n - len(data))
        if not chunk:
            raise ConnectionError("closed")
        data += chunk
    return data


def read_frame(conn):
    """(link control octet, user data without CRCs) of the next frame."""
    while read_exactly(conn, 1) != b"\x05":
        pass
    if read_exactly(conn, 1) != b"\x64":
        return None, b""
    rest = read_exactly(conn, 8)
    n = rest[0] - 5
    raw = read_exactly(conn, n + 2 * ((n + 15) // 16))
    user = b"".join(raw[i : i + 16] for i in range(0, len(raw), 18))
    return rest[1], user


def serve(conn):
    tseq = 0
    while True:
        ctrl, user = read_frame(conn)
        if ctrl is None:
            continue
        function = ctrl & 0x0F
        if function == 9:  # REQUEST_LINK_STATUS: LINK_STATUS
            conn.sendall(frame(0x0B, b""))
            continue
        if function == 0:  # RESET_LINK_STATES: ACK
            conn.sendall(frame(0x00, b""))
            continue
        if function not in (3, 4) or len(user) < 3:
            continue
        app_seq, app_function = user[1] & 0x0F, user[2]
        if app_function == 0:  # CONFIRM
            continue
        if function == 3:  # CONFIRMED_USER_DATA: ACK it first
            conn.sendall(frame(0x00, b""))
        objects = b""
        if app_function == 1:  # READ: g30v5, start-stop 0..0, ONLINE, NaN
            objects = bytes([30, 5, 0x00, 0, 0, 0x01]) + struct.pack("<f", float("nan"))
        apdu = bytes([0xC0 | app_seq, 0x81, 0x00, 0x00]) + objects
        conn.sendall(frame(0x44, bytes([0xC0 | tseq]) + apdu))
        tseq = (tseq + 1) & 0x3F


def main(argv):
    port = int(argv[0]) if argv else 20000
    with socket.create_server(("", port)) as server:
        print(f"listening on {port}", file=sys.stderr, flush=True)
        while True:
            conn, _ = server.accept()
            with conn:
                try:
                    serve(conn)
                except (ConnectionError, OSError):
                    pass


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
