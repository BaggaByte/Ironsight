#!/usr/bin/env bash
# Use disposable credentials only on the isolated CI runner.
set -euo pipefail
work=$(mktemp -d)
export DASHBOARD_TLS_DIR="$work/pub"
mkdir "$DASHBOARD_TLS_DIR"
docker compose -f compose.dashboard.yaml config --quiet
config="$PWD/deploy/dashboard/nginx.conf"
cd "$work"
openssl req -new -newkey rsa:2048 -nodes -x509 -days 1 -subj /CN=TestCA \
  -keyout ca.key -out pub/operators.crt
for role in server operator; do
  openssl req -new -newkey rsa:2048 -nodes -subj /CN="$role" \
    -keyout "$role.key" -out "$role.csr"
  openssl x509 -req -days 1 -in "$role.csr" -CA pub/operators.crt -CAkey ca.key \
    -CAcreateserial -extfile <(printf 'subjectAltName=IP:127.0.0.1\n') -out "$role.crt"
done
mv server.key server.crt pub/
chmod 644 pub/server.key
docker run -d --name operator-gateway --network container:ui-check \
  --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp \
  --user 101:101 -v "$config:/etc/nginx/nginx.conf:ro" -v "$work/pub:/run/tls:ro" \
  --entrypoint nginx nginx:stable-alpine -g 'daemon off;'
sleep 2
url=https://127.0.0.1:8443/
# Only the test client receives the ephemeral operator key.
mkdir client
cp pub/operators.crt operator.crt operator.key client/
request() {
  docker run --rm --network container:ui-check --cap-drop ALL --read-only \
    --user "$(id -u):$(id -g)" -v "$work/client:/client:ro" -w /client curlimages/curl:latest \
    --max-time 10 -sS --cacert operators.crt -o /dev/null -w '%{http_code}' "$@" "$url"
}
test "$(request)" = 400
test "$(request --cert operator.crt --key operator.key)" = 200
test "$(request --cert operator.crt --key operator.key -X POST)" = 403
