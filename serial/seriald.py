#!/usr/bin/env python3
"""Hold the SonicWave serial port open, log everything, send queued commands.

  seriald.py daemon [--port P] [--log L] [--sock S]
  seriald.py send 'printenv'     queue one command line
  seriald.py catch [seconds]     press Enter until the U-Boot prompt (default 900 s)
  seriald.py stop-catch | status | quit
"""
import argparse, collections, fcntl, json, os, re, select, socket, sys, time

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROMPT = b"(IPQ40xx) #"
LINUX_PROMPT = re.compile(rb"root@[^\r\n]{0,60}[#$] ?$")
KERNEL = re.compile(rb"Starting kernel|Booting Linux on")
CATCH_INTERVAL = 0.02  # stock sets bootdelay=0, window ~0.1 s

# At the U-Boot prompt only these exact commands pass. No run/boot/mw: they
# could hide or cause a write. U-Boot accepts abbreviations, so match exactly.
UBOOT_OK = {"help", "version", "printenv", "setenv", "tftpboot", "bootm", "ping",
            "md", "smeminfo", "sysinfo", "bdinfo", "iminfo", "echo", "reset", "nand"}
NAND_OK = {"info", "device", "bad", "read", "dump"}
# Refused everywhere, including a Linux shell (best effort there).
DENY = re.compile(
    r"fuse|save|erase|scrub|markbad|nand\s*write|nandwrite|flashcp|flash_|fw_setenv|sysupgrade|"
    r"firstboot|jffs2reset|\bsf\b|\bubi|\bmtd\s+(-\S+\s+)*(write|erase|unlock|fix)|"
    r"(of=|>\s*)/dev/(mtd|ubi)|(cp|tee|mv)\b.*/dev/(mtd|ubi)|nand\s+(write|torture|biterr|lock|unlock)", re.I)


def check(cmd, mode):
    """Return a refusal reason, or None when the command may be sent."""
    if any(ord(c) < 32 or ord(c) > 126 for c in cmd):
        return "control or non-ASCII character"
    if DENY.search(cmd):
        return "may write to flash"
    if mode == "linux" or not cmd.strip():
        return None
    for part in re.split(r"[;&|]+", cmd):
        w = part.split()
        if not w:
            continue
        if w[0] not in UBOOT_OK:
            return f"'{w[0]}' is not on the U-Boot allowlist (console state: {mode})"
        if w[0] == "nand" and (len(w) < 2 or w[1] not in NAND_OK):
            return "only read-only nand subcommands are allowed"
    return None


