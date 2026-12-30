#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""List every component of an image with its version (CycloneDX 1.6).

Usage: make show-info | generate-cyclonedx | tools/image-sbom.py <output/build>

tools/build.sh runs it after every full build. Buildroot's own list has the
packages; this script leaves out what only the build computer uses and adds
what Buildroot cannot see: the C library inside the prebuilt toolchain and the
Rust libraries inside ntpd-rs and ruddi-core. The same build gives the same
file.
"""

import csv
import glob
import json
import os
import subprocess
import sys
import time
import tomllib

# Not software: directory trees and a wrapper around the toolchain.
SKIP = ("skeleton", "toolchain")
TOOLCHAIN = "toolchain-external-bootlin"
# From the toolchain, only these end up in the image.
FROM_TOOLCHAIN = {"glibc": "glibc", "gcc-final": "libgcc"}


def from_toolchain(out):
    """The runtime libraries of the prebuilt toolchain, from its own list."""
    found = {}
    with open(f"{out}/host/opt/ext-toolchain/summary.csv", newline="") as f:
        for row in csv.DictReader(f):
            name = FROM_TOOLCHAIN.get(row["PACKAGE"])
            # The list goes on with the packages of the build computer.
            if name and name not in found:
                found[name] = {
                    "bom-ref": name,
                    "type": "library",
                    "name": name,
                    "version": row["VERSION"],
                    "licenses": [{"license": {"name": row["LICENSE"]}}],
                }
                # 2.44-36-g2d5421ffca88: 36 fixes after 2.44.
                release = row["VERSION"].split("-")[0]
                if name == "glibc":
                    found[name]["cpe"] = f"cpe:2.3:a:gnu:glibc:{release}:*:*:*:*:*:*:*"
    if len(found) != len(FROM_TOOLCHAIN):
        sys.exit("image-sbom: the toolchain's list lacks a library")
    return list(found.values())


def from_cargo(out, package, version, options):
    """The Rust libraries in a package that Buildroot built with Cargo."""
    source = f"{out}/build/{package}-{version}"
    with open(f"{source}/Cargo.lock", "rb") as f:
        locked = {(p["name"], p["version"]): p for p in tomllib.load(f)["package"]}
    host = f"{os.path.abspath(out)}/host"
    targets = [os.path.basename(os.path.dirname(d)) for d in glob.glob(f"{source}/target/*/release")]
    target = next(t for t in targets if t != "target")
    tree = subprocess.run(
        [f"{host}/bin/cargo", "tree", "--locked", "--offline", "--prefix=depth",
         "--format= {p}|{l}", "--edges=normal,no-proc-macro", "--target", target, *options],
        cwd=source, check=True, text=True, stdout=subprocess.PIPE,
        env={"PATH": f"{host}/bin:/usr/bin:/bin", "CARGO_HOME": f"{host}/share/cargo"},
    ).stdout
    components, needs, above = {}, {}, []
    for line in filter(None, tree.splitlines()):
        left, _, license_ = line.partition("|")
        depth, name, version = left.split()[:3]
        version = version.removeprefix("v")
        ref = package if depth == "0" else f"pkg:cargo/{name}@{version}"
        del above[int(depth):]
        if above:
            needs.setdefault(above[-1], set()).add(ref)
        above.append(ref)
        needs.setdefault(ref, set())
        if depth == "0" or ref in components:
            continue
        components[ref] = {
            "bom-ref": ref,
            "type": "library",
            "name": name,
            "version": version,
            "purl": ref,
            # "(*)" marks a library whose needs were listed before.
            "licenses": [{"expression": license_.removesuffix(" (*)").replace("/", " OR ")}],
            "hashes": [{"alg": "SHA-256", "content": locked[name, version]["checksum"]}],
        }
    return list(components.values()), needs


def main():
    (out,) = sys.argv[1:]
    with open(f"{out}/target/usr/lib/os-release") as f:
        release = dict(line.rstrip().split("=", 1) for line in f if "=" in line)
    name = release["IMAGE_ID"].strip('"')
    version = release["IMAGE_VERSION"].strip('"')
    theirs = json.load(sys.stdin)
    components, needs = {}, {}

    def add(new, new_needs):
        for c in new:
            components.setdefault(c["bom-ref"], c)
        for ref, more in new_needs.items():
            needs.setdefault(ref, set()).update(more)

    for c in theirs["components"]:
        if c["bom-ref"].startswith("host-") or c["bom-ref"].startswith(SKIP):
            continue
        # The text of every patch would be most of the file.
        patches = c.pop("pedigree", {}).get("patches", [])
        if patches:
            c["pedigree"] = {"notes": f"with {len(patches)} patches from Buildroot or RuDDI OS"}
        c.pop("properties", None)
        add([c], {})
    libraries = from_toolchain(out)
    add(libraries, {})
    for d in theirs["dependencies"]:
        ref = name if d["ref"] == "buildroot" else d["ref"]
        if ref == name or ref in components:
            add([], {ref: {x for x in d["dependsOn"] if x in components}})
            if TOOLCHAIN in d["dependsOn"]:
                add([], {ref: {c["bom-ref"] for c in libraries}})

    if "ntpd-rs" in components:
        with open(f"{os.path.dirname(__file__)}/../package/ntpd-rs/ntpd-rs.mk") as f:
            options = next(l.partition("=")[2].split() for l in f if "CARGO_BUILD_OPTS" in l)
        add(*from_cargo(out, "ntpd-rs", components["ntpd-rs"]["version"], options))

    core = f"{out}/build/ruddi-core-{components['ruddi-core']['version']}/ruddi-core.cdx.json"
    if os.path.exists(core):
        with open(core) as f:
            core = json.load(f)
        own = [c["bom-ref"] for c in core["components"] if c["purl"].startswith("pkg:cargo/ruddi-")]
        add(core["components"], {d["ref"]: d["dependsOn"] for d in core["dependencies"]})
        add([], {"ruddi-core": own})
    else:
        print("image-sbom: this ruddi-core comes without its list; it is missing here", file=sys.stderr)

    epoch = int(os.environ.get("SOURCE_DATE_EPOCH", time.time()))
    affected = [
        v for v in theirs.get("vulnerabilities", [])
        if all(a["ref"] in components for a in v["affects"])
    ]
    json.dump(
        {
            "$schema": "http://cyclonedx.org/schema/bom-1.6.schema.json",
            "bomFormat": "CycloneDX",
            "specVersion": "1.6",
            "version": 1,
            "metadata": {
                "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch)),
                "component": {
                    "type": "firmware", "bom-ref": name, "name": name, "version": version,
                },
            },
            "components": sorted(components.values(), key=lambda c: c["bom-ref"]),
            "dependencies": [
                {"ref": ref, "dependsOn": sorted(more)} for ref, more in sorted(needs.items())
            ],
            "vulnerabilities": sorted(affected, key=lambda v: v["id"]),
        },
        sys.stdout, indent=1,
    )
    print()


if __name__ == "__main__":
    main()
