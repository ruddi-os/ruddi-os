# Threat model

What can go wrong on purpose, what stops it, and what does not. One page for
the whole system; it is checked before every release that adds a listener, a
parser, a privilege or a secret.

Reviewed: 2026-12-28, ruddi-core 0.8.0 plus the hardening and the rest of the
API for 0.1.0 (time, backup, SSH keys, live log); 2026-12-30, signing in with
a password on the screen and over SSH.

## What is worth protecting

| | Why |
|---|---|
| DNS answers | whoever controls them can send every device in the home to a wrong server |
| The system image | a changed one stays, and nobody sees it |
| Query history, device names | shows what the people in the home do |
| Accounts, tokens, the TLS key, the Wi-Fi passphrase | open other doors |
| The service itself | without DNS the home has "no internet" |

## Who may try

| | Can | Is stopped by |
|---|---|---|
| **A. Somebody on the internet** | send packets to a public address, if the router lets them | firewall, `dns.allow_clients`, no service that is meant for the internet |
| **B. A server we ask** (upstream DNS, list server, NTP, update server) or somebody on the way | send any answer | checks on every answer, signatures, limits on size and time |
| **C. A device in the home** (a hacked camera, a guest) | reach DNS, DHCP and the web interface; forge its address | sign-in, rate limits, the firewall |
| **D. A web page in a browser in the home** | make the browser send requests to the device | cookies and tokens that a foreign page cannot use |
| **E. A daemon that A to D took over** | whatever its user, unit, sandbox and firewall leave | least privilege, below |
| **F. Somebody with the card in their hand** | read and change everything on it | nothing (see "Not protected") |

The owner, signed in as administrator, is trusted.

## What they meet

### Packets and answers (A, B, C)

- Every parser is Rust without `unsafe` and has a fuzz target: DNS messages
  from clients and upstream answers, DHCP, router advertisements, block
  lists, API requests, the update manifest, and the files that come back from
  the card (cache, leases, compiled lists, `provision.toml`).
- **Open resolver, amplification:** clients outside private networks are
  refused, UDP answers are at most 1232 bytes, each client has a rate limit.
- **Forged answers (B):** plain DNS uses a new socket with a random port and a
  random ID for each question and accepts only an answer to exactly that
  question from that server. DoT and DoH check certificates.
- **Private addresses in public names (D):** rebinding protection is on.
- **Forged DHCP or router messages (C):** the device can only see them and say
  so (`dhcp_other_server`, `rdnss_bypass` in the diagnostics); a home switch
  cannot stop them.
- **Block lists (B):** can only add or remove blocked names. Size, number and
  time are limited. A download without a single rule is not used.
- **Time for the home (C):** `ntpd-rs` answers the home network only, with an
  answer no longer than the question.
- **Time (B):** two time servers must agree (four are set; with only one or two
  in the settings, one is enough). While running, the clock follows
  a jump of at most 30 minutes; at the start any step forward, and at most a
  day back. A wrong clock can delay updates and break DoT; it cannot make the
  device accept an old release.

### The web interface (C, D)

- No default password. The first administrator needs the setup code from the
  screen or a password in `provision.toml`.
- argon2id, waits after wrong sign-ins, TOTP with single-use codes.
- Cookies are `__Host-`, `Secure`, `HttpOnly`, `SameSite=Strict`, and every
  change needs a header with a token. No CORS.
- Integrations get tokens with a scope. No token can manage accounts, turn on
  SSH or read secrets.
- An open browser is not enough for what opens or empties the device: SSH, a
  new SSH key, a restore and a factory reset ask for the password again.
- A backup file has no passwords, keys, tokens or Wi-Fi passphrase in it. A
  restored one is checked like any other change of the settings.

### The shell: the screen and SSH (C, F)

- SSH is off until the administrator turns it on, and reachable from the home
  network only. With keys only, nobody can guess their way in.
- **Passwords over SSH** are a second choice of the administrator. A device in
  the home may then try passwords there as it can in the web interface, with
  the same limits (five free tries, then waits of up to 15 minutes, 50 an hour
  for one name). Only administrators get in, with their two-factor code if
  they have one. There is no account with a known or a default password.
- An administrator could already do everything in the web interface. The shell
  adds root on the system, so a password that somebody saw over a shoulder is
  worth more while passwords over SSH are on. Two-factor sign-in stops that.
