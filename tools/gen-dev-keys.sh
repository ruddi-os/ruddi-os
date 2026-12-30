#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Creates a development signing CA and a code-signing certificate for RAUC
# bundles, if they do not exist yet. Used by local and CI builds only.
# Release builds pass RUDDI_RAUC_KEYRING and sign offline (plan section 10).
#
# Usage: gen-dev-keys.sh <directory>

set -eu

dir=${1:?usage: $0 <directory>}

if [ -s "$dir/signing.cert.pem" ] && [ -s "$dir/signing.key.pem" ] && [ -s "$dir/ca.cert.pem" ]; then
	exit 0
fi

mkdir -p "$dir"
chmod 700 "$dir"
cd "$dir"

cat >openssl.cnf <<'CNF'
[req]
distinguished_name = dn
prompt = no
[dn]
O = RuDDI OS development
CN = RuDDI OS development
[v3_ca]
basicConstraints = critical,CA:true
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[v3_signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
CNF

openssl ecparam -name prime256v1 -genkey -noout -out ca.key.pem
openssl req -new -x509 -config openssl.cnf -extensions v3_ca -days 3650 \
	-subj "/O=RuDDI OS development/CN=RuDDI OS development CA" \
	-key ca.key.pem -out ca.cert.pem

openssl ecparam -name prime256v1 -genkey -noout -out signing.key.pem
openssl req -new -config openssl.cnf \
	-subj "/O=RuDDI OS development/CN=RuDDI OS development bundle signing" \
	-key signing.key.pem -out signing.csr.pem
openssl x509 -req -extfile openssl.cnf -extensions v3_signing -days 3650 \
	-in signing.csr.pem -CA ca.cert.pem -CAkey ca.key.pem -CAcreateserial \
	-out signing.cert.pem

rm -f signing.csr.pem
chmod 600 ./*.key.pem
echo "gen-dev-keys: created development RAUC keys in $dir (not for releases)" >&2
