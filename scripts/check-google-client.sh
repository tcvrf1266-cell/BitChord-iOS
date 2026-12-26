#!/bin/bash
# Asks Google whether the TV's and the computer's own client can sign a listener in to the shared
# profile, before a build goes out with it. Says nothing of its keys. Without keys it passes: that
# build leaves the page out.
#   CLIENT_ID=... CLIENT_SECRET=... scripts/check-google-client.sh
set -uo pipefail
if [ -z "${CLIENT_ID:-}" ] || [ -z "${CLIENT_SECRET:-}" ]; then
  there() { [ -n "$1" ] && echo there || echo missing; }
  echo "::notice::Profile sync left out: TV_GOOGLE_CLIENT_ID is $(there "${CLIENT_ID:-}"), TV_GOOGLE_CLIENT_SECRET is $(there "${CLIENT_SECRET:-}")"
  exit 0
fi
ask() { curl -sS --retry 4 --retry-all-errors --max-time 30 "$@"; }
python=$(command -v python3 || command -v python)
word() { "$python" -c 'import json,sys
try: d = json.load(sys.stdin)
except Exception: d = {}
print("ok" if "device_code" in d else d.get("error") or d.get("error_code") or "no answer")'; }
code=$(ask --data-urlencode "client_id=$CLIENT_ID" --data-urlencode "scope=https://www.googleapis.com/auth/drive.appdata" https://oauth2.googleapis.com/device/code | word)
# A made-up code: a right secret gets as far as being told so.
secret=$(ask --data-urlencode "client_id=$CLIENT_ID" --data-urlencode "client_secret=$CLIENT_SECRET" --data-urlencode "device_code=none" \
  --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:device_code" https://oauth2.googleapis.com/token | word)
echo "sign-in code: $code; secret: $secret"
if [ "$code" != ok ]; then
  for scope in drive.appdata drive.appfolder drive.file "drive.appdata https://www.googleapis.com/auth/drive.file" youtube.readonly; do
    printf '%s: ' "$scope"
    ask --data-urlencode "client_id=$CLIENT_ID" --data-urlencode "scope=https://www.googleapis.com/auth/$scope" https://oauth2.googleapis.com/device/code |
      "$python" -c 'import json,sys
d = json.load(sys.stdin); print("ok" if "device_code" in d else (d.get("error"), d.get("error_description")))'
  done
fi
[ "$code" = ok ] || { echo "::error::Google refuses the profile's client: $code"; exit 1; }
[ "$secret" != invalid_client ] || { echo "::error::Google refuses the profile's client secret"; exit 1; }
