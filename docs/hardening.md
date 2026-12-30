# Hardening

What the image does so that a mistake in one program stays there. The reasons
are in `threat-model.md`; what each RuDDI daemon may open is in ruddi-core's
`docs/sandbox.md`; the network is in `firewall.md`.

## Files

- The root is a read-only SquashFS. Everything that can be written (`/data`,
  `/var`, `/tmp`, `/dev/shm`) is mounted `noexec,nosuid,nodev`, so no program
  can be dropped there and started.
- No program is setuid (`permissions.table`). What needs root is started by
  systemd as root.
- `/data` is checked for damage when it is read, and each daemon only sees its
  own part.

## Programs

- Every service has its own user, no capabilities beyond the ones it needs,
  and a list of allowed system calls. The list needs `libseccomp` in systemd;
  the build stops if systemd was built without it, because systemd itself only
  mentions that in the journal.
- **RAUC** unpacks bundles as root, so only root may ask it to
  (`dbus-1/system.d/de.pengutronix.rauc.conf`), and its service sees only what
  an update needs.
- Sockets of systemd that every user could connect to and that nothing here
  uses are masked (`post-build.sh`).
- SSH is off. When it is on: no forwarding, home network only, and keys only
  unless the administrator also turns passwords on.
- **Passwords**, on the screen and over SSH, are those of the web interface.
  Only administrators get in, with their two-factor code, and wrong tries
  soon have to wait (`ruddi-login`, ruddi-core's `docs/login.md`). `root`
  itself has no password.
- **PAM** is in the image only so that the SSH server can ask `ruddi-login`.
  `post-build.sh` removes every other module and helper, and everything but
  `/etc/pam.d/sshd` is denied.

`systemd-analyze security` on the device shows the state of each unit.

## Kernel

`board/ruddi/common/linux.fragment` and `usr/lib/sysctl.d/90-ruddi.conf`:

- **Left out**, because nothing uses it and it often had holes: io_uring,
  userfaultfd, kexec, binfmt_misc, `/dev/mem`, core dumps, old terminals,
  connection tracking. User namespaces are in the kernel, but a sysctl allows
  none.
- **On:** Landlock, seccomp, hardened user copies, fortified string functions,
  checks of the memory allocator's lists.
- No program can trace another one, run code from a memory file, or read
  kernel addresses and messages.
- **Not on, for speed on a Pi 1:** clearing memory on every allocation, random
  allocator caches, shuffled free pages. Together they cost several per cent
  there.

## When something is refused

A service that suddenly gets "Operation not permitted" probably met its system
call list. To find the call, on a development build:

```
systemctl edit --runtime <unit>     # [Service] SystemCallErrorNumber=kill
systemctl restart <unit>
journalctl -k | grep type=1326      # comm="<program>" syscall=<number>
```

BusyBox programs such as `rm` and `kill` set their own user again at the
start. Refused as usual, that does no harm; with `kill` it ends them. Add
`SystemCallFilter=~setuid:EPERM setgid:EPERM setuid32:EPERM setgid32:EPERM`
where a unit starts one (the last two are for the 32-bit boards).
