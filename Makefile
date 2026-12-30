# SPDX-License-Identifier: AGPL-3.0-or-later
# Shortcuts. Everything here is a thin wrapper around tools/.

BUILDS := rpi1 rpi2 rpi3-5 qemu-aarch64

.PHONY: help all check defconfigs qemu $(BUILDS)

help:
	@echo "make rpi1|rpi2|rpi3-5|qemu-aarch64  build one image (in a container)"
	@echo "make all                            build all four"
	@echo "make check                          lint and tests, no image build"
	@echo "make defconfigs                     regenerate configs/ from configs/fragments/"
	@echo "make qemu                           boot the qemu-aarch64 image"

$(BUILDS):
	sh tools/build.sh $@

all: $(BUILDS)

check:
	sh tools/check.sh

defconfigs:
	sh tools/gen-defconfigs.sh

qemu:
	sh tools/run-qemu.sh
