#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Block list download test for RuDDI OS in QEMU.

Boots the qemu-aarch64 image (development or release build) and makes it
download a block list over HTTPS the way a real device does: ruddi-listc
runs the image's curl, which looks the name up through the device's own
lookup path (/etc/nsswitch.conf, /etc/resolv.conf, ruddi-dnsd). The host
plays the internet:

  - a DNS server that ruddi-dnsd uses as its upstream. It answers the list's
    name (lists.example.com) with QEMU's host address and refuses the rest;
  - an HTTPS server with a certificate from a throwaway test CA, serving a
    generated list (or --list FILE).

In the guest the test CA is added to a copy of the CA bundle that is mounted
over the image's one, and the upstream, the list and a rebinding exception
for the list's name (its address is private) go into the config with
`ruddictl config apply`. Nothing else is changed. The guest is driven over a
root debug shell on hvc0 (systemd.debug_shell), so release builds work too.

0.1.0-rc.2 failed this test the way it failed on a Pi: systemd-resolved sat
in the lookup path, checked DNSSEC on dnsd's answers and refused them.

Usage: tools/list-download-qemu.py [--images output/qemu-aarch64/images]
                                   [--work DIR] [--list FILE]
       tools/list-download-qemu.py --self-test   # host side only (tools/check.sh)
