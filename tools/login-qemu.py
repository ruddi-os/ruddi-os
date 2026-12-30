#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Signs in to RuDDI OS in QEMU as a person would, on the console and with a
real SSH client (ruddi-core, docs/login.md).

Boots the qemu-aarch64 build once, makes the first administrator over the web
API, and then checks who gets in where: right and wrong passwords, a read-only
account, a two-factor code, a key, SSH with and without passwords, the waits
after wrong tries, and all of it again after a restart.

Works with release and development images. Takes about five minutes.

Usage: tools/login-qemu.py [--work DIR] [--images output/qemu-aarch64/images]
Needs qemu-system-aarch64, ssh and ssh-keygen on the host.
Exit status 0 when every check passes.
"""

import argparse
import base64
import hashlib
import hmac
import http.client
import json
import os
import pty
import re
import select
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import time

BOOT_TIMEOUT = 420  # first boot under TCG, with mkfs of /data
PASSWORD = "correct horse battery"
LONG_NAME = "the.second-administrator_of.this-home-network"


class Fail(Exception):
    pass


class Terminal:
    """A program on a terminal of its own, and what it shows."""

    def __init__(self, cmd, log_path):
        self.log = open(log_path, "ab")
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.execvp(cmd[0], cmd)
        self.buf = b""
        self.pos = 0
        self.status = None

    def read(self, timeout):
        """False at the end."""
        r, _, _ = select.select([self.fd], [], [], max(timeout, 0))
        if not r:
            return True
        try:
            data = os.read(self.fd, 65536)
        except OSError:
            data = b""
        self.buf += data
        self.log.write(data)
        self.log.flush()
        return bool(data)

    def expect(self, pattern, timeout=60):
        rx = re.compile(pattern.encode())
        end = time.monotonic() + timeout
        while True:
            m = rx.search(self.buf, self.pos)
            if m:
                self.pos = m.end()
                return m
            left = end - time.monotonic()
            if left <= 0:
                raise Fail("waited %d s for %r after %r" % (timeout, pattern, self.buf[self.pos :][-300:]))
            if not self.read(min(left, 1.0)):
                if rx.search(self.buf, self.pos):
                    continue
                raise Fail("ended while waiting for %r after %r" % (pattern, self.buf[self.pos :][-300:]))

    def send(self, text):
        os.write(self.fd, text.encode())

    def wait(self, timeout=60):
        """The exit status, once the program has ended."""
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if not self.read(1.0):
                _, status = os.waitpid(self.pid, 0)
                self.status = os.waitstatus_to_exitcode(status)
                return self.status
        self.kill()
        raise Fail("did not end within %d s: %r" % (timeout, self.buf[-300:]))

    def kill(self):
        if self.status is None:
            os.kill(self.pid, signal.SIGKILL)
            _, self.status = os.waitpid(self.pid, 0)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Api:
    """A browser session, as far as the web API is concerned."""

    def __init__(self, port):
        self.port = port
        self.cookie = None
        self.csrf = None

    def call(self, method, path, body=None, want=200):
        context = ssl.create_default_context()
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE  # the device's own certificate
        c = http.client.HTTPSConnection("127.0.0.1", self.port, timeout=60, context=context)
        headers = {"Content-Type": "application/json"}
        if self.cookie:
            headers["Cookie"] = self.cookie
        if self.csrf:
            headers["X-CSRF-Token"] = self.csrf
        c.request(method, "/api/v1" + path, None if body is None else json.dumps(body), headers)
        r = c.getresponse()
        text = r.read().decode()
        if r.status != want:
            raise Fail("%s %s: %d, not %d: %s" % (method, path, r.status, want, text))
        cookie = r.getheader("Set-Cookie")
        data = json.loads(text) if text else None
        if cookie:
            self.cookie = cookie.split(";")[0]
        if isinstance(data, dict) and "csrfToken" in data:
            self.csrf = data["csrfToken"]
        return data

    def wait_until_up(self, timeout=120):
        end = time.monotonic() + timeout
        while True:
            try:
                return self.call("GET", "/setup")
            except (OSError, http.client.HTTPException, Fail) as e:
                if time.monotonic() > end:
                    raise Fail("the web API does not answer: %s" % e)
                time.sleep(2)


def totp(secret, now):
    key = base64.b32decode(secret + "=" * (-len(secret) % 8))
    mac = hmac.new(key, struct.pack(">Q", int(now) // 30), hashlib.sha1).digest()
    at = mac[-1] & 15
    return "%06d" % ((struct.unpack(">I", mac[at : at + 4])[0] & 0x7FFFFFFF) % 1000000)


class Run:
    def __init__(self, args):
        self.args = args
        self.web = free_port()
        self.port = free_port()
        self.api = Api(self.web)
        self.passed = 0
        self.failed = 0
        self.console = None
        self.key = os.path.join(args.work, "key")
        self.marks = 0

    def check(self, what, ok, detail=""):
        if ok:
            self.passed += 1
            print("   ok    %s" % what, flush=True)
        else:
            self.failed += 1
            print("   FAIL  %s  %s" % (what, detail), flush=True)

    # The device

    def power_on(self):
        images = self.args.images
        src = [f for f in os.listdir(images) if re.fullmatch(r"ruddi-os-v.*\.img", f)]
        if len(src) != 1:
            raise Fail("expected one ruddi-os-v*.img in %s, found %s" % (images, src))
        disk = os.path.join(self.args.work, "disk.img")
        shutil.copyfile(os.path.join(images, src[0]), disk)
        os.truncate(disk, 1 << 30)
        with open(os.path.join(images, "cmdline-a.txt")) as f:
            cmdline = f.read().strip()
        forwards = "".join(
            ",hostfwd=tcp:127.0.0.1:%d-:%d" % pair for pair in ((self.web, 443), (self.port, 22))
        )
        self.console = Terminal(
            [
                self.args.qemu,
                "-M", "virt", "-cpu", "cortex-a53", "-smp", "2", "-m", "512",
                "-display", "none", "-monitor", "none", "-serial", "stdio",
                "-kernel", os.path.join(images, "Image"), "-append", cmdline,
                "-drive", "file=%s,if=virtio,format=raw,cache=unsafe" % disk,
                "-netdev", "user,id=net0" + forwards,
                "-device", "virtio-net-pci,netdev=net0", "-device", "virtio-rng-pci",
            ],
            os.path.join(self.args.work, "console.log"),
        )  # fmt: skip

    def console_login(self, name, password, code=None):
        t = self.console
        t.expect(r"login: ", 60)
        t.send(name + "\n")
        t.expect(r"Password: ", 60)
        t.send(password + "\n")
        if code:
            t.expect(r"Code: ", 60)
            t.send(code + "\n")
        t.expect(r"# ", 60)
        self.on_console("dmesg -n 1")

    def on_console(self, command, timeout=60):
        """What a command shows, run in the shell on the console."""
        self.marks += 1
        tag = "LQ%d" % self.marks
        # Split, so that the echo of the command line never matches.
        self.console.send('echo "%s""B"; %s; echo "%s""E"\n' % (tag, command, tag))
        begin = self.console.expect("%sB\r+\n" % tag, timeout)
        end = self.console.expect("%sE" % tag, timeout)
        out = self.console.buf[begin.end() : end.start()]
        return out.decode(errors="replace").replace("\r", "").strip()

    # The SSH client

    def ssh_command(self, name, command=(), key=False, tty=False, port=None):
        options = [
            "StrictHostKeyChecking=no",
            "UserKnownHostsFile=/dev/null",
            "ConnectTimeout=30",
            "NumberOfPasswordPrompts=1",
        ]
        if key:
            options += ["IdentityFile=" + self.key, "IdentitiesOnly=yes", "PasswordAuthentication=no"]
        else:
            options += ["PubkeyAuthentication=no"]
        cmd = ["ssh", "-F", "none", "-p", str(port or self.port)]
        for o in options:
            cmd += ["-o", o]
        if tty:
            cmd.append("-tt")
        return cmd + [name + "@127.0.0.1", *command]

    def ssh(self, name, password, command=(), code=None, **more):
        """Signs in, runs the command; (exit status, what was shown)."""
        t = Terminal(self.ssh_command(name, command, **more), os.path.join(self.args.work, "ssh.log"))
        try:
            if password is not None:
                try:
                    t.expect(r"password: ", 60)
                except Fail:
                    # Refused before a password; the caller looks at the text.
                    return t.wait(), t.buf.decode(errors="replace")
                t.send(password + "\n")
            if code is not None:
                t.expect(r"Code: ", 60)
                t.send(code + "\n")
            status = t.wait()
        finally:
            t.kill()
        return status, t.buf[t.pos :].decode(errors="replace").replace("\r", "")

    def can(self, what, *args, **more):
        status, out = self.ssh(*args, command=("id -u; echo name=$USER",), **more)
        self.check(what, status == 0 and re.search(r"^0$", out, re.M) and "name=" + args[0] in out, (status, out))

    def cannot(self, what, *args, says="", **more):
        status, out = self.ssh(*args, command=("echo IN",), **more)
        self.check(what, status != 0 and not re.search(r"^IN$", out, re.M) and says in out, (status, out))

    def set_ssh(self, **body):
        now = self.api.call("PATCH", "/ssh", body)
        time.sleep(4)  # systemd starts or restarts the server
        return now

    # The checks

    def run(self):
        for name in ("key", "key.pub"):
            if os.path.exists(os.path.join(self.args.work, name)):
                os.unlink(os.path.join(self.args.work, name))
        subprocess.run(
            ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "test", "-f", self.key], check=True
        )
        self.power_on()
        print("== first start", flush=True)
        code = self.first_start()
        print("== on the console", flush=True)
        self.on_the_screen(code)
        print("== SSH with passwords", flush=True)
        self.with_passwords()
        print("== two-factor sign-in", flush=True)
        recovery = self.two_factor()
        print("== SSH with keys", flush=True)
        self.with_keys()
        print("== after a restart", flush=True)
        self.after_a_restart(recovery)
        print("== the system", flush=True)
        self.the_system()
        print("== wrong tries", flush=True)
        self.wrong_tries()

    def first_start(self):
        t = self.console
        code = None
        end = time.monotonic() + BOOT_TIMEOUT
        while code is None:
            t.expect(r"login: ", end - time.monotonic())
            # The text above the prompt comes again once the address is known.
            found = re.findall(rb"\b([2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4})\b", t.buf)
            code = found[-1].decode() if found else None
        self.api.wait_until_up()
        t.send("anna\n")
        t.expect(r"Password: ")
        t.send(PASSWORD + "\n")
        t.expect(r"not set up yet")
        self.check("before the setup nobody gets in", True)
        return code

    def on_the_screen(self, code):
        t = self.console
        self.api.call("POST", "/setup/claim", {"setupCode": code, "username": "anna", "password": PASSWORD}, 201)
        for name, role in ((LONG_NAME, "admin"), ("ben", "read_only")):
            self.api.call("POST", "/users", {"name": name, "role": role, "password": PASSWORD}, 201)
        # The program still asks, on its second round.
        t.expect(r"User name: ")
        t.send("anna\n")
        t.expect(r"Password: ")
        t.send("wrong password\n")
        t.expect(r"The user name or the password is wrong")
        t.expect(r"User name: ")
        t.send("ben\n")
        t.expect(r"Password: ")
        t.send(PASSWORD + "\n")
        t.expect(r"Only administrators can sign in here")
        self.check("a wrong password and a read-only account are refused", True)
        self.check("the password is not shown", PASSWORD.encode() not in t.buf)
        t.expect(r"User name: ")
        t.send("\x04")  # agetty starts again
        self.console_login("anna", PASSWORD)
        self.check("an administrator gets root's shell", self.on_console("id -u; echo $USER $HOME $PWD").split() == ["0", "anna", "/root", "/root"])
        self.check("no failed units", self.on_console("systemctl --failed --no-legend --plain") == "")
        locked = self.on_console("grep -c '^root:[*!]' /etc/shadow") == "1"
        t.send("exit\n")
        t.expect(r"login: ")
        t.send("root\n")
        if locked:
            t.expect(r"Password: ")
            t.send("\n")
            t.expect(r"The user name or the password is wrong")
            t.expect(r"User name: ")
            t.send("\x04")
        else:
            t.expect(r"# ")
            t.send("exit\n")
        self.check("root %s" % ("is locked" if locked else "gets in: a development image"), True)
        self.console_login("anna", PASSWORD)

    def with_passwords(self):
        self.check("SSH is off on a new device", self.on_console("systemctl is-active ruddi-ssh.service") == "inactive")
        self.api.call("PATCH", "/ssh", {"enabled": True, "password": PASSWORD}, 409)
        self.api.call("PATCH", "/ssh", {"enabled": True, "passwordLogin": True}, 400)
        now = self.set_ssh(enabled=True, passwordLogin=True, password=PASSWORD)
        self.check("SSH turns on without a key", now["enabled"] and now["passwordLogin"] and not now["keys"], now)
        self.can("an administrator, a command", "anna", PASSWORD)
        status, out = self.ssh("anna", PASSWORD, ("exec cat /proc/self/status",), tty=True)
        self.check("the session is root", status == 0 and re.search(r"^Uid:\s+0\s+0\s+0\s+0", out, re.M), (status, out))
        t = Terminal(self.ssh_command("anna"), os.path.join(self.args.work, "ssh.log"))
        t.expect(r"password: ")
        t.send(PASSWORD + "\n")
        t.expect(r"# ")
        t.send("tty; echo shell=$SHELL; exit 7\n")
        t.expect(r"/dev/pts/\d+")
        t.expect(r"shell=/bin/sh")
        self.check("an interactive shell", t.wait() == 7)
        self.can("a long name with dots", LONG_NAME, PASSWORD)
        self.cannot("a wrong password", "anna", "wrong password", says="Permission denied")
        self.cannot("a read-only account", "ben", PASSWORD, says="Permission denied")
        self.cannot("root has no password", "root", "", says="Permission denied")
        self.cannot("an unknown name", "nobody.here", PASSWORD, says="Permission denied")
        self.api.call("POST", "/users", {"name": "carl", "role": "admin", "password": PASSWORD}, 201)
        time.sleep(4)
        self.can("a new administrator, at once", "carl", PASSWORD)
        self.api.call("DELETE", "/users/carl", want=204)
        time.sleep(4)
        self.cannot("a removed administrator", "carl", PASSWORD, says="Permission denied")

    def two_factor(self):
        secret = self.api.call("POST", "/account/totp", {"password": PASSWORD})["secret"]

        def now():
            return int(self.on_console("date +%s"))

        codes = self.api.call("POST", "/account/totp/confirm", {"code": totp(secret, now())})["codes"]
        # A code is good once: the next one, please.
        time.sleep(31)
        self.can("the password and the code", "anna", PASSWORD, code=totp(secret, now()), tty=True)
        self.cannot("no terminal for the code", "anna", PASSWORD, says="use ssh -t")
        t = Terminal(self.ssh_command("anna", ("echo IN",), tty=True), os.path.join(self.args.work, "ssh.log"))
        t.expect(r"password: ")
        t.send(PASSWORD + "\n")
        for _ in range(3):
            t.expect(r"Code: ")
            t.send("000000\n")
        self.check("three wrong codes", t.wait() != 0 and b"\nIN" not in t.buf, t.buf)
        self.can("a recovery code", "anna", PASSWORD, code=codes[0], tty=True)
        self.can("others are not asked", LONG_NAME, PASSWORD)
        self.console.send("exit\n")
        self.console_login("anna", PASSWORD, codes[1])
        self.check("the code on the console", self.on_console("id -u") == "0")
        return codes[2:]

    def with_keys(self):
        with open(self.key + ".pub") as f:
            self.api.call("POST", "/ssh/keys", {"key": f.read().strip(), "password": PASSWORD}, 201)
        time.sleep(4)
        self.can("a key opens root, next to passwords", "root", None, key=True)
        self.can("passwords still work", LONG_NAME, PASSWORD)
        self.check("the names are known", "anna" in self.on_console("ls /run/userdb"))
        now = self.set_ssh(enabled=True, passwordLogin=False)
        self.check("passwords off, SSH stays on", now["enabled"] and not now["passwordLogin"], now)
        self.can("the key still works", "root", None, key=True)
        self.cannot("no passwords any more", LONG_NAME, PASSWORD, says="Permission denied")
        self.check("no names any more", ".user" not in self.on_console("ls /run/userdb"))
        self.set_ssh(enabled=False)
        self.check("SSH turns off", self.on_console("systemctl is-active ruddi-ssh.service") == "inactive")
        self.set_ssh(enabled=True, passwordLogin=True, password=PASSWORD)

    def after_a_restart(self, recovery):
        self.console.send("systemctl reboot\n")
        self.console.expect(r"reboot: Restarting system", 120)
        self.console.expect(r"login: ", BOOT_TIMEOUT)
        self.console.send("anna\n")
        self.console.expect(r"Password: ")
        self.console.send(PASSWORD + "\n")
        self.console.expect(r"Code: ")
        self.console.send(recovery[0] + "\n")
        self.console.expect(r"# ")
        self.on_console("dmesg -n 1")
        self.can("a password", LONG_NAME, PASSWORD)
        self.can("a key", "root", None, key=True)

    def the_system(self):
        on = self.on_console
        self.check("no failed units", on("systemctl --failed --no-legend --plain") == "")
        self.check("the accounts still belong to ruddi-api", on("ls -l /data/api/accounts.json").split()[:3:2] == ["-rw-------", "ruddi-api"], on("ls -l /data/api"))
        self.check("nothing is setuid", on("find / -xdev -perm /6000 -type f") == "")
        self.check("PAM modules", on("cd /usr/lib/security; echo *; cd") == "pam_deny.so pam_exec.so pam_permit.so")
        log = on("journalctl -b --no-pager | grep ruddi-login | tail -n 20")
        self.check("the journal says who came", LONG_NAME + " signed in from" in log and "anna signed in on the screen" in log, log)
        self.check("the journal has no password", on("journalctl -b --no-pager | grep -c 'horse battery'") == "0")

    def wrong_tries(self):
        waits = []
        for _ in range(8):
            _, out = self.ssh("anna", "wrong password", ("echo IN",))
            m = re.search(r"Wait (\d+) seconds?", out)
            if m:
                waits.append(int(m.group(1)))
        self.check("wrong tries have to wait", waits and waits[0] <= 30, waits)
        self.cannot("also with the right password", LONG_NAME, PASSWORD, says="Too many wrong tries")
        self.can("a key does not wait", "root", None, key=True)


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--images", default=os.path.join(root, "output/qemu-aarch64/images"))
    ap.add_argument("--work", default=None, help="disk image and logs (default: a new temp dir)")
    ap.add_argument("--qemu", default="qemu-system-aarch64")
    args = ap.parse_args()
    for tool in (args.qemu, "ssh", "ssh-keygen"):
        if not shutil.which(tool):
            sys.exit("login-qemu: %s is not installed" % tool)
    args.work = args.work or tempfile.mkdtemp(prefix="ruddi-login-")
    os.makedirs(args.work, exist_ok=True)
    print("login-qemu: logs in %s" % args.work, flush=True)
    run = Run(args)
    started = time.monotonic()
    try:
        run.run()
    except Fail as e:
        run.check("the test itself", False, e)
    finally:
        if run.console:
            run.console.kill()
    print(
        "login-qemu: %d passed, %d failed (%.0f min)"
        % (run.passed, run.failed, (time.monotonic() - started) / 60)
    )
    return 1 if run.failed else 0


if __name__ == "__main__":
    sys.exit(main())