class Daemon:
    def __init__(self, port, log, sock):
        import serial
        self.serial, self.port, self.sockpath = serial, port, sock
        self.lock = open(sock + ".lock", "w")
        fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.log = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        self.bol, self.tail, self.mode = True, b"", "unknown"
        self.catch_until, self.next_enter, self.rx, self.last_rx = 0, 0, 0, None
        self.catch_buf, self.catch_result = b"", None
        self.queue, self.next_send = collections.deque(), 0
        self.ser = None
        if os.path.exists(sock):
            os.unlink(sock)
        self.srv = socket.socket(socket.AF_UNIX)
        self.srv.bind(sock)
        os.chmod(sock, 0o600)
        self.srv.listen(4)

    def stamp(self):
        t = time.time()
        return time.strftime("[%Y-%m-%d %H:%M:%S", time.localtime(t)) + ".%03d] " % (t % 1 * 1000)

    def note(self, msg):
        os.write(self.log, (("" if self.bol else "\n") + self.stamp() + "### " + msg + "\n").encode())
        self.bol = True

    def write_rx(self, data):
        out = b""
        # bytes.splitlines would also split on a lone CR, so drop CRs first
        for line in data.replace(b"\r", b"").replace(b"\0", b"<00>").splitlines(True):
            out += (self.stamp().encode() if self.bol else b"") + line
            self.bol = line.endswith(b"\n")
        os.write(self.log, out)

    def open(self):
        s = self.serial.Serial()
        s.port, s.baudrate, s.timeout, s.exclusive = self.port, 115200, 0, True
        s.xonxoff = s.rtscts = s.dsrdtr = False
        s.open()
        self.ser = s
        self.note(f"port open {self.port} 115200 8N1")

    def end_catch(self, result):
        self.catch_until, self.catch_result = 0, result
        self.note("catch: " + result)

    def received(self, data):
        self.rx += len(data)
        self.last_rx = time.time()
        self.write_rx(data)
        self.tail = (self.tail + data)[-400:]
        # last event in the stream decides the console state
        found = [(self.tail.rfind(PROMPT), "uboot")]
        found += [(m.start(), "booting") for m in KERNEL.finditer(self.tail)]
        m = LINUX_PROMPT.search(self.tail)
        if m:
            found.append((m.start(), "linux"))
        pos, mode = max(found)
        if pos >= 0 and mode != self.mode:
            self.mode = mode
            self.note("console state: " + mode)
        if self.catch_until:
            self.catch_buf = (self.catch_buf + data)[-400:]
            if PROMPT in self.catch_buf:
                self.end_catch("U-Boot prompt reached")
            elif KERNEL.search(self.catch_buf):
                self.end_catch("MISSED, kernel started")

    def request(self, r):
        op = r.get("op")
        if op == "send":
            why = check(r["cmd"], self.mode)
            if why:
                self.note(f"REFUSED {r['cmd']!r}: {why}")
                return {"ok": False, "error": why}
            if self.catch_until:
                return {"ok": False, "error": "catch mode is active"}
            self.queue.append(r["cmd"])
        elif op == "catch":
            self.catch_until = time.time() + r.get("seconds", 900)
            self.catch_buf, self.catch_result, self.next_enter = b"", None, 0
            self.note("catch: armed, sending Enter every %g s" % CATCH_INTERVAL)
        elif op == "stop-catch":
            if self.catch_until:
                self.end_catch("stopped by request")
        elif op == "quit":
            self.note("daemon stopping")
            self.quit = True
        elif op != "status":
            return {"ok": False, "error": "unknown op"}
        return {"ok": True, "port_open": self.ser is not None, "state": self.mode,
                "catching": bool(self.catch_until), "catch_result": self.catch_result,
                "rx_tail": self.tail[-24:].hex(" "),
                "rx_bytes": self.rx, "queued": len(self.queue),
                "last_rx_age_s": self.last_rx and round(time.time() - self.last_rx, 1)}

    def client(self):
        c, _ = self.srv.accept()
        with c:
            c.settimeout(1)
            try:
                c.sendall(json.dumps(self.request(json.loads(c.recv(8192)))).encode())
            except (OSError, ValueError, KeyError, TypeError) as e:
                self.note(f"bad request: {e}")

    def run(self):
        self.quit, retry, warned = False, 0, False
        while not self.quit:
            now = time.time()
            if self.ser is None and now >= retry:
                try:
                    self.open()
                    warned = False
                except (OSError, self.serial.SerialException) as e:
                    if not warned:
                        self.note(f"cannot open port, retrying: {e}")
                    warned, retry = True, now + 2
            fds = [self.srv] + ([self.ser] if self.ser else [])
            ready = select.select(fds, [], [], 0.005 if self.catch_until else 0.05)[0]
            if self.srv in ready:
                self.client()
            if self.ser is None:
                continue
            try:
                if self.ser in ready:
                    data = self.ser.read(4096)
                    if data:
                        self.received(data)
                now = time.time()
                if self.catch_until:
                    if now > self.catch_until:
                        self.end_catch("timed out")
                    elif now >= self.next_enter:
                        self.ser.write(b"\r")
                        self.next_enter = now + CATCH_INTERVAL
                elif self.queue and now >= self.next_send:
                    cmd = self.queue.popleft()
                    why = check(cmd, self.mode)  # state may have changed since queueing
                    if why:
                        self.note(f"REFUSED {cmd!r}: {why}")
                    else:
                        self.note(f"send: {cmd}")
                        self.ser.write(cmd.encode() + b"\r")
                        self.next_send = now + 0.5
            except (OSError, self.serial.SerialException) as e:
                self.note(f"port lost: {e}")
                self.ser.close()
                self.ser, self.mode, retry = None, "unknown", time.time() + 1
        os.unlink(self.sockpath)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("op", choices=["daemon", "send", "catch", "stop-catch", "status", "quit"])
    p.add_argument("arg", nargs="?")
    p.add_argument("--port", default="/dev/ttyUSB0")
    p.add_argument("--log", default=BASE + "/logs/serial.log")
    p.add_argument("--sock", default=BASE + "/serial/serial.sock")
    a = p.parse_args()
    if a.op == "daemon":
        return Daemon(a.port, a.log, a.sock).run()
    r = {"op": a.op}
    if a.op == "send":
        r["cmd"] = a.arg or ""
    if a.op == "catch" and a.arg:
        r["seconds"] = float(a.arg)
    c = socket.socket(socket.AF_UNIX)
    c.settimeout(5)
    c.connect(a.sock)
    c.sendall(json.dumps(r).encode())
    reply = json.loads(c.recv(8192))
    print(json.dumps(reply))
    return 0 if reply["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