Needs qemu-system-aarch64 and openssl on the host. Exit status 0 on success.
"""

import argparse
import base64
import functools
import glob
import http.server
import os
import re
import select
import shutil
import socket
import socketserver
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time

NAME = "lists.example.com"
BLOCKED = "ads.ruddi-test.example"
LIST_NAME = "download-test"
LOGIN_TIMEOUT = 420  # first boot under TCG, with mkfs of /data
DOWNLOAD_TIMEOUT = 300


class Fail(Exception):
    pass


def wire_name(name):
    return b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0"


def dotted(wire):
    out, i = [], 0
    while i < len(wire) and wire[i]:
        out.append(wire[i + 1 : i + 1 + wire[i]].decode(errors="replace"))
        i += 1 + wire[i]
    return ".".join(out) or "."


class Upstream:
    """DNS on 127.0.0.1: NAME A is QEMU's host, NAME AAAA has no data,
    every other question is refused."""

    def __init__(self):
        self.asked = []
        handler = self

        class U(socketserver.BaseRequestHandler):
            def handle(self):
                data, sock = self.request
                reply = handler.answer(data)
                if reply:
                    sock.sendto(reply, self.client_address)

        class T(socketserver.BaseRequestHandler):
            def handle(self):
                head = self.request.recv(2)
                if len(head) < 2:
                    return
                (n,) = struct.unpack(">H", head)
                data = b""
                while len(data) < n:
                    more = self.request.recv(n - len(data))
                    if not more:
                        return
                    data += more
                reply = handler.answer(data)
                if reply:
                    self.request.sendall(struct.pack(">H", len(reply)) + reply)

        class UDP(socketserver.ThreadingMixIn, socketserver.UDPServer):
            daemon_threads = True

        class TCP(socketserver.ThreadingMixIn, socketserver.TCPServer):
            daemon_threads = True
            allow_reuse_address = True

        self.udp = UDP(("127.0.0.1", 0), U)
        self.port = self.udp.server_address[1]
        self.tcp = TCP(("127.0.0.1", self.port), T)
        for srv in (self.udp, self.tcp):
            threading.Thread(target=srv.serve_forever, daemon=True).start()

    def answer(self, q):
        if len(q) < 17:
            return None
        i = 12
        while i < len(q) and q[i]:
            i += 1 + q[i]
        qname, (qtype,) = q[12 : i + 1], struct.unpack(">H", q[i + 1 : i + 3])
        self.asked.append((qname, qtype))
        ours = qname.lower() == wire_name(NAME)
        flags = 0x8000 | (q[2] & 0x79) << 8 | 0x0080 | (0 if ours else 5)  # QR, RD, RA, REFUSED
        if ours:
            flags |= 0x0400  # AA
        an = 1 if ours and qtype == 1 else 0
        out = q[:2] + struct.pack(">HHHHH", flags, 1, an, 0, 0) + q[12 : i + 5]
        if an:
            out += b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 60, 4) + bytes([10, 0, 2, 2])
        return out


class ListServer:
    def __init__(self, work, root):
        self.requests = []
        server = self

        class H(http.server.SimpleHTTPRequestHandler):
            def log_message(self, fmt, *a):
                server.requests.append(fmt % a)

        self.httpd = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0), functools.partial(H, directory=root)
        )
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(os.path.join(work, "srv.pem"), os.path.join(work, "srv.key"))
        self.httpd.socket = ctx.wrap_socket(self.httpd.socket, server_side=True)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()


def make_pki(work):
    def run(*args):
        subprocess.run(["openssl", *args], check=True, cwd=work, capture_output=True)

    ec = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes"]
    run("req", "-x509", *ec, "-keyout", "ca.key", "-out", "ca.pem", "-days", "2",
        "-subj", "/CN=RuDDI list download test CA",
        "-addext", "basicConstraints=critical,CA:TRUE",
        "-addext", "keyUsage=critical,keyCertSign")
    run("req", *ec, "-keyout", "srv.key", "-out", "srv.csr", "-subj", "/CN=" + NAME)
    with open(os.path.join(work, "srv.ext"), "w") as f:
        f.write("subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n" % NAME)
    run("x509", "-req", "-in", "srv.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
        "-CAcreateserial", "-out", "srv.pem", "-days", "2", "-extfile", "srv.ext")


class Guest:
    def __init__(self, images, work):
        imgs = glob.glob(os.path.join(images, "ruddi-os-v*.img"))
        if len(imgs) != 1:
            raise Fail("expected one ruddi-os-v*.img in %s, found %d" % (images, len(imgs)))
        self.image = imgs[0]
        disk = os.path.join(work, "disk.img")
        shutil.copyfile(self.image, disk)
        os.truncate(disk, 1 << 30)
        self.serial = os.path.join(work, "serial.log")
        sock = os.path.join(work, "hvc.sock")
        cmdline = open(os.path.join(images, "cmdline-a.txt")).read().strip()
        cmdline += " systemd.debug_shell=/dev/hvc0"
        self.qemu = subprocess.Popen(
            ["qemu-system-aarch64", "-M", "virt", "-cpu", "cortex-a53", "-smp", "2",
             "-m", "512", "-display", "none", "-monitor", "none", "-no-reboot",
             "-serial", "file:" + self.serial,
             "-kernel", os.path.join(images, "Image"), "-append", cmdline,
             "-drive", "file=%s,if=virtio,format=raw" % disk,
             "-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0",
             "-device", "virtio-rng-pci", "-device", "virtio-serial-pci",
             "-chardev", "socket,id=hvc,path=%s,server=on,wait=off" % sock,
             "-device", "virtconsole,chardev=hvc"],
            stdout=open(os.path.join(work, "qemu.out"), "wb"), stderr=subprocess.STDOUT)
        for _ in range(100):
            if os.path.exists(sock):
                break
            time.sleep(0.1)
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(sock)
        self.log = open(os.path.join(work, "hvc.log"), "wb")
        self.buf = b""
        self.n = 0

    def wait_login(self):
        start = time.time()
        while time.time() - start < LOGIN_TIMEOUT:
            if self.qemu.poll() is not None:
                raise Fail("QEMU stopped during boot")
            if os.path.exists(self.serial) and b"login:" in open(self.serial, "rb").read():
                return time.time() - start
            time.sleep(2)
        raise Fail("no login prompt after %d s" % LOGIN_TIMEOUT)

    def wait_shell(self):
        """The debug shell can start again while the system comes up (a
        command typed then is lost): ask until one answers."""
        for _ in range(12):
            try:
                self.run("true", timeout=10)
                return
            except Fail:
                self.sock.sendall(b"\n")
        raise Fail("the debug shell on hvc0 does not answer")

    def _pump(self, seconds):
        r, _, _ = select.select([self.sock], [], [], seconds)
        if r:
            d = self.sock.recv(65536)
            self.buf += d
            self.log.write(d)
            self.log.flush()

    def run(self, command, timeout=120):
        """Runs a command in the debug shell and returns its output. The
        markers are quoted, so the shell's echo of the command line does not
        match them."""
        self.n += 1
        b, e = "LB%d" % self.n, "LE%d" % self.n
        self.buf = b""
        self.sock.sendall(("echo L''B%d; %s; echo L''E%d\n" % (self.n, command, self.n)).encode())
        end = time.time() + timeout
        while time.time() < end:
            text = self.buf.decode(errors="replace").replace("\r", "")
            m = re.search(r"(?m)^%s\n(.*?)^%s$" % (b, e), text, re.S)
            if m:
                return m.group(1)
            self._pump(1)
        raise Fail("no answer in %d s to: %s" % (timeout, command))

    def put(self, path, data):
        """Writes a file in the guest. The shell's line editor cuts lines at
        1024 bytes, so it goes over in base64 pieces."""
        b64 = base64.b64encode(data).decode()
        self.run(": > %s.b64" % path)
        for i in range(0, len(b64), 600):
            self.run("printf '%%s\\n' '%s' >> %s.b64" % (b64[i : i + 600], path))
        self.run("base64 -d %s.b64 > %s && rm %s.b64" % (path, path, path))

    def stop(self):
        self.qemu.kill()
        self.qemu.wait()


def guest_setup_script(ca, dns_port, url):
    return """set -e
