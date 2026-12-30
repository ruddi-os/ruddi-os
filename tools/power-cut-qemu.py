#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Power-cut tests for RuDDI OS in QEMU (plan sections 4.6 and 11).

Boots the qemu-aarch64 build again and again and cuts its power (SIGKILL to
QEMU) at random moments, then checks that the next boot is healthy:

  boot       no cuts: first boot and second boot are healthy (CI boot test)
  rollback   no cuts: a release that fails its checks goes back by itself,
             a good one is kept (needs tools/make-rollback-test-bundle.sh)
  firstboot  cut during the very first boot, while /data is grown and created
  running    cut during boot, or while settings are being saved over and over
  update     cut while RAUC writes the other slot
  commit     cut while autoboot.txt on the bootsel partition is rewritten
             (the backend is made to commit and un-commit in a loop)

QEMU cannot run the Pi firmware, so this script plays its part: before each
boot it reads autoboot.txt from the disk image and boots the slot that the
firmware would ([all] normally, [tryboot] for a trial boot). An autoboot.txt
that is anything but one of the two valid states fails the test.

What QEMU cannot show: a cut tears whole guest writes only, never part of a
sector, and nothing like an SD card's own write cache or wear levelling is
modelled. The real-card result comes from the power-cut rig (plan 10, 11).

Usage: tools/power-cut-qemu.py [--cycles N] [--seed S] [--work DIR]
                               [--images output/qemu-aarch64/images]
                               [scenario ...]
