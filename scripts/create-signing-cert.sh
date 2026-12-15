#!/usr/bin/env bash
# Create a self-signed identity once for repeated local builds. This does not
# create a Developer ID certificate or enable Apple notarization.
#
# Why a stable certificate matters: macOS privacy permissions (TCC: Accessibility, Screen Recording)
# are tied to the app's code signing "designated requirement". An ad-hoc signed app has no
# certificate, so its requirement is its exact code hash (cdhash); every update has a new cdhash and
# macOS silently drops the user's grants. An app signed with a certificate gets a requirement built
# from the bundle identifier and that certificate, which stays the same across updates, so grants
# survive. That only holds as long as the SAME certificate signs every release: losing it, or
# generating a new one, makes every user grant the permissions again.
#
# This script touches no keychain. It writes into an output directory (default: ~/glossa-signing, outside the repository,
# which you should move somewhere private and back up offline right after).
#
# Usage: scripts/create-signing-cert.sh [output-dir]
set -euo pipefail

COMMON_NAME="${GLOSSA_CERT_NAME:-Glossa Self-Signed Code Signing}"
DAYS=3650
OUT="${1:-$HOME/glossa-signing}"

umask 077
if [[ -L "$OUT" || -e "$OUT" ]]; then
  echo "error: $OUT already exists. Refusing to overwrite the existing certificate." >&2
  exit 1
fi
mkdir -p "$(dirname "$OUT")"
mkdir -m 700 "$OUT"

cat > "$OUT/openssl.cnf" <<EOF
[ req ]
distinguished_name = dn
prompt             = no
x509_extensions    = ext

[ dn ]
CN = $COMMON_NAME

[ ext ]
basicConstraints       = critical, CA:false
keyUsage               = critical, digitalSignature
extendedKeyUsage       = critical, codeSigning
subjectKeyIdentifier   = hash
EOF

echo "==> Creating a $DAYS-day RSA 2048 certificate: $COMMON_NAME"
openssl req -x509 -newkey rsa:2048 -sha256 -days "$DAYS" -nodes \
  -config "$OUT/openssl.cnf" \
  -keyout "$OUT/glossa-signing.key" -out "$OUT/glossa-signing.crt"

P12_PASSWORD="$(openssl rand -base64 24)"
# SHA1/3DES PBE is what `security import` reliably reads on every macOS version.
openssl pkcs12 -export \
  -inkey "$OUT/glossa-signing.key" -in "$OUT/glossa-signing.crt" \
  -name "$COMMON_NAME" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -passout stdin \
  -out "$OUT/glossa-signing.p12" <<< "$P12_PASSWORD"
printf '%s\n' "$P12_PASSWORD" > "$OUT/p12-password.txt"
base64 < "$OUT/glossa-signing.p12" | tr -d '\n' > "$OUT/glossa-signing.p12.base64"
rm -f "$OUT/openssl.cnf"

SHA1="$(openssl x509 -in "$OUT/glossa-signing.crt" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"

cat <<EOF

Created in $OUT/:
  glossa-signing.key          private key (secret)
  glossa-signing.crt          certificate (public)
  glossa-signing.p12          key + certificate (secret)
  glossa-signing.p12.base64   the .p12 as one line of base64 (secret)
  p12-password.txt            password of the .p12 (secret)

Certificate SHA-1: $SHA1

Next steps:
  1. Double-click glossa-signing.p12 to import it into your login keychain,
     using the password in p12-password.txt when prompted.
  2. Back up this directory securely outside any repository and never commit
     or share these files. Reuse the same certificate to keep permissions
     intact.
  3. Run scripts/install-dev.sh. If you renamed the certificate, set
     GLOSSA_SIGN_IDENTITY to the new name first.

Local builds require no release account. See docs/release.md for distribution details.
EOF
