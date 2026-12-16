#!/bin/bash
# Signed URL proof: upload a file, get the 302 to a V4 signed URL (TTL 300 s), download it, wait for expiry, show it now fails.
source "$(dirname "$0")/env.sh"
BASE="https://$LB_IP"
ID=$(curl -sk -X POST "$BASE/api/items" -H 'content-type: application/json' -d '{"title":"signed url test","description":"attachment"}' | jq -r .id)
echo "item id: $ID"
echo "hello from $PREFIX $(date -u +%T)" > /tmp/hello.txt
curl -sk -X POST "$BASE/api/items/$ID/attachment" -F "file=@/tmp/hello.txt;type=text/plain" | jq -c .
LOC=$(curl -sk -o /dev/null -w '%{redirect_url}' "$BASE/api/items/$ID/attachment")
echo "redirect to: ${LOC%%\?*}?<signature hidden>"
echo "$LOC" | grep -o 'X-Goog-Expires=[0-9]*' || true
echo "download now:"; curl -s -w '\nHTTP %{http_code}\n' "$LOC"
echo "waiting 310 s for the URL to expire ..."; sleep 310
echo "download after expiry:"; curl -s -o /dev/null -w 'HTTP %{http_code}\n' "$LOC"