Needs qemu-system-aarch64, sfdisk, mtools (mtype) and fsck.fat on the host.
Exit status 0 when every scenario passes.
"""

import argparse
import json
import os
import random
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time

SCENARIOS = ("firstboot", "running", "update", "commit")
EXTRA = ("boot", "rollback")  # not run by default
BACKEND = "/usr/lib/rauc/ruddi-tryboot-backend"
DISK_SIZE = 1 << 30  # grown like a card, so first boot grows /data
LOGIN_TIMEOUT = 420  # first boot under TCG, with mkfs of /data
# Diagnostics that mean a power cut lost or damaged data (common/src/diag.rs).
BAD_DIAGS = ("config_fallback", "data_unavailable", "data_recreated")


class Fail(Exception):
    pass


def autoboot_text(primary, other):
    return "[all]\ntryboot_a_b=1\nboot_partition=%d\n[tryboot]\nboot_partition=%d\n" % (
        primary,
        other,
    )


SLOT_OF_PART = {2: "A", 3: "B"}
VALID_AUTOBOOT = {
    autoboot_text(2, 3): ("A", "B"),
    autoboot_text(3, 2): ("B", "A"),
}


class Disk:
    """The emulated SD card: a raw image file that lives across boots."""

    def __init__(self, images, path):
        self.images = images
        self.path = path
        self._parts = None

    def fresh(self):
        src = [f for f in os.listdir(self.images) if re.fullmatch(r"ruddi-os-v.*\.img", f)]
        if len(src) != 1:
            raise Fail("expected one ruddi-os-v*.img in %s, found %s" % (self.images, src))
        shutil.copyfile(os.path.join(self.images, src[0]), self.path)
        os.truncate(self.path, DISK_SIZE)
        self._parts = None

    def part(self, n):
        """(offset, size) in bytes of partition n."""
        if self._parts is None:
            out = subprocess.run(
                ["sfdisk", "--json", self.path], check=True, capture_output=True, text=True
            ).stdout
            table = json.loads(out)["partitiontable"]
            sector = table.get("sectorsize", 512)
            self._parts = {}
            for p in table["partitions"]:
                num = int(re.search(r"(\d+)$", p["node"]).group(1))
                self._parts[num] = (p["start"] * sector, p["size"] * sector)
        return self._parts[n]

    def autoboot(self):
        """(primary, tryboot) slots, as the firmware would read them."""
        off, _ = self.part(1)
        env = dict(os.environ, MTOOLS_SKIP_CHECK="1")
        r = subprocess.run(
            ["mtype", "-i", "%s@@%d" % (self.path, off), "::autoboot.txt"],
            capture_output=True,
            env=env,
        )
        if r.returncode != 0:
            raise Fail("autoboot.txt cannot be read: %s" % r.stderr.decode(errors="replace").strip())
        text = r.stdout.decode(errors="replace")
        if text not in VALID_AUTOBOOT:
            raise Fail("autoboot.txt is damaged: %r" % text)
        return VALID_AUTOBOOT[text]

    def fsck_bootsel(self):
        """Problems fsck.fat finds on partition 1, apart from the dirty flag
        that any cut while it is mounted leaves (the firmware ignores it)."""
        off, size = self.part(1)
        with tempfile.NamedTemporaryFile(prefix="bootsel-") as tmp:
            with open(self.path, "rb") as f:
                f.seek(off)
                tmp.write(f.read(size))
                tmp.flush()
            r = subprocess.run(["fsck.fat", "-n", tmp.name], capture_output=True, text=True)
        harmless = (
            re.compile(r"fsck\.fat \d"),
            re.compile(r"Dirty bit is set\b"),
            re.compile(r"Automatically removing dirty bit"),
            re.compile(r"Leaving filesystem unchanged"),
            re.compile(r".*: \d+ files, \d+/\d+ clusters$"),
        )
        problems = []
        for line in (r.stdout + r.stderr).splitlines():
            line = line.strip()
            if line and not any(h.match(line) for h in harmless):
                problems.append(line)
        return problems


class Guest:
    """One boot of the emulated device, driven over its serial console."""

    count = 0
    live = set()

    def __init__(self, args, disk, slot, extra_drives=()):
        Guest.count += 1
        self.slot = slot
        self.log_path = os.path.join(args.work, "console-%03d-%s.log" % (Guest.count, slot))
        self.log = open(self.log_path, "wb")
        cmdline = open(os.path.join(args.images, "cmdline-%s.txt" % slot.lower())).read().split()
        cmd = [
            args.qemu,
            "-M", "virt", "-cpu", "cortex-a53", "-smp", "2", "-m", "512",
            "-display", "none", "-monitor", "none", "-serial", "stdio",
            "-no-reboot",
            "-kernel", os.path.join(args.images, "Image"),
            "-append", " ".join(cmdline),
            "-drive", "file=%s,if=virtio,format=raw,cache=writeback" % disk.path,
            "-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0",
            "-device", "virtio-rng-pci",
        ]  # fmt: skip
        for extra in extra_drives:  # /dev/vdb, /dev/vdc, ...
            cmd += ["-drive", "file=%s,if=virtio,format=raw,readonly=on" % extra]
        self.p = subprocess.Popen(
            cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0
        )
        Guest.live.add(self)
        self.t0 = time.monotonic()
        self.buf = b""
        self.pos = 0
        self.marks = 0

    def elapsed(self):
        return time.monotonic() - self.t0

    def _read(self, timeout):
        r, _, _ = select.select([self.p.stdout], [], [], max(timeout, 0))
        if not r:
            return True
        data = os.read(self.p.stdout.fileno(), 65536)
        if not data:
            return False
        self.buf += data
        self.log.write(data)
        self.log.flush()
        return True

    def pump(self, seconds):
        """Read the console for this long (the guest keeps running)."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if not self._read(end - time.monotonic()):
                raise Fail("QEMU exited unexpectedly (see %s)" % self.log_path)

    def expect(self, pattern, timeout):
        rx = re.compile(pattern)
        end = time.monotonic() + timeout
        while True:
            m = rx.search(self.buf, self.pos)
            if m:
                self.pos = m.end()
                return m
            left = end - time.monotonic()
            if left <= 0:
                raise Fail("timed out after %d s waiting for %r (see %s)" % (timeout, pattern, self.log_path))
            if not self._read(min(left, 1.0)):
                raise Fail("QEMU exited while waiting for %r (see %s)" % (pattern, self.log_path))

    def send(self, text):
        self.p.stdin.write(text.encode())
        self.p.stdin.flush()

    def login(self, timeout=LOGIN_TIMEOUT):
        self.expect(rb"login: ", timeout)
        self.send("root\n")
        self.expect(rb"# ", 60)
        # Quieter console: no colours, no pager, no kernel messages in output.
        self.run("export SYSTEMD_COLORS=0 SYSTEMD_PAGER=cat; dmesg -n 1")

    def run(self, command, timeout=120):
        """Runs a shell command; returns (exit status, output)."""
        self.marks += 1
        tag = "PCQ%d" % self.marks
        # The markers are split in the command line, so its echo never
        # matches them, whatever the shell does with the echo.
        self.send('echo "%s""B"; %s; echo "%s""E=$?"\n' % (tag, command, tag))
        begin = self.expect(("%sB\r?\n" % tag).encode(), timeout)
        end = self.expect(("%sE=(\\d+)" % tag).encode(), timeout)
        out = self.buf[begin.end() : end.start()].decode(errors="replace").replace("\r", "")
        return int(end.group(1)), out.strip()

    def must(self, command, timeout=120):
        rc, out = self.run(command, timeout)
        if rc != 0:
            raise Fail("`%s` failed (%d): %s (see %s)" % (command, rc, out, self.log_path))
        return out

    def cut(self):
        """Pulls the plug."""
        self.p.kill()
        self.p.wait()
        self._closed()

    def _closed(self):
        self.log.close()
        Guest.live.discard(self)

    @classmethod
    def cut_all(cls):
        for g in list(cls.live):
            g.cut()

    def wait_exit(self, timeout, what):
        """Waits for the guest to restart or power off by itself (QEMU runs
        with -no-reboot, so either ends it)."""
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if not self._read(1.0):
                self.p.wait()
                self._closed()
                return
        self.cut()
        raise Fail("%s: no restart within %d s (see %s)" % (what, timeout, self.log_path))

    def poweroff(self):
        self.send("systemctl poweroff\n")
        end = time.monotonic() + 180
        while time.monotonic() < end:
            if not self._read(1.0):
                self.p.wait()
                self._closed()
                return
        self.cut()
        raise Fail("did not power off within 180 s (see %s)" % self.log_path)


