#!/usr/bin/env bash
# Generates realistic traffic against the Contoso Orders API.
#   ./scripts/traffic.sh [minutes] [requests-per-second]      defaults: 10 minutes, 3 rps
# Mix: 50% create order, 25% read order, 10% list orders, 10% recommend, 5% products.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require API_URL

MINUTES="${1:-10}"
RPS="${2:-3}"
END=$(( $(date +%s) + MINUTES * 60 ))

WORK=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$WORK"' EXIT
: > "$WORK/results"
: > "$WORK/ids"

CUSTOMERS="Fabrikam Northwind Adatum Tailspin Wingtip Litware Proseware Relecloud"
PRODUCTS="laptop monitor keyboard mouse headset webcam dock"

pick() { # pick <space separated list>
  set -- $1
  shift $(( RANDOM % $# ))
  echo "$1"
}

one_request() {
  roll=$(( RANDOM % 100 ))
  if [ "$roll" -lt 50 ] || [ ! -s "$WORK/ids" ]; then
    body="{\"customer\":\"$(pick "$CUSTOMERS")\",\"product\":\"$(pick "$PRODUCTS")\",\"quantity\":$(( RANDOM % 4 + 1 ))}"
    out=$(curl -s -m 60 -o "$WORK/body.$$.$RANDOM" -w '%{http_code} %{time_total} %{filename_effective}' \
      -X POST -H 'Content-Type: application/json' -d "$body" "$API_URL/orders" || echo "000 0 -")
    file=${out##* }
    if [ -f "$file" ]; then
      id=$(sed -n 's/.*"id":"\([0-9a-f-]\{36\}\)".*/\1/p' "$file")
      [ -n "$id" ] && echo "$id" >> "$WORK/ids"
      rm -f "$file"
    fi
    echo "POST /orders ${out% *}" >> "$WORK/results"
  elif [ "$roll" -lt 75 ]; then
    id=$(tail -n 40 "$WORK/ids" | awk -v n="$RANDOM" '{ line[NR] = $0 } END { if (NR) print line[(n % NR) + 1] }')
    echo "GET /orders/{id} $(curl -s -m 60 -o /dev/null -w '%{http_code} %{time_total}' "$API_URL/orders/$id" || echo '000 0')" >> "$WORK/results"
  elif [ "$roll" -lt 85 ]; then
    echo "GET /orders $(curl -s -m 60 -o /dev/null -w '%{http_code} %{time_total}' "$API_URL/orders?limit=10" || echo '000 0')" >> "$WORK/results"
  elif [ "$roll" -lt 95 ]; then
    echo "GET /recommend $(curl -s -m 60 -o /dev/null -w '%{http_code} %{time_total}' "$API_URL/recommend?product=$(pick "$PRODUCTS")" || echo '000 0')" >> "$WORK/results"
  else
    echo "GET /products $(curl -s -m 60 -o /dev/null -w '%{http_code} %{time_total}' "$API_URL/products" || echo '000 0')" >> "$WORK/results"
  fi
}

summary() {
  awk '{ total++; code[$3]++; sum += $4 } END {
    printf "  %d requests, avg %.0f ms |", total, total ? 1000 * sum / total : 0
    for (c in code) printf " HTTP %s: %d", c, code[c]
    printf "\n"
  }' "$WORK/results"
}

info "Sending ~${RPS} requests/second to $API_URL for ${MINUTES} minute(s). Ctrl+C to stop."
info "First requests can take up to a minute if the serverless database is resuming."
tick=0
while [ "$(date +%s)" -lt "$END" ]; do
  i=0
  while [ "$i" -lt "$RPS" ]; do
    one_request &
    i=$(( i + 1 ))
  done
  sleep 1
  tick=$(( tick + 1 ))
  [ $(( tick % 15 )) -eq 0 ] && summary
done
wait
info "Done"
summary
