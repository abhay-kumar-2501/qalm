#!/bin/bash
# Creates a self-signed code-signing identity "qalm Local Signing" in your login keychain.
# qalm's build script signs with it, so macOS keeps qalm's permissions across rebuilds.
# Safe to re-run: it does nothing if the identity already exists.
# macOS may ask for your login password once (to trust the certificate for code signing).
set -euo pipefail
NAME="qalm Local Signing"
KC="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists. Nothing to do."
  security find-identity -p codesigning "$KC" | grep "$NAME" || true
  exit 0
fi

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS="$(openssl rand -hex 16)"   # throwaway, only protects the temp file below

cat > "$TMP/cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout "pass:$PASS" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 2>/dev/null

security import "$TMP/id.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign
echo "Trusting the certificate for code signing (macOS may ask for your password)..."
security add-trusted-cert -r trustRoot -p codeSign -k "$KC" "$TMP/cert.pem"

echo
security find-identity -v -p codesigning "$KC" | grep "$NAME" && echo "Done: \"$NAME\" is ready."