class Run:
    def __init__(self, args):
        self.args = args
        self.rng = random.Random(args.seed)
        self.disk = Disk(args.images, os.path.join(args.work, "disk.img"))
        self.first_boot = None  # seconds to the login prompt
        self.boot_time = None
        self.install_time = None
        self.cuts = []
        self.commits = 0

    def reset(self):
        self.first_boot = self.boot_time = self.install_time = None

    def say(self, text):
        print(text, flush=True)

    def power_on(self, tryboot=False, extra_drives=()):
        primary, other = self.disk.autoboot()
        return Guest(self.args, self.disk, other if tryboot else primary, extra_drives)

    def health(self, g, label):
        out = g.must("systemctl is-system-running --wait; true", 300)
        state = out.split()[-1] if out.split() else "?"
        if state != "running":
            failed = g.must("systemctl --failed --no-legend --plain")
            raise Fail("%s: system is %s, failed units: %s" % (label, state, failed or "none"))
        mnt = g.must("findmnt -n -o FSTYPE,OPTIONS /data")
        if not re.search(r"^ext4\s+rw\b", mnt, re.M):
            raise Fail("%s: /data is not a writable ext4: %s" % (label, mnt))
        committed = g.must(BACKEND + " get-committed")
        _, diag = g.run("ruddictl --json diag")
        bad = [d for d in BAD_DIAGS if d in diag]
        if bad:
            raise Fail("%s: diagnostics after the cut: %s (see %s)" % (label, ", ".join(bad), g.log_path))
        return committed

    def cut_at(self, g, seconds, what):
        g.pump(max(0.0, seconds - g.elapsed()) if what == "boot" else seconds)
        g.cut()
        self.cuts.append((what, round(seconds, 1)))

    # --- scenarios ------------------------------------------------------

    def boot(self, cycles):
        self.setup()

    def setup(self):
        """Fresh card, first boot to a healthy system, clean power-off."""
        self.disk.fresh()
        g = self.power_on()
        g.login()
        self.first_boot = g.elapsed()
        self.health(g, "first boot")
        g.poweroff()
        g = self.power_on()
        g.login()
        self.boot_time = g.elapsed()
        self.health(g, "second boot")
        g.poweroff()
        self.say("  first boot %.0f s, later boots %.0f s to the login prompt" % (self.first_boot, self.boot_time))

    def firstboot(self, cycles):
        if self.first_boot is None:
            self.setup()
        for i in range(cycles):
            self.disk.fresh()
            at = self.rng.uniform(2, self.first_boot + 10)
            g = self.power_on()
            self.cut_at(g, at, "boot")
            g = self.power_on()
            g.login()
            self.health(g, "first boot cut at %.1f s" % at)
            # What the cut interrupted shows in what data-prepare had left to do.
            _, prep = g.run("journalctl -b -o cat -u ruddi-data-prepare.service | grep '^data-prepare:'")
            done = "; ".join(l.split(":", 1)[1].strip() for l in prep.splitlines() if ":" in l)
            g.poweroff()
            self.say(
                "  cycle %d: cut %.1f s into the first boot: next boot healthy (data-prepare then: %s)"
                % (i + 1, at, done or "nothing left to do")
            )
        self.setup()  # leave a card that has been through a normal first boot

    def running(self, cycles):
        if self.boot_time is None:
            self.setup()
        writer = (
            "{ (while :; do ruddictl update mode manual; ruddictl update mode automatic; done)"
            " >/dev/null 2>&1 & }"
        )
        for i in range(cycles):
            g = self.power_on()
            if self.rng.random() < 0.5:
                at = self.rng.uniform(1, self.boot_time + 5)
                self.cut_at(g, at, "boot")
                self.say("  cycle %d: cut %.1f s into boot" % (i + 1, at))
            else:
                g.login()
                self.health(g, "running, cycle %d" % (i + 1))
                g.must(writer)
                at = self.rng.uniform(0.5, 20)
                self.cut_at(g, at, "saving settings")
                self.say("  cycle %d: healthy, then cut %.1f s into saving settings in a loop" % (i + 1, at))
        g = self.power_on()
        g.login()
        self.health(g, "running, after the last cut")
        mode = g.must("ruddictl update mode")
        g.poweroff()
        self.say("  after the last cut: healthy, settings readable (%s)" % " ".join(mode.split()[:6]))

    def _bundle(self, rollback_test=False):
        found = [
            f
            for f in os.listdir(self.args.images)
            if re.fullmatch(r"ruddi-os-v.*\.raucb", f) and f.endswith("-rollback-test.raucb") == rollback_test
        ]
        if len(found) != 1:
            hint = " (make it with tools/make-rollback-test-bundle.sh)" if rollback_test else ""
            raise Fail("expected one such ruddi-os-v*.raucb in %s, found %s%s" % (self.args.images, found, hint))
        return os.path.join(self.args.images, found[0])

    def update(self, cycles):
        if self.boot_time is None:
            self.setup()
        bundle = self._bundle()
        size = os.path.getsize(bundle)
        g = self.power_on(extra_drives=[bundle])
        g.login()
        g.must("head -c %d /dev/vdb >/data/pc-test.raucb && sync" % size, 600)
        start = time.monotonic()
        g.must("rauc install /data/pc-test.raucb", 1800)
        self.install_time = time.monotonic() - start
        g.poweroff()
        self.say("  a whole install takes %.0f s" % self.install_time)
        for i in range(cycles):
            before, _ = self.disk.autoboot()
            g = self.power_on()
            g.login()
            committed = self.health(g, "update, cycle %d" % (i + 1))
            if committed != before:
                raise Fail("committed slot is %s, autoboot.txt says %s" % (committed, before))
            g.send("rauc install /data/pc-test.raucb\n")
            at = self.rng.uniform(0.5, self.install_time)
            self.cut_at(g, at, "install")
            after, _ = self.disk.autoboot()
            if after != before:
                raise Fail("a cut install changed the committed slot from %s to %s" % (before, after))
            self.say("  cycle %d: cut %.1f s into the install: still slot %s" % (i + 1, at, after))
        g = self.power_on()
        g.login()
        self.health(g, "update, after the last cut")
        g.must("rauc install /data/pc-test.raucb", 1800)
        g.poweroff()
        self.say("  after the last cut: healthy, and a whole install works again")

    def rollback(self, cycles):
        """No cuts: the whole update flow through ruddi-sysd, as on a device.
        A release that fails its checks must go back by itself, and a good
        one must be kept."""
        bad, good = self._bundle(rollback_test=True), self._bundle()
        self.setup()
        g = self.power_on(extra_drives=[bad, good])
        g.login()
        g.must("head -c %d /dev/vdb >/data/bad.raucb" % os.path.getsize(bad), 600)
        g.must("head -c %d /dev/vdc >/data/good.raucb && sync" % os.path.getsize(good), 600)
        version = g.must("sed -n 's/^RUDDI_VERSION=//p' /usr/lib/ruddi/build.conf")
        start, other = self.disk.autoboot()
        # On a device the failing release is newer than the running one; here
        # both are this build's version, so it needs --allow-downgrade too.
        g.send("ruddictl update install --yes --allow-downgrade /data/bad.raucb\n")
        g.wait_exit(600, "installing the failing release")
        self.say("  sysd installed the failing release into %s and restarted for a trial" % other)
        g = self.power_on(tryboot=True)
        if g.slot != other:
            raise Fail("the trial boot is %s, not %s" % (g.slot, other))
        # sysd gives up 12 minutes after the start (Policy::deadline_secs).
        g.wait_exit(12 * 60 + 600, "the failing trial")
        took = g.elapsed()
        g = self.power_on()
        if g.slot != start:
            raise Fail("after the failed trial the firmware boots %s, not %s" % (g.slot, start))
        g.login()
        self.health(g, "after going back")
        now = g.must("sed -n 's/^RUDDI_VERSION=//p' /usr/lib/ruddi/build.conf")
        if now != version:
            raise Fail("after going back the release is %s, not %s" % (now, version))
        status = g.must("ruddictl update status")
        self.say("  the trial failed and the device went back to %s (%s) by itself after %.0f s" % (start, now, took))
        self.say("    ruddictl update status: %s" % " / ".join(l.strip() for l in status.splitlines()[:4]))
        # The good bundle is the same version, so it needs --allow-downgrade.
        g.send("ruddictl update install --yes --allow-downgrade /data/good.raucb\n")
        g.wait_exit(600, "installing the good release")
        g = self.power_on(tryboot=True)
        g.login()
        end = time.monotonic() + 600
        while g.must(BACKEND + " get-committed") != other:
            if time.monotonic() > end:
                raise Fail("the good release in %s was not committed within 10 minutes (see %s)" % (other, g.log_path))
            g.pump(10)
        self.say("  sysd committed the good release in %s %.0f s after the trial start" % (other, g.elapsed()))
        g.poweroff()
        g = self.power_on()
        if g.slot != other:
            raise Fail("after the commit the firmware boots %s, not %s" % (g.slot, other))
        g.login()
        self.health(g, "after the commit")
        g.poweroff()
        self.say("  normal boots now use %s, healthy" % other)

    def commit(self, cycles):
        if self.install_time is None:
            # The other slot must hold a whole system to boot it.
            self.update(0)
        for i in range(cycles):
            primary, other = self.disk.autoboot()
            problems = self.disk.fsck_bootsel()
            if problems:
                raise Fail("bootsel partition damaged: %s" % "; ".join(problems))
            g = self.power_on(tryboot=True)
            g.login()
            # sysd and the trial guard would commit or roll back by themselves.
            g.must(
                "systemctl stop ruddi-sysd.socket ruddi-sysd.service"
                " ruddi-trial-guard.timer ruddi-trial-guard.service"
            )
            g.must("%s set-state %s good" % (BACKEND, primary))  # clears a stale bad mark
            g.send(
                "n=0; while %s set-state %s good && %s set-state %s bad; do n=$((n+1)); done\n"
                % (BACKEND, other, BACKEND, other)
            )
            # Each commit mounts, rewrites, syncs and unmounts (about 0.5 s
            # under TCG), so a cut lands somewhere in that sequence.
            at = self.rng.uniform(2, 20)
            self.cut_at(g, at, "commit")
            commits = g.buf.count(b"committed slot")
            now, _ = self.disk.autoboot()  # fails if damaged
            self.say(
                "  cycle %d: booted %s on trial, cut %.1f s into the commit loop after %d commits:"
                " autoboot.txt valid (default %s)" % (i + 1, other, at, commits, now)
            )
            self.commits += commits
        problems = self.disk.fsck_bootsel()
        if problems:
            raise Fail("bootsel partition damaged: %s" % "; ".join(problems))
        g = self.power_on()
        g.login()
        self.health(g, "commit, after the last cut")
        g.poweroff()
        self.say("  after the last cut: bootsel partition clean, default slot boots healthy (%d commits in all)" % self.commits)


