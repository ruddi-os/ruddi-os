#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Checks tools/image-sbom.py with a made-up build.

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

mkdir -p "$out/target/usr/lib" "$out/host/opt/ext-toolchain" "$out/build/ruddi-core-1.0.0"
printf 'IMAGE_ID=ruddi-os-rpi1\nIMAGE_VERSION=1.2.3\n' >"$out/target/usr/lib/os-release"
cat >"$out/host/opt/ext-toolchain/summary.csv" <<'CSV'
"PACKAGE","VERSION","LICENSE"
"gcc-final","16.2.0","GPL-3.0-with-GCC-exception"
"glibc","2.44-36-gabc","LGPL-2.1+, others"
"gdb","17.1","GPL-3.0+"
"gcc-final","16.2.0","host"
CSV
cat >"$out/build/ruddi-core-1.0.0/ruddi-core.cdx.json" <<'JSON'
{"components": [
  {"bom-ref": "pkg:cargo/ruddi-dnsd@1.0.0", "purl": "pkg:cargo/ruddi-dnsd@1.0.0"},
  {"bom-ref": "pkg:cargo/rustls@0.23.1", "purl": "pkg:cargo/rustls@0.23.1"}],
 "dependencies": [
  {"ref": "pkg:cargo/ruddi-dnsd@1.0.0", "dependsOn": ["pkg:cargo/rustls@0.23.1"]}]}
JSON
cat >"$out/theirs.json" <<'JSON'
{"components": [
  {"bom-ref": "busybox", "pedigree": {"patches": [{"diff": "long"}]}, "properties": []},
  {"bom-ref": "host-cmake"}, {"bom-ref": "ruddi-core", "version": "1.0.0"}, {"bom-ref": "skeleton-init-common"},
  {"bom-ref": "toolchain-external-bootlin"}],
 "dependencies": [
  {"ref": "buildroot", "dependsOn": ["busybox", "host-cmake", "ruddi-core", "toolchain-external-bootlin"]},
  {"ref": "busybox", "dependsOn": ["host-cmake"]},
  {"ref": "host-cmake", "dependsOn": []}],
 "vulnerabilities": [
  {"id": "CVE-2", "affects": [{"ref": "busybox"}]},
  {"id": "CVE-1", "affects": [{"ref": "host-cmake"}]}]}
JSON

SOURCE_DATE_EPOCH=0 python3 "$root/tools/image-sbom.py" "$out" <"$out/theirs.json" >"$out/list.json"

check() { # what, jq filter, expected
	got=$(jq -c "$2" "$out/list.json")
	[ "$got" = "$3" ] || { echo "FAIL $1: $got, expected $3" >&2; exit 1; }
}
check "components of the image only" '[.components[]."bom-ref"]' \
	'["busybox","glibc","libgcc","pkg:cargo/ruddi-dnsd@1.0.0","pkg:cargo/rustls@0.23.1","ruddi-core"]'
check "the image" '[.metadata.timestamp, .metadata.component.name, .metadata.component.version]' \
	'["1970-01-01T00:00:00Z","ruddi-os-rpi1","1.2.3"]'
check "patches without their text" '.components[0].pedigree.notes' \
	'"with 1 patches from Buildroot or RuDDI OS"'
check "the C library's version" '.components[1].cpe' '"cpe:2.3:a:gnu:glibc:2.44:*:*:*:*:*:*:*"'
check "what needs what" '[.dependencies[] | select(.ref == "ruddi-os-rpi1" or .ref == "ruddi-core") | .dependsOn]' \
	'[["pkg:cargo/ruddi-dnsd@1.0.0"],["busybox","glibc","libgcc","ruddi-core"]]'
check "known problems of the image only" '[.vulnerabilities[].id]' '["CVE-2"]'
echo "all image list tests passed"
