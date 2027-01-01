#!/usr/bin/env bash
# Makes the key that signs every release, once. Losing it means installed apps can't
# be updated, so back up the folder it prints. Nothing here goes into git.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="${CONNECT_KEY_DIR:-$HOME/.config/drivelink-connect}"
PROPS=app/android/key.properties
[ -e "$DIR/upload.jks" ] || [ -e "$PROPS" ] && { echo "A key already exists ($DIR/upload.jks or $PROPS). Not touching it."; exit 1; }
umask 077
mkdir -p "$DIR"
PASS="$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)"
KEY_PASS="$PASS" keytool -genkeypair -keystore "$DIR/upload.jks" -storetype PKCS12 -alias upload \
  -keyalg RSA -keysize 4096 -validity 10950 -storepass:env KEY_PASS -keypass:env KEY_PASS \
  -dname "CN=DriveLink Connect" >/dev/null 2>&1
printf 'storeFile=%s\nstorePassword=%s\nkeyAlias=upload\nkeyPassword=%s\n' "$DIR/upload.jks" "$PASS" "$PASS" > "$PROPS"
cp "$PROPS" "$DIR/key.properties"
echo "Key made. Back up this folder somewhere safe: $DIR"