def self_test():
    """Checks the offline parts (the firmware's reading of autoboot.txt and
    the fsck filter) on a small FAT image; no QEMU. For tools/check.sh."""
    failures = 0

    def check(name, expected, got):
        nonlocal failures
        if expected != got:
            failures += 1
            print("FAIL: %s: expected %r, got %r" % (name, expected, got))

    def outcome(fn):
        try:
            return fn()
        except Fail as e:
            return "Fail: " + str(e).split(":")[0]

    with tempfile.TemporaryDirectory() as work:
        img = os.path.join(work, "card.img")
        subprocess.run(["mkfs.fat", "-C", "-F", "16", "-n", "BOOTSEL", img, "16384"], check=True, capture_output=True)
        disk = Disk(work, img)
        disk._parts = {1: (0, os.path.getsize(img))}
        env = dict(os.environ, MTOOLS_SKIP_CHECK="1")

        def put(text):
            src = os.path.join(work, "autoboot.txt")
            with open(src, "w") as f:
                f.write(text)
            subprocess.run(["mcopy", "-o", "-i", img, src, "::autoboot.txt"], check=True, env=env)

        check("no autoboot.txt", "Fail: autoboot.txt cannot be read", outcome(disk.autoboot))
        put(autoboot_text(2, 3))
        check("slot A committed", ("A", "B"), disk.autoboot())
        put(autoboot_text(3, 2))
        check("slot B committed", ("B", "A"), disk.autoboot())
        put(autoboot_text(3, 2)[:-1])
        check("cut short", "Fail: autoboot.txt is damaged", outcome(disk.autoboot))
        put(autoboot_text(2, 3).replace("=3", "=2"))
        check("both the same", "Fail: autoboot.txt is damaged", outcome(disk.autoboot))
        put("\0" * len(autoboot_text(2, 3)))
        check("zeroed", "Fail: autoboot.txt is damaged", outcome(disk.autoboot))
        check("clean FAT", [], disk.fsck_bootsel())
        with open(img, "r+b") as f:
            f.seek(0x25)  # FAT12/16 boot sector state byte, bit 0 = dirty
            state = f.read(1)[0]
            f.seek(0x25)
            f.write(bytes([state | 1]))
        check("dirty flag only", [], disk.fsck_bootsel())
        with open(img, "r+b") as f:
            reserved = int.from_bytes(open(img, "rb").read(16)[14:16], "little")
            f.seek(reserved * 512 + 4)  # first FAT, entry 2: autoboot.txt's cluster
            f.write(b"\0\0")
        check("damaged FAT reported", True, bool(disk.fsck_bootsel()))
    print("power-cut checks: %s" % ("all passed" if not failures else "%d failed" % failures))
    return 1 if failures else 0


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("scenarios", nargs="*", help="any of %s (default: all but boot)" % ", ".join(EXTRA + SCENARIOS))
    ap.add_argument("--cycles", type=int, default=10, help="cuts per scenario (default 10)")
    ap.add_argument("--seed", type=int, default=None, help="random seed (default: time)")
    ap.add_argument("--images", default=os.path.join(root, "output/qemu-aarch64/images"))
    ap.add_argument("--work", default=None, help="disk image and console logs (default: a new temp dir)")
    ap.add_argument("--qemu", default="qemu-system-aarch64")
    ap.add_argument("--self-test", action="store_true", help="check the offline parts only (no QEMU)")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    for name in args.scenarios:
        if name not in SCENARIOS + EXTRA:
            ap.error("unknown scenario %r" % name)
    args.scenarios = args.scenarios or list(SCENARIOS)
    if args.seed is None:
        args.seed = int(time.time())
    args.work = args.work or tempfile.mkdtemp(prefix="ruddi-power-cut-")
    os.makedirs(args.work, exist_ok=True)
    for tool in (args.qemu, "sfdisk", "mtype", "fsck.fat"):
        if not shutil.which(tool):
            sys.exit("power-cut-qemu: %s is not installed" % tool)

    run = Run(args)
    print("power-cut-qemu: seed %d, %d cycles, logs in %s" % (args.seed, args.cycles, args.work), flush=True)
    failed = []
    for name in args.scenarios:
        print("== %s" % name, flush=True)
        t = time.monotonic()
        try:
            getattr(run, name)(args.cycles)
            print("   %s passed (%.0f min)" % (name, (time.monotonic() - t) / 60), flush=True)
        except Fail as e:
            print("   FAIL %s: %s" % (name, e), flush=True)
            failed.append(name)
            # The next scenario starts from a fresh card, and no QEMU of this
            # one may still be writing to it.
            Guest.cut_all()
            run.reset()
        except BaseException:
            Guest.cut_all()
            raise
    print("power-cut-qemu: %d cuts, %s" % (len(run.cuts), "all passed" if not failed else "FAILED: " + ", ".join(failed)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
