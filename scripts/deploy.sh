#!/usr/bin/env bash
# Puts the backend and the scan page live, then checks them.
#   scripts/deploy.sh            everything
#   scripts/deploy.sh check      only the checks
# Settings come from .env.production. Needs `supabase login` and `vercel login`.
set -euo pipefail
cd "$(dirname "$0")/.."
die() { echo "deploy: $*" >&2; exit 1; }
[ -f .env.production ] || die "no .env.production; copy .env.production.example"
set -a; . ./.env.production; set +a
: "${SUPABASE_REF:?}" "${SUPABASE_URL:?}" "${SUPABASE_ANON_KEY:?}" "${SCAN_BASE_URL:?}"
[[ "$SUPABASE_URL" == "https://$SUPABASE_REF.supabase.co" ]] || die "SUPABASE_URL and SUPABASE_REF are different projects"
# The hiring project holds applicants' data and Connect must not share it.
[ "$SUPABASE_REF" != luindvflrxpsaxpdqidx ] || die "that is the DriveLink Hiring project; Connect needs its own"

scan() { curl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -H "apikey: $SUPABASE_ANON_KEY" "${@:2}" -d "$1" "$SUPABASE_URL/functions/v1/scan"; }
check() {
  local bad=0
  expect() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1 (got $2, want $3)"; bad=1; fi; }
  expect "backend healthy" "$(scan '{"action":"health"}')" 200
  expect "unknown tag is not found" "$(scan '{"action":"lookup","code":"ZZZZZZZZ"}')" 404
  expect "anonymous sign-in works" "$(curl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H "apikey: $SUPABASE_ANON_KEY" -H 'content-type: application/json' -d '{}' "$SUPABASE_URL/auth/v1/signup")" 200
  for p in / /t/ZZZZZZZZ /privacy /get /trip /v; do
    expect "page $p" "$(curl -s -m 20 -o /dev/null -w '%{http_code}' "$SCAN_BASE_URL$p")" 200
  done
  curl -s -m 20 "$SCAN_BASE_URL/config.js" | grep -q "$SUPABASE_URL" && echo "ok    the page talks to this backend" || { echo "FAIL  the page talks to another backend"; bad=1; }
  # A sender must not get a fresh identity by faking the forwarded address.
  local last=""
  for i in 1 2 3 4 5 6; do last="$(scan '{"action":"plate","plate":"ZZ00ZZ0000"}' -H "x-forwarded-for: 203.0.113.$i")"; done
  expect "faked addresses don't dodge the limit" "$last" 429
  return $bad
}
if [ "${1:-}" = check ]; then check; exit; fi

supabase link --project-ref "$SUPABASE_REF"
supabase db push
supabase config push --project-ref "$SUPABASE_REF"
# Made once: changing the salt would forget who is blocked.
if ! supabase secrets list --project-ref "$SUPABASE_REF" | grep -q SCAN_IP_SALT; then
  supabase secrets set --project-ref "$SUPABASE_REF" SCAN_IP_SALT="$(openssl rand -hex 32)" >/dev/null && echo "salt set"
fi
if [ -n "${FCM_SERVICE_ACCOUNT_FILE:-}" ]; then
  supabase secrets set --project-ref "$SUPABASE_REF" FCM_SERVICE_ACCOUNT="$(cat "$FCM_SERVICE_ACCOUNT_FILE")" >/dev/null && echo "push key set"
fi
supabase functions deploy scan notify --no-verify-jwt --project-ref "$SUPABASE_REF"

cat > web/config.js <<JS
// Written by scripts/deploy.sh. Both values are public by design: the
// publishable key only reaches what RLS and the scan function allow.
// Local dev: web/serve.py serves config.local.js instead when it exists.
window.CONNECT_CONFIG = {
  supabaseUrl: "$SUPABASE_URL",
  anonKey: "$SUPABASE_ANON_KEY",
  // Where /get sends people. Leave empty until there is something to install.
  playUrl: "${PLAY_URL:-}",
  apkUrl: "${APK_URL:-}",
};
JS
(cd web && vercel deploy --prod --yes)
check
