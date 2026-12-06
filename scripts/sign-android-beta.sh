#!/bin/bash
set -euo pipefail
: "${ENO_KEYSTORE:?Set ENO_KEYSTORE to the existing beta PKCS12 keystore}"
: "${ENO_PASSWORD_FILE:?Set ENO_PASSWORD_FILE to its private password file}"
: "${APKSIGNER:?Set APKSIGNER to your Android SDK build-tools apksigner}"
if [[ $# != 2 ]]; then
  echo "Usage: sign-android-beta.sh INPUT.apk OUTPUT.apk" >&2
  exit 2
fi
"$APKSIGNER" sign --ks "$ENO_KEYSTORE" --ks-key-alias eno-beta \
  --ks-pass "file:$ENO_PASSWORD_FILE" --out "$2" "$1"
"$APKSIGNER" verify --verbose --print-certs "$2"
