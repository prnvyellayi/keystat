#!/bin/sh
# Creates a signing identity for local builds, once.
#
# Without a fixed identity each build is ad-hoc signed, macOS sees every build as a different app,
# and the Input Monitoring grant is lost on every rebuild. A self-signed certificate gives all
# local builds the same identity, so the grant survives. It is for this Mac only: it is not a
# Developer ID, and other Macs will not trust it.
#
# The identity lives in its own keychain (keystat-signing.keychain-db) with a random password kept
# beside it, so signing never prompts and your login keychain is not touched.
#
#   scripts/dev-signing.sh            create it if missing, and print its name
#   scripts/dev-signing.sh --remove   delete the keychain and the identity
set -eu

NAME="Keystat Local Signing"
DIR="$HOME/Library/Application Support/Keystat-dev-signing"
KEYCHAIN="$HOME/Library/Keychains/keystat-signing.keychain-db"

current_keychains() { security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//'; }

if [ "${1:-}" = "--remove" ]; then
    current_keychains | grep -v "keystat-signing" | tr '\n' '\0' | xargs -0 security list-keychains -d user -s
    security delete-keychain "$KEYCHAIN" 2>/dev/null || true
    rm -rf "$DIR"
    echo "Removed the local signing identity."
    exit 0
fi

if [ -f "$KEYCHAIN" ] && [ -f "$DIR/password" ]; then
    security unlock-keychain -p "$(cat "$DIR/password")" "$KEYCHAIN"
    if security find-identity -p codesigning "$KEYCHAIN" | grep -q "$NAME"; then
        echo "$NAME"
        exit 0
    fi
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASSWORD="$(openssl rand -hex 24)"
( umask 077; printf '%s' "$PASSWORD" > "$DIR/password" )

cat > "$WORK/cert.conf" <<CONF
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
CONF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.conf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" >/dev/null 2>&1
# -legacy: the system keychain reads the older PKCS#12 encryption only.
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASSWORD" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASSWORD"

security delete-keychain "$KEYCHAIN" 2>/dev/null || true
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"          # no auto-lock
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
# Add it to the search list, keeping what is already there.
{ current_keychains; echo "$KEYCHAIN"; } | sort -u | tr '\n' '\0' | xargs -0 security list-keychains -d user -s

echo "$NAME"