- The screen has the same sign-in, always on. Who can type there can take the
  card out as well.
- What Dropbear gets from the network before a sign-in is parsed by C code
  that runs as root. Turned off, it does not run at all.

### After a break-in (E)

ruddi-core's `docs/sandbox.md` lists what each daemon may open. In short:

| Taken over | Can still | Cannot |
|---|---|---|
| `ruddi-dnsd` | give wrong DNS answers, read the query history, connect to the internet | change settings, read accounts, start a program, open a port, talk to RAUC |
| `ruddi-dhcpd` | give out wrong addresses and DNS servers, send raw packets into the home network | read the history or accounts, change settings, start a program |
| `ruddi-listc`, `curl` | change what is blocked, connect to the internet | read the history, change settings |
| `ruddi-apid` | **everything an administrator can** (see below), read the history | read the Wi-Fi passphrase, start a program, connect to anything |
| `ntpd-rs` | set the clock | use any port but those for time |

- **Nothing sticks in the system.** The root file system is a read-only
  SquashFS. What a daemon can write is data, and it is read again with the
  same care as anything from outside.
- **Only one program runs as root and takes requests**, `ruddi-sysd`. It
  does not talk to the network, checks who asks, and knows a short list of
  commands. RAUC and systemd answer to root only. While SSH is on, its server
  is a second one, and that one does talk to the home network.

### Updates (B, E)

- Two signatures by two offline keys: minisign for the manifest, X.509 for the
  bundle. The server and the build computer have neither.
- **No way back to an old release with a known hole:** a manifest must be
  newer than the last one, not expired and not from the future; its release
  must be newer than the running one. Only root on the device can install an
  older release, from a file.
- A new release that does not work goes back by itself.
- ruddi-core's `docs/releasing.md`: how the keys are kept and replaced.

### What we build from

- All sources are pinned by hash (`Cargo.lock`, Buildroot `.hash` files, the
  web interface as one archive). `cargo deny` checks licences, sources and
  known problems.
- Every image comes with a list of its components (CycloneDX), so that a
  security notice can be compared with it.
- The same source gives the same programs (`docs/reproducible-builds.md`).

## Not protected

Known, and accepted for 0.1.0.

1. **The card in somebody's hand (F).** Nothing on it is encrypted, and the
   Raspberry Pi starts whatever is on it. dm-verity cannot change that without
   signed boot, which only the Pi 4 and 5 have (ADR-0006). Somebody at home
   can also reset the device: with the reset button, if there is one, or by
   writing a new card.
2. **`ruddi-apid` speaks for the administrator.** `ruddi-sysd` cannot tell a
   real request from one that a taken-over `ruddi-apid` makes up. The way from
   there to root is adding an SSH key or an administrator with a password that
   SSH takes. A second check in `ruddi-sysd` would not
   help while `ruddi-apid` keeps the accounts; a question on the device's own
   screen or button would. `ruddi-apid` has the tightest unit for this reason:
   no outgoing connections, no programs, and only the home network reaches it.
3. **`ruddi-dnsd` and `ruddi-listc` are one user.** A list compiler that was
   taken over can write a damaged list file with a correct checksum, and stop
   DNS with it. It cannot do more: the reader is safe Rust.
4. **Certificate warnings.** The web interface makes its own certificate. A
   device in the home that forges addresses can show its own, with the same
   warning in the browser. Comparing the fingerprint helps.
5. **Time without a signature.** Whoever sits between the device and its time
   servers can set the clock ahead at a start. The administrator can set it
   back by hand. Signed time (NTS) would prevent it; ntpd-rs can do it, the
   settings do not offer it yet.
6. **Plain DNS upstreams.** Whoever sits between the device and the server can
   read and change the answers. DoT and DoH are one choice away; DNSSEC is not
   checked by the device.
7. **A denial of service from inside the home.** Rate limits and memory limits
   keep the device alive; a device that floods the network still floods it.
8. **`/data` is trusted to come from this device.** Files there are checked for
   damage, not signed.

## Next review

Look again when one of these changes: a new listener or program, a daemon that
gets a new right, a secret in a new place, anything `ruddi-sysd` accepts, or a
new way to start the system.
