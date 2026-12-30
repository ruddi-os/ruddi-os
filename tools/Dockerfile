# Build environment for RuDDI OS images (plan section 3.2: "built in a pinned
# container"). tools/build.sh builds and uses it.
# The base image is pinned by digest (the multi-arch index of debian:13-slim
# on 2026-12-28), so every build starts from the same bytes. To move to a
# newer one, for security fixes, look up the digest of the tag and replace
# it here in a commit of its own:
#   skopeo inspect --raw docker://docker.io/library/debian:13-slim | sha256sum
# The packages below still come from the live Debian archive; pinning them
# too (snapshot.debian.org) is part of the reproducible-build work.
FROM docker.io/library/debian:13-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

# Buildroot's host requirements (manual, "System requirements"), plus what the
# RuDDI OS scripts and checks use.
RUN apt-get update && apt-get install -y --no-install-recommends \
	bc binutils build-essential bzip2 ca-certificates cpio diffutils file \
	findutils gawk git gzip libncurses-dev make openssl patch perl python3 \
	rsync sed tar unzip wget xz-utils zstd \
	jq mtools dosfstools e2fsprogs fdisk squashfs-tools shellcheck \
	&& rm -rf /var/lib/apt/lists/*

# systemd's build needs a UTF-8 locale on the host; Debian's C.UTF-8 is built in.
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8

# tools/build.sh runs the container as the calling user (never root), so
# output/ and dl/ stay owned by them.
WORKDIR /src
