"""Run a control and file session against the production Linux VRC1 workers."""
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import zlib

HEADER = struct.Struct("<4sHHIIQII")


def read_exact(fd, count):
    result = bytearray()
    while len(result) < count:
        piece = os.read(fd, count - len(result))
        if not piece:
            raise EOFError("Truncated VRC1 response")
        result.extend(piece)
    return bytes(result)


class Lane:
    def __init__(self, mount, first):
        self.input = os.open(mount / f"ep{first}", os.O_RDONLY)
        self.output = os.open(mount / f"ep{first + 1}", os.O_WRONLY)
        self.request_id = 0

    def send(self, op, params, replay=False, rejected=False):
        if not replay:
            self.request_id += 1
        body = json.dumps(params).encode()
        os.write(self.output, HEADER.pack(b"VRC1", 1, 1, op, 0, self.request_id,
                                          len(body), zlib.crc32(body)))
        os.write(self.output, body)
        magic, ver, kind, echo, status, seq, length, crc = HEADER.unpack(read_exact(self.input, 32))
        assert (magic, ver, kind, echo, seq) == (b"VRC1", 1, 2, op, self.request_id)
        data = read_exact(self.input, length)
        assert zlib.crc32(data) == crc and bool(status) == rejected, data[:100]
        return data


def run(binary, root):
    storage = root / "recordings"
    storage.mkdir()
    for ep in range(3, 7):
        os.mkfifo(root / f"ep{ep}")
    content = bytes(range(256)) * 1200
    for i in range(34):
        (storage / f"run-{i:02d}.vri").write_bytes(content)
    (storage / "unfinished.vri.partial").write_bytes(content)
    (storage / "link.vri").symlink_to(storage / "run-00.vri")
    with subprocess.Popen([binary, root, storage], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as daemon:
        assert daemon.stdout.readline() == b"ready\n"
        try:
            control, files = Lane(root, 3), Lane(root, 5)
            hello = dict(minimumVersion=1, maximumVersion=1, clientID="fixture")
            cap = json.loads(control.send(1, hello))
            auth = dict(session=cap["session"])
            control.send(2, auth, rejected=True)
            control.send(10, dict(**auth, captureID="camera", frames=10), rejected=True)
            assert json.loads(files.send(1, hello)) == cap
            listing = json.loads(files.send(20, dict(**auth, cursor=0)))
            tail = json.loads(files.send(20, dict(**auth, cursor=listing["nextCursor"])))
            items = listing["items"] + tail["items"]
            assert len(items) == 34 and tail["nextCursor"] is None
            entry = items[0]
            req = dict(**auth, fileID=entry["id"])
            files.send(22, req, rejected=True)
            result = bytearray()
            while len(result) < entry["size"]:
                args = dict(**req, offset=len(result), length=min(cap["maxChunkBytes"], entry["size"]-len(result)))
                chunk = files.send(21, args)
                assert files.send(21, args, replay=True) == chunk
                result.extend(chunk)
                # Independent control requests stay responsive during the transfer.
                assert json.loads(control.send(1, hello))["session"] == auth["session"]
            assert result == content
            assert json.loads(files.send(22, req))["sha256"] == hashlib.sha256(content).hexdigest()
            files.send(21, dict(**req, offset=0, length=512))
            (storage / entry["name"]).write_bytes(b"changed")
            files.send(21, dict(**req, offset=512, length=128), rejected=True)
        finally:
            daemon.stdin.close()
            daemon.wait(timeout=3)


with tempfile.TemporaryDirectory() as directory:
    run(sys.argv[1], Path(directory))
