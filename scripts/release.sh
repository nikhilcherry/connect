#!/usr/bin/env bash
# Builds the public app: a signed APK for direct install and an AAB for Google Play.
#   scripts/release.sh             both
#   scripts/release.sh apk|aab     just one
# Settings come from .env.production (see .env.production.example). It refuses to
# build something that would be broken in people's hands.
set -euo pipefail
cd "$(dirname "$0")/.."
die() { echo "release: $*" >&2; exit 1; }
[ -f .env.production ] || die "no .env.production; copy .env.production.example"
set -a; . ./.env.production; set +a
: "${SUPABASE_URL:?}" "${SUPABASE_ANON_KEY:?}" "${SCAN_BASE_URL:?}"
[[ "$SUPABASE_URL" == https://* && "$SCAN_BASE_URL" == https://* ]] || die "production addresses must be https"
[ -f app/android/key.properties ] || die "no signing key; run scripts/make-upload-key.sh"
if [ -z "${FIREBASE_API_KEY:-}${ALLOW_NO_PUSH:-}" ]; then
  die "Firebase isn't set, so a closed app would get no alerts. Set FIREBASE_*, or ALLOW_NO_PUSH=1 for a test build."
fi
health="$(curl -fsS -m 20 -X POST -H 'content-type: application/json' -H "apikey: $SUPABASE_ANON_KEY" -d '{"action":"health"}' "$SUPABASE_URL/functions/v1/scan")" \
  || die "the backend at $SUPABASE_URL is not healthy; run scripts/deploy.sh first"
[[ "$health" == *'"push":true'* || -n "${ALLOW_NO_PUSH:-}" ]] || die "the server has no FCM_SERVICE_ACCOUNT secret, so it can't push"
defs=(--dart-define=SUPABASE_URL="$SUPABASE_URL" --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY"
      --dart-define=SCAN_BASE_URL="$SCAN_BASE_URL" --dart-define=APP_URL="$SCAN_BASE_URL/get")
grep -q '^maps.key=.' app/android/local.properties 2>/dev/null && defs+=(--dart-define=GOOGLE_MAPS=true)
[ -n "${V2V_RELAY_URL:-}" ] && defs+=(--dart-define=V2V_RELAY_URL="$V2V_RELAY_URL")
for k in FIREBASE_API_KEY FIREBASE_APP_ID FIREBASE_SENDER_ID FIREBASE_PROJECT_ID; do
  [ -n "${!k:-}" ] && defs+=(--dart-define="$k=${!k}")
done
export CONNECT_LABS=false
unset CONNECT_ID_SUFFIX
cd app
FLUTTER="$(command -v flutter || echo "$HOME/flutter/bin/flutter")"
if [ "${1:-apk}" = apk ]; then
  "$FLUTTER" build apk --release --split-per-abi --target-platform android-arm64 "${defs[@]}"
  ls -lh build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
fi
if [ "${1:-aab}" = aab ]; then
  "$FLUTTER" build appbundle --release --target-platform android-arm,android-arm64 "${defs[@]}"
  ls -lh build/app/outputs/bundle/release/app-release.aab
fi
