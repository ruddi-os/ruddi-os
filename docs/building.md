# Building RuDDI OS images

## Requirements

- Linux (x86-64 or arm64), or macOS/Windows with a Linux VM.
- podman or docker. The build runs in `tools/Dockerfile`, so the host needs
  nothing else.
- About 15 GB of disk per build and 10 GB for the shared download cache.
- Network access to the download sites Buildroot uses (github.com,
  toolchains.bootlin.com, sources.buildroot.net, ftp.gnu.org, kernel.org and
  others).

## Before the first build: pin ruddi-core and the web UI

The image contains the RuDDI daemons from ruddi-core as prebuilt static
binaries, one tarball per build, checked by hash. Build them in ruddi-core
(`tools/package.sh rpi1`, `rpi2`, `rpi3-5`), then pin them here:

```sh
sh tools/import-core.sh ../ruddi-core/dist/out 0.9.6
```

The version is needed only when the folder holds more than one. This checks
each tarball against its `.sha256` and against the files the package installs
(the lists in `package/ruddi-core/ruddi-core.mk`),
copies it into `dl/ruddi-core/` (so no download is needed), and rewrites the
version and `package/ruddi-core/ruddi-core.hash` (the tarballs and the
license text). Commit those two files. Running it again with the same
tarballs changes nothing, so on a new checkout it just fills `dl/`.

The version pinned now is ruddi-core 0.9.6 (with its sandboxes, the time,
cache settings, list download retries and password sign-in), a development
build from the `ruddi-core/dist/out/` folder.
Release builds from ruddi-core's CI will have other hashes; later the
tarballs come from its Codeberg releases.

The web interface works the same way, with one tarball for every board
(ruddi-webui's release build: `dist/` with `.br` and `.gz` copies):

```sh
sh tools/import-webui.sh ../ruddi-webui/release 0.9.0
```

It checks the tarball against its `.sha256` and that `index.html` is at the
top, copies it into `dl/ruddi-webui/`, and rewrites the version in
`package/ruddi-webui/ruddi-webui.mk` and `ruddi-webui.hash`. The version
pinned now is 0.9.0, made for ruddi-core 0.9.6. Pin a web UI together with
the ruddi-core release whose API it was made for: its pages call that API.

## Commands

```sh
sh tools/build.sh rpi3-5          # Pi 3, Zero 2 W, Pi 4, Pi 5
sh tools/build.sh rpi2            # Pi 2
sh tools/build.sh rpi1            # Pi 1, Zero, Zero W
sh tools/build.sh qemu-aarch64    # boots in QEMU: sh tools/run-qemu.sh
sh tools/build.sh --dev rpi1      # development image: root login on the console
make check                        # lint and tests, no image build
```

The first build of each takes about an hour on a 4-core machine; later builds
reuse `dl/` and `output/<build>/`.

Results in `output/<build>/images/`:

| File | What |
|---|---|
| `ruddi-os-v<version>-<build>.img` | write to an SD card (Raspberry Pi Imager, `dd`, Etcher) |
| `ruddi-os-v<version>-<build>.raucb` | signed update bundle for `rauc install` |
| `ruddi-os-v<version>-<build>.cdx.json` | every component with its version (CycloneDX) |
| `SHA256SUMS` | checksums of all three |

The version is `RUDDI_VERSION` if set, otherwise `0.0.0-dev.<git revision>`.
It is a semantic version, `MAJOR.MINOR.PATCH` (a leading `v` is dropped),
and sysd compares it to decide whether an update is newer. Anything special
about a build goes after a `-` and ends up last in the file name:
`RUDDI_VERSION=0.1.0-test` gives `ruddi-os-v0.1.0-rpi1-test.img`. A suffix
makes a version older than the same version without one, so 0.1.0-test is
older than 0.1.0 but newer than 0.0.13. Images up to 0.0.12 were named
`ruddi-os-<build>-<version>-s2` before this scheme.

## Tests in QEMU

With a qemu-aarch64 build in `output/qemu-aarch64/images/` (one
`ruddi-os-v*.img` there):

```sh
python3 tools/power-cut-qemu.py boot        # first and second boot (docs/power-cut-tests.md)
python3 tools/list-download-qemu.py         # a block list download over HTTPS
```

`list-download-qemu.py` works with development and release builds. The host
plays the internet: a DNS server for dnsd's upstream and an HTTPS server
with a throwaway test CA. The download goes through the device's own lookup
path, as on a Pi, which is what broke on 0.1.0-rc.2. `--list FILE` serves a
real list instead of the generated one.

## Signing keys

A device accepts updates signed with the keys in its image.

- **Release builds** (no `--dev`) take the public keys from `release-keys/`:
  `rauc-keyring.pem` for bundles and `update-keys/*.pub` for update
  manifests. Both come from the `public/` folder that `ruddi-release new-keys`
  makes (ruddi-core, `docs/releasing.md`); the secret halves stay on an
  offline computer. Without them, `build.sh` only builds versions with a
  suffix, such as `0.1.0-test`.
- **Development and test builds** make a CA and a signing key of their own in
  `output/<build>/ruddi-dev-keys/`. Such an image accepts bundles from that
  output directory only.

Every build signs its bundle with that development key. For a release,
`ruddi-release sign` replaces the signature on the offline computer. No secret
key is ever in git or on the build computer.

`RUDDI_RAUC_KEYRING` (file), `RUDDI_UPDATE_KEYS` (directory) and
`RUDDI_RAUC_KEY_DIR` (`ca.cert.pem`, `signing.cert.pem`, `signing.key.pem`)
override these. `RUDDI_UPDATE_URL` is the update server's address in the image.

## Changing the configuration

`configs/ruddi_*_defconfig` are generated. Edit `configs/fragments/`, then:

```sh
sh tools/gen-defconfigs.sh
sh tools/check-defconfigs.sh buildroot   # Buildroot must accept every line
```

Buildroot silently drops options whose names are wrong or whose
dependencies are missing; the check catches that without a build.

Buildroot does not rebuild a package that is already built when one of its
options changes: the old build stays in the image. After a change to a
package option (not just its version or the files in `board/`), build each
board from scratch with `rm -rf output/<build>` first. A qemu-aarch64 build
that had been kept since before the RAUC D-Bus option was turned on still
had a `rauc` without `--progress`, so sysd could not install anything there.

## File modes

If the tree was copied somewhere that drops the executable bit (the project
file share does), run `sh tools/fix-modes.sh` once and commit the result.
`tools/build.sh` does it before every build anyway.
