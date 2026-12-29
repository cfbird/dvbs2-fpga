#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
import os, socket, struct, subprocess, sys, tempfile, time


def crc8(data):
    c = 0
    for b in data:
        c ^= b
        for _ in range(8):
            c = ((c << 1) ^ (0xD5 if c & 0x80 else 0)) & 255
    return c


def frame(number, data, passes=25):
    assert len(data) == 188
    h = bytearray([0xE0, 0, 0x05, 0xE0, 0x05, 0xE0, 0x47, 0, 0])
    h.append(crc8(h))
    payload = bytes(h) + data
    words = []
    for at in range(0, len(payload), 2):
        pair = payload[at:at + 2]
        first = int(at == 0)
        ended = int(at + 2 >= len(payload))
        second = int(len(pair) == 2)
        b0 = pair[0]
        b1 = pair[1] if second else 0
        words.append((1 << 28) | (first << 27) | (ended << 26) |
                     (second << 25) | (number << 16) | (b0 << 8) | b1)
    words.append((2 << 28) | (1 << 27) | (1 << 26) | (passes << 16) | number)
    return words


def demonstration():
    p1 = bytearray([0x47]) + bytearray((i * 3 + 1) & 255 for i in range(1, 188))
    p2 = bytearray([crc8(p1[1:])]) + bytearray((i * 5 + 2) & 255 for i in range(1, 188))
    words = frame(7, p1) + frame(8, p2)
    cut = [(1 << 28) | (1 << 27) | (1 << 25) | (9 << 16) | 0x1234,
           (1 << 28) | (1 << 25) | (9 << 16) | 0x5678]
    stream = b''.join(struct.pack('<I', w) for w in words + cut + [0x50000009])
    ts = bytes(p1 + bytearray([0x47]) + p2[1:])
    return stream, ts


def run(binary, data, output=None, pipe=False):
    args = [binary, '-' if pipe else data, output or '-']
    if pipe:
        p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        for b in data:
            p.stdin.write(bytes([b]))
        p.stdin.close()
        out, err = p.stdout.read(), p.stderr.read().decode()
        rc = p.wait()
    else:
        with open(data, 'rb') as f:
            p = subprocess.run(args, stdin=f, capture_output=True)
        out, err, rc = p.stdout, p.stderr.decode(), p.returncode
    return rc, out, err


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--generate':
        with open(sys.argv[2], 'wb') as f:
            f.write(demonstration()[0])
        return 0
    binary = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else './dvb_stream')
    stream, expected = demonstration()
    with tempfile.TemporaryDirectory() as d:
        source = os.path.join(d, 'words.bin')
        with open(source, 'wb') as f:
            f.write(stream)
        rc, out, err = run(binary, source)
        assert rc == 0 and out == expected, (rc, len(out), err)
        assert 'frames 2 ' in err and 'abort 1' in err and 'packets 2 ' in err, err
        rc, piped, err = run(binary, stream, pipe=True)
        assert rc == 0 and piped == expected, (rc, len(piped), err)

        receiver = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        receiver.bind(('127.0.0.1', 0)); receiver.settimeout(2)
        destination = 'udp://127.0.0.1:%d' % receiver.getsockname()[1]
        rc, out, err = run(binary, source, destination)
        assert rc == 0 and not out, (rc, err)
        packets = [receiver.recv(2048), receiver.recv(2048)]
        assert b''.join(packets) == expected and all(len(p) == 188 for p in packets)
        receiver.close()

        partial = stream[:20]
        rc, out, err = run(binary, partial, pipe=True)
        assert rc == 0 and not out and 'final' in err, (rc, out, err)
        rc, out, err = run(binary, stream + b'\x01\x02', pipe=True)
        assert rc == 1 and 'trailing bytes' in err, (rc, err)

        p = subprocess.Popen([binary, '-'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        p.stdin.write(struct.pack('<I', 0x40000000)); p.stdin.flush()
        time.sleep(1.25)
        p.stdin.close(); err = p.stderr.read().decode(); rc = p.wait()
        assert rc == 0 and 'status 1.0 s:' in err and 'final' in err, err
    print('PASS: file, bytewise pipe, UDP, abort, EOF-cut frame, trailing bytes, one-second status')
    return 0


if __name__ == '__main__':
    sys.exit(main())
