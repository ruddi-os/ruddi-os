# Contributing to ruddi-os

This repository is the Buildroot external tree that turns RuDDI OS
components into images and update bundles for every Raspberry Pi, Pi 1 to
Pi 5.

- Run `make check` before sending a change. CI runs the same.
- Defconfigs are generated: edit `configs/fragments/`, then
  `sh tools/gen-defconfigs.sh`.
- Shell scripts are POSIX `sh` unless they are Buildroot hooks (bash), and
  must pass shellcheck. Anything bigger than a short script belongs in
  ruddi-core, in Rust.
- Nothing here may write to a FAT partition at runtime except the cases in
  docs/boot-and-update.md.
- Never fork Buildroot, the kernel or RAUC: pin releases, keep patch files.
- Record decisions that are hard to undo as an ADR in `docs/adr/`.
- License: AGPL-3.0-or-later (`LICENSE`). Third-party components keep their
  own licenses; `make -C buildroot O=output/<build> legal-info` lists them.
