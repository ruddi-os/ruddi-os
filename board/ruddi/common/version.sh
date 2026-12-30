# shellcheck shell=bash
# Prints the RuDDI OS version for this build: RUDDI_VERSION if set (release
# builds), otherwise a development version from git. The version is a
# semantic version (MAJOR.MINOR.PATCH, optionally -something); a leading "v"
# is dropped, so RUDDI_VERSION=v0.1.0 and RUDDI_VERSION=0.1.0 are the same.
# sysd compares these versions to decide whether an update is newer.
ruddi_version() {
	local v
	if [ -n "${RUDDI_VERSION:-}" ]; then
		v=${RUDDI_VERSION#v}
	else
		local rev
		rev=$(git -C "$(dirname "${BASH_SOURCE[0]}")" describe --always --dirty --abbrev=12 2>/dev/null || true)
		v="0.0.0-dev${rev:+.$rev}"
	fi
	if ! [[ $v =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]]; then
		echo "version.sh: '$v' is not a version like 0.1.0 or 0.1.0-test" >&2
		return 1
	fi
	echo "$v"
}

# Prints the file name stem for a build: ruddi-os-v<version>-<build>, with
# anything after the version's "-" moved to the end, so 0.1.0-test on rpi1
# gives ruddi-os-v0.1.0-rpi1-test.
ruddi_image_name() {
	local version=$1 build=$2
	local core=${version%%-*}
	echo "ruddi-os-v$core-$build${version#"$core"}"
}