printf '%%s\\n' '%s' > /run/test-ca.pem
cat /etc/ssl/certs/ca-certificates.crt /run/test-ca.pem > /run/test-ca-bundle.crt
mount --bind /run/test-ca-bundle.crt /etc/ssl/certs/ca-certificates.crt
ruddictl config show > /run/test.toml
sed -i -e '/^upstreams = \\[/,/^\\]/c upstreams = ["10.0.2.2:%d"]' \\
  -e 's|^rebinding_allow = .*|rebinding_allow = ["%s"]|' \\
  -e 's|^lists = \\[\\]|lists = [{ name = "%s", url = "%s", kind = "block" }]|' /run/test.toml
grep -E '^(upstreams|rebinding_allow|lists) ' /run/test.toml
ruddictl config apply /run/test.toml
""" % (ca.strip(), dns_port, NAME, LIST_NAME, url)


def self_test():
    """The host side without QEMU: the DNS answers and the HTTPS server."""
    import urllib.request

    work = tempfile.mkdtemp(prefix="ruddi-list-self-test-")
    try:
        make_pki(work)
        upstream = Upstream()

        def ask(name, qtype, tcp=False):
            q = struct.pack(">HHHHHH", 0x4242, 0x0100, 1, 0, 0, 0) + wire_name(name) + struct.pack(">HH", qtype, 1)
            if tcp:
                c = socket.create_connection(("127.0.0.1", upstream.port), timeout=3)
                c.sendall(struct.pack(">H", len(q)) + q)
                n = struct.unpack(">H", c.recv(2))[0]
                r = c.recv(n)
                c.close()
            else:
                c = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                c.settimeout(3)
                c.sendto(q, ("127.0.0.1", upstream.port))
                r = c.recv(512)
            return r[3] & 15, struct.unpack(">H", r[6:8])[0], r[-4:]

        checks = [
            ("A over UDP", ask(NAME, 1), (0, 1, bytes([10, 0, 2, 2]))),
            ("A over TCP", ask(NAME, 1, True), (0, 1, bytes([10, 0, 2, 2]))),
            ("AAAA: no data", ask(NAME, 28)[:2], (0, 0)),
            ("other names refused", ask("example.org", 1)[:2], (5, 0)),
        ]
        www = os.path.join(work, "www")
        os.makedirs(www)
        with open(os.path.join(www, "list.txt"), "w") as f:
            f.write("||%s^\n" % BLOCKED)
        lists = ListServer(work, www)
        ctx = ssl.create_default_context(cafile=os.path.join(work, "ca.pem"))
        ctx.check_hostname = False  # the name is not resolvable here; the CA is what counts
        body = urllib.request.urlopen("https://127.0.0.1:%d/list.txt" % lists.port, context=ctx).read()
        checks.append(("HTTPS serves the list", body, ("||%s^\n" % BLOCKED).encode()))
        failed = 0
        for what, got, want in checks:
            if got != want:
                print("FAIL: %s: expected %r, got %r" % (what, want, got))
                failed += 1
        print("list-download-qemu self-test: %d passed, %d failed" % (len(checks) - failed, failed))
        return 1 if failed else 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--images", default="output/qemu-aarch64/images")
    ap.add_argument("--work", help="keep the logs here (default: a temporary folder)")
    ap.add_argument("--list", help="serve this file instead of a generated list "
                    "(then only the download is checked)")
    ap.add_argument("--self-test", action="store_true", help="test the host side only, no QEMU")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    work = args.work or tempfile.mkdtemp(prefix="ruddi-list-test-")
    os.makedirs(work, exist_ok=True)
    www = os.path.join(work, "www")
    os.makedirs(www, exist_ok=True)
    path = os.path.join(www, "list.txt")
    if args.list:
        shutil.copyfile(args.list, path)
    else:
        with open(path, "w") as f:
            f.write("[Adblock Plus]\n! RuDDI OS list download test\n||%s^\n" % BLOCKED)
            for i in range(5000):
                f.write("||tracker-%d.ruddi-test.example^\n" % i)
    make_pki(work)
    upstream = Upstream()
    lists = ListServer(work, www)
    url = "https://%s:%d/list.txt" % (NAME, lists.port)
    guest = None
    try:
        guest = Guest(args.images, work)
        print("image %s" % os.path.basename(guest.image))
        print("login prompt after %.0f s" % guest.wait_login())
        guest.wait_shell()
        script = guest_setup_script(open(os.path.join(work, "ca.pem")).read(), upstream.port, url)
        guest.put("/run/list-test.sh", script.encode())
        print(guest.run("sh /run/list-test.sh").rstrip())
        print(guest.run("grep '^hosts:' /etc/nsswitch.conf").rstrip())
        start, out = time.time(), ""
        while time.time() - start < DOWNLOAD_TIMEOUT:
            out = guest.run("journalctl -u ruddi-lists --no-pager -o cat | grep -E '^%s: ' | tail -n 1" % LIST_NAME)
            if out.strip():
                break
            time.sleep(5)
        print(out.strip() or "(no download after %d s)" % DOWNLOAD_TIMEOUT)
        m = re.search(r"^%s: updated, (\d+) rules" % LIST_NAME, out, re.M)
        if not m or int(m.group(1)) == 0:
            print(guest.run("journalctl -u ruddi-lists -u systemd-resolved --no-pager -o cat | tail -n 25"))
            raise Fail("the list was not downloaded")
        if not args.list:
            verdict = guest.run("ruddi-listc query /data/lists/lists.rbl %s | head -n 1" % BLOCKED).strip()
            print(verdict)
            if verdict != "%s: BLOCKED" % BLOCKED:
                raise Fail("the downloaded list does not block %s" % BLOCKED)
        if not any("GET /list.txt" in r and " 200 " in r for r in lists.requests):
            raise Fail("the HTTPS server did not serve the list")
        print("PASS: %s rules downloaded over HTTPS through the device's own lookups" % m.group(1))
        return 0
    except Fail as e:
        asked = sorted({"%s %d" % (dotted(n), t) for n, t in upstream.asked})
        print("questions the upstream got: %s" % (", ".join(asked) or "none"))
        print("FAIL: %s (logs in %s)" % (e, work))
        return 1
    finally:
        if guest:
            guest.stop()


if __name__ == "__main__":
    sys.exit(main())
