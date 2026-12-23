"""One isolated test. Only child endpoints are ever signalled."""
import errno
import os
import secrets
import select
import signal
import socket
import subprocess
import sys
import time

SIGNAL_CASES = frozenset(("stall", "kill-a", "kill-b", "silent-a"))
NO_FORCE = os.environ.get("LAB_NO_FORCE") == "1"


class Peer:
    def __init__(self, binary, role, port):
        self.role = role
        self.pending = b""
        self.p = subprocess.Popen([binary, role, str(port)], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)

    def send(self, name):
        self.p.stdin.write(name.encode("ascii") + b"\n")

    def expect(self, token, timeout=10):
        deadline = time.monotonic() + timeout
        while True:
            if b"\n" not in self.pending:
                delay = deadline - time.monotonic()
                if delay <= 0 or not select.select([self.p.stdout], [], [], delay)[0]:
                    raise RuntimeError(f"{self.role}: timeout waiting for {token}")
                chunk = os.read(self.p.stdout.fileno(), 4096)
                if not chunk:
                    raise RuntimeError(f"{self.role}: stopped before {token}")
                self.pending += chunk
                continue
            line, self.pending = self.pending.split(b"\n", 1)
            if not line.startswith(b"LAB "):
                continue  # Network.framework diagnostics are intentionally not exported.
            if token == "RSS" and line.startswith(b"LAB RSS ") and line[8:].isdigit():
                return int(line[8:]) / (1024 * 1024)
            if line != b"LAB " + token.encode("ascii"):
                label = line[4:].decode("ascii", errors="ignore")
                if not label.replace("_", "").isalpha() or len(label) > 32:
                    label = "invalid event"
                raise RuntimeError(f"{self.role}: expected {token}, got {label}")
            return

    def ended(self, expected="CLOSED"):
        self.expect(expected)
        if self.p.wait(timeout=2) != 0:
            raise RuntimeError(f"{self.role}: abnormal exit")

    def pause(self):
        if NO_FORCE:
            raise RuntimeError("signal disabled")
        self.p.send_signal(signal.SIGSTOP)
        _, status = os.waitpid(self.p.pid, os.WUNTRACED)
        if not os.WIFSTOPPED(status):
            raise RuntimeError(f"{self.role}: failed to pause")

    def peak(self):
        self.send("peak")
        return self.expect("RSS")

    def kill(self):
        if NO_FORCE:
            raise RuntimeError("signal disabled")
        if self.p.poll() is None:
            self.p.kill()
        self.p.wait(timeout=3)
        self.p.stdin.close()
        self.p.stdout.close()


def soak(a, b, seconds):
    # Store aggregates only. A round covers process pipes, transport, decoding, and
    # the in-memory sink. It is not a measure of input-to-display latency.
    start = previous = time.monotonic()
    rounds = last = slow = 0
    longest = 0.0
    low = high = None
    while time.monotonic() - start < seconds:
        sent = time.monotonic()
        a.send("round")
        b.expect("HELD")
        b.expect("ROUND")
        elapsed = (time.monotonic() - sent) * 1000
        slow += elapsed > 100
        longest = max(elapsed, longest)
        rounds += 1
        time.sleep(0.05)
        now = time.monotonic()
        if now - previous >= 60:
            completed = rounds - last
            low = completed if low is None else min(low, completed)
            high = completed if high is None else max(high, completed)
            previous, last = now, rounds
            print(f"PROGRESS {int(now - start)} {rounds}", flush=True)
    duration = time.monotonic() - start
    if rounds < 1:
        raise RuntimeError("no completed rounds")
    print(f"METRIC soak_rounds {rounds} count")
    print(f"METRIC soak_elapsed {duration:.3f} s")
    print(f"METRIC soak_max_round {longest:.3f} ms")
    print(f"METRIC soak_rounds_over_100ms {slow} count")
    if low is not None:
        print(f"METRIC soak_min_full_minute {low} rounds")
        print(f"METRIC soak_max_full_minute {high} rounds")
    for peer in (a, b):
        print(f"METRIC soak_{peer.role}_peak_rss {peer.peak():.2f} MiB")
    a.send("stop")
    a.ended()
    b.ended()


def loopback_port():
    # Port 0 puts the listener in macOS's outbound ephemeral range. A
    # connection can take that port between our probe and B's TCP listen.
    # Use a separate test range and check both transports before launching.
    for _ in range(32):
        port = 21000 + secrets.randbelow(5000)
        addr = ("127.0.0.1", port)
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp, socket.socket() as tcp:
                udp.bind(addr)
                tcp.bind(addr)
                return port
        except OSError as error:
            if error.errno != errno.EADDRINUSE:
                raise
    raise RuntimeError("no free loopback test port")


def play(binary, scenario, seconds):
    if NO_FORCE and scenario in SIGNAL_CASES:
        print("SKIP: --no-force excludes " + scenario)
        sys.exit(77)
    port = loopback_port()
    code = f"{secrets.randbelow(1_000_000):06}"
    b = Peer(binary, "B", port)
    a = None
    try:
        b.send(code)
        b.expect("LISTENING")
        a = Peer(binary, "A", port)
        a.send(code)
        a.expect("ACTIVE")
        b.expect("ACTIVE")
        if scenario == "soak":
            soak(a, b, seconds)
        elif scenario == "stall":
            # A temporary receiver stall should not reorder button, key, and release events.
            b.pause()
            for _ in range(6):
                a.send("round")
            time.sleep(0.30)
            b.p.send_signal(signal.SIGCONT)
            for _ in range(6):
                b.expect("HELD")
                b.expect("ROUND")
            a.send("stop")
            a.ended()
            b.ended()
        else:
            a.send("hold")
            b.expect("HELD")
            start = time.monotonic()
            if scenario == "kill-a":
                a.kill()
                b.expect("RELEASED")
                b.ended()
            elif scenario == "kill-b":
                b.kill()
                a.ended()
            elif scenario == "silent-a":
                a.pause()
                b.expect("RELEASED")
                b.ended("SILENCE")
            elif scenario == "expired":
                b.send("freeze")
                b.expect("FROZEN")
                a.send("release")
                a.ended("SILENCE")
                # If stale data was delivered after the deadline we'd get ROUND instead.
                b.expect("RELEASED")
                b.ended("SILENCE")
            elif scenario == "backlog":
                a.send("burst")
                a.ended("QUEUE_LIMIT")
                b.expect("RELEASED")
                b.ended()
            else:
                raise RuntimeError("unknown scenario")
            print(f"METRIC fault_to_exit {(time.monotonic() - start) * 1000:.1f} ms")
    finally:
        if NO_FORCE:
            # ProcessPeer exits on EOF. Close both control channels before
            # waiting and continue to drain output until the peers exit.
            peers = (a, b) if a else (b,)
            for peer in peers:
                peer.p.stdin.close()
                peer.p.stdin = None
            for peer in peers:
                peer.p.communicate()
        else:
            if a:
                a.kill()
            b.kill()
    print("PASS: two processes, loopback TLS, " + scenario)


if __name__ == "__main__":
    try:
        play(sys.argv[1], sys.argv[2], float(sys.argv[3]))
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print("FAIL:", error if isinstance(error, RuntimeError) else type(error).__name__)
        sys.exit(1)
