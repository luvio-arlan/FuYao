"""Test harness for FuYaoLocal. No listener or additional package is required."""
import os
import select
import struct
import subprocess
import sys
import time
from pathlib import Path


MAX = 2 * 1024 * 1024
MODEL = "Qwen3.5-4B-Q4_K_M"


def read_exact(stream, size, until):
    data = bytearray()
    while len(data) < size:
        wait = until - time.monotonic()
        if wait <= 0 or not select.select([stream], [], [], wait)[0]:
            raise TimeoutError("Runner did not respond")
        part = os.read(stream.fileno(), size - len(data))
        if not part:
            raise EOFError("Runner closed its output")
        data.extend(part)
    return bytes(data)


class Runner:
    def __init__(self, path, weights):
        self.path = Path(path).resolve(strict=True)
        self.weights = Path(weights).resolve(strict=True)
        self.process = None

    def receive(self, deadline):
        stream = self.process.stdout
        kind, size = struct.unpack(">cI", read_exact(stream, 5, deadline))
        if size > MAX:
            raise ValueError("Output frame exceeds limit")
        return kind, read_exact(stream, size, deadline)

    def __enter__(self):
        start = time.monotonic()
        self.process = subprocess.Popen([self.path, self.weights], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, bufsize=0)
        try:
            if self.receive(start + 90) != (b"H", b"FY01"):
                raise ValueError("Bad worker handshake")
            print(f"Loaded worker in {(time.monotonic() - start) * 1000:.1f} ms", file=sys.stderr)
            return self
        except BaseException:
            self.stop()
            raise

    def stop(self):
        if self.process is not None:
            self.process.stdin.close()
            self.process.stdout.close()
            try:
                self.process.wait(timeout=4)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
            self.process = None

    def __exit__(self, *_):
        self.stop()

    def request(self, payload):
        if not 0 < len(payload) <= MAX:
            raise ValueError("Invalid request size")
        stream = self.process.stdin
        block = memoryview(struct.pack(">cI", b"Q", len(payload)) + payload)
        while block:
            sent = stream.write(block)
            if not sent:
                raise EOFError("Runner stopped reading")
            block = block[sent:]
        until = time.monotonic() + 90
        if self.receive(until) != (b"S", b"200"):
            raise ValueError("Runner rejected the request")
        while True:
            kind, data = self.receive(until)
            if kind == b"E" and not data:
                return
            if kind != b"D":
                raise ValueError(f"Invalid runner frame {kind!r}")
            yield data
