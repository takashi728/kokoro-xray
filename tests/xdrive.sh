#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
TMP="$(mktemp -d)"
declare -a PIDS=()
cleanup() {
    local pid
    for pid in "${PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
    done
    for pid in "${PIDS[@]}"; do
        wait "$pid" 2>/dev/null || true
    done
    rm -rf -- "$TMP"
}
trap cleanup EXIT

XRAY_BIN="${XRAY_BIN:-$(command -v xray || true)}"
export HOME="$TMP" KOKORO_ROOT="$ROOT" KOKORO_PUBLIC_ADDRESS=203.0.113.10
export KOKORO_TEST_PATH_ROOT="$TMP/paths"
export KOKORO_TEST_HYSTERIA_CERT_ROOT="$TMP/certs"
mkdir -p "$HOME/.kokoro-xray" "$TMP/paths" "$TMP/certs" "$TMP/xdrive-local"

if [[ -n "$XRAY_BIN" && -x "$XRAY_BIN" ]]; then
    cp "$XRAY_BIN" "$TMP/paths/xray"
fi

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=direct.example \
    -addext 'subjectAltName=DNS:direct.example' \
    -keyout "$TMP/certs/tls.key" -out "$TMP/certs/tls.crt" >/dev/null 2>&1

cp "$ROOT/.github/fixtures/edge-secrets.json" "$HOME/.kokoro-xray/secrets.json"
chmod 600 "$HOME/.kokoro-xray/secrets.json"

jq --arg cert "$TMP/certs/tls.crt" --arg key "$TMP/certs/tls.key" \
    --arg xbin "$TMP/paths/xray" \
    --arg xcfg "$TMP/paths/config.json" \
    --arg cbin "$TMP/paths/caddy" \
    --arg cfile "$TMP/paths/Caddyfile" \
    --arg gdir "$TMP/paths/geo" '
    .role = "edge"
    | .inbound.mode = "both"
    | .inbound.transport = "xhttp"
    | .inbound.vless_encryption.enabled = true
    | .inbound.tls.cdn_domain = "cdn.example.com"
    | .inbound.tls.domain = "direct.example"
    | .inbound.hysteria.enabled = false
    | .multinode.enabled = false
    | .paths.tls_cert = $cert
    | .paths.tls_key = $key
    | .paths.xray_bin = $xbin
    | .paths.xray_config = $xcfg
    | .paths.caddy_bin = $cbin
    | .paths.caddyfile = $cfile
    | .paths.geo_dir = $gdir
' "$ROOT/config.defaults.json" >"$HOME/.kokoro-xray/config.json"

# Ensure edge-secrets.json has valid VLESS Encryption keys if xray is available
if [[ -n "$XRAY_BIN" && -x "$XRAY_BIN" ]]; then
    vless_out="$("$XRAY_BIN" vlessenc)"
    dec_key="$(awk '/^Decryption:/{print $2; exit}' <<<"$vless_out")"
    enc_key="$(awk '/^Encryption:/{print $2; exit}' <<<"$vless_out")"
    if [[ -n "$dec_key" && -n "$enc_key" ]]; then
        jq --arg dec "$dec_key" --arg enc "$enc_key" '
            .inbound.vless_encryption.decryption = $dec
            | .inbound.vless_encryption.encryption = $enc
        ' "$HOME/.kokoro-xray/secrets.json" >"$TMP/sec.tmp"
        mv "$TMP/sec.tmp" "$HOME/.kokoro-xray/secrets.json"
        chmod 600 "$HOME/.kokoro-xray/secrets.json"
    fi
fi

# Give reverse a distinct valid UUID for combined reverse+xdrive checks
jq '.inbound.reverse_uuid = "11111111-2222-3333-4444-555555555555"' \
    "$HOME/.kokoro-xray/secrets.json" >"$TMP/sec.tmp"
mv "$TMP/sec.tmp" "$HOME/.kokoro-xray/secrets.json"
chmod 600 "$HOME/.kokoro-xray/secrets.json"

source "$ROOT/lib/xdrive.sh"
source "$ROOT/lib/preflight.sh"
source "$ROOT/lib/link.sh"
source "$ROOT/lib/health.sh"

kokoro_ensure_state

# Override root check for non-root unit tests of CLI mutations
kokoro_need_root() { :; }

fails() {
    if ("$@" </dev/null) >"$TMP/rejected" 2>"$TMP/error"; then
        echo "unexpected success: $*" >&2
        exit 1
    fi
}

render() {
    jq -n -f "$ROOT/lib/render.jq" --slurpfile cfg "$KOKORO_CONFIG" \
        --slurpfile sec "$KOKORO_SECRETS"
}

cli() { bash "$ROOT/kokoro-xray.sh" "$@"; }

# Sample Nextcloud WebDAV template JSON
cat >"$TMP/nextcloud-template.json" <<'JSON'
{
  "put": {
    "method": "PUT",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/{{name}}",
    "headers": {
      "Authorization": "Basic {{secret0}}"
    }
  },
  "get": {
    "method": "GET",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/{{name}}",
    "headers": {
      "Authorization": "Basic {{secret0}}"
    }
  },
  "delete": {
    "method": "DELETE",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/{{name}}",
    "headers": {
      "Authorization": "Basic {{secret0}}"
    }
  },
  "list": {
    "method": "PROPFIND",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/",
    "headers": {
      "Authorization": "Basic {{secret0}}",
      "Depth": "1"
    }
  }
}
JSON

# ---------------------------------------------------------------------------
# 1. CLI & validation checks
# ---------------------------------------------------------------------------
# Reject local service without KOKORO_XDRIVE_ALLOW_LOCAL=1
kokoro_cfg_set '.inbound.xdrive.enabled' 'true'
kokoro_cfg_set_str '.inbound.xdrive.service' 'local'
kokoro_cfg_set_str '.inbound.xdrive.remote_folder' "$TMP/xdrive-local"
fails kokoro_xdrive_validate_config
KOKORO_XDRIVE_ALLOW_LOCAL=1 kokoro_xdrive_validate_config
# Reject h3 alpn on local
kokoro_cfg_set_str '.inbound.xdrive.alpn' 'h3'
KOKORO_XDRIVE_ALLOW_LOCAL=1 fails kokoro_xdrive_validate_config
kokoro_cfg_set_str '.inbound.xdrive.alpn' ''
# Reject relative folder on local
kokoro_cfg_set_str '.inbound.xdrive.remote_folder' 'relative-path'
KOKORO_XDRIVE_ALLOW_LOCAL=1 fails kokoro_xdrive_validate_config

# Reject when VLESS Encryption is off
kokoro_cfg_set '.inbound.xdrive.enabled' 'false'
kokoro_cfg_set '.inbound.vless_encryption.enabled' 'false'
KOKORO_XDRIVE_ACCESS_KEY='ak-test-secret-123' \
KOKORO_XDRIVE_SECRET_KEY='sk-test-secret-456' \
    fails kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket my-bucket
kokoro_cfg_set '.inbound.vless_encryption.enabled' 'true'

# Reject bad S3 endpoints / bucket / region / secrets
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint https://user:pass@acct.r2.cloudflarestorage.com --bucket my-bucket
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint 'https://acct.r2.cloudflarestorage.com?foo=bar' --bucket my-bucket
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint 'https://acct.r2.cloudflarestorage.com#frag' --bucket my-bucket
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket bad/bucket
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket my-bucket --region 'us,east'
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket my-bucket --folder '../escape'
KOKORO_XDRIVE_ACCESS_KEY='ak' KOKORO_XDRIVE_SECRET_KEY='sk' \
    fails kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket my-bucket --folder '/leading'
KOKORO_XDRIVE_ACCESS_KEY='only-one' \
    fails kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket my-bucket

# S3 CLI success & status leak check
KOKORO_XDRIVE_ACCESS_KEY='AKIA-SUPER-SECRET' \
KOKORO_XDRIVE_SECRET_KEY='SK-SUPER-SECRET' \
    kokoro_xdrive_cli s3 \
    --endpoint https://acct.r2.cloudflarestorage.com \
    --bucket kokoro-bucket \
    --region auto \
    --folder kokoro-s3 \
    --path-style true \
    --alpn auto

[[ "$(kokoro_cfg '.inbound.xdrive.enabled')" == "true" ]]
[[ "$(kokoro_cfg '.inbound.xdrive.service')" == "s3" ]]
kokoro_preflight_edge "both"

status_out="$(cli xdrive status)"
grep -Fxq 'xdrive: enabled' <<<"$status_out"
grep -Fxq 'service: s3' <<<"$status_out"
grep -Fxq 'remote_folder: kokoro-s3' <<<"$status_out"
grep -Fxq 'alpn: auto' <<<"$status_out"
grep -Fxq 'endpoint: https://acct.r2.cloudflarestorage.com' <<<"$status_out"
grep -Fxq 'bucket: kokoro-bucket' <<<"$status_out"
grep -Fxq 'region: auto' <<<"$status_out"
grep -Fxq 'path_style: true' <<<"$status_out"
grep -Fxq 'secrets: configured (2)' <<<"$status_out"
if grep -Eq 'AKIA-SUPER-SECRET|SK-SUPER-SECRET' <<<"$status_out"; then
    echo "xdrive status leaked S3 secret!" >&2
    exit 1
fi
health_out="$(kokoro_health)"
grep -q 'xdrive:    enabled (s3)' <<<"$health_out"

# S3 with 3 secrets (session token)
KOKORO_XDRIVE_ACCESS_KEY='AKIA-3' \
KOKORO_XDRIVE_SECRET_KEY='SK-3' \
KOKORO_XDRIVE_SESSION_TOKEN='TOK-3' \
    kokoro_xdrive_cli s3 \
    --endpoint https://s3.us-west-000.backblazeb2.com \
    --bucket kokoro-b2 \
    --region us-west-000 \
    --path-style false
status_3="$(cli xdrive status)"
grep -Fxq 'secrets: configured (3)' <<<"$status_3"
if grep -Fq 'TOK-3' <<<"$status_3"; then
    echo "xdrive status leaked S3 session token!" >&2
    exit 1
fi

# Google Drive CLI rejections & success
KOKORO_XDRIVE_CLIENT_ID='gid' KOKORO_XDRIVE_CLIENT_SECRET='gsec' \
    fails kokoro_xdrive_cli google-drive
KOKORO_XDRIVE_CLIENT_ID='GDRIVE-CID-SECRET' \
KOKORO_XDRIVE_CLIENT_SECRET='GDRIVE-CS-SECRET' \
KOKORO_XDRIVE_REFRESH_TOKEN='GDRIVE-RT-SECRET' \
    kokoro_xdrive_cli google-drive --folder kokoro-gd --alpn h3
status_gd="$(cli xdrive status)"
grep -Fxq 'service: google-drive' <<<"$status_gd"
grep -Fxq 'alpn: h3' <<<"$status_gd"
grep -Fxq 'secrets: configured (3)' <<<"$status_gd"
if grep -Eq 'GDRIVE-CID-SECRET|GDRIVE-CS-SECRET|GDRIVE-RT-SECRET' <<<"$status_gd"; then
    echo "xdrive status leaked Google Drive secret!" >&2
    exit 1
fi

# Template CLI rejections & success
printf '{"put":{},"get":{}}\n' >"$TMP/bad-template.json"
fails kokoro_xdrive_cli template --file "$TMP/bad-template.json"
KOKORO_XDRIVE_SECRETS_JSON='[123]' fails kokoro_xdrive_cli template --file "$TMP/nextcloud-template.json"
KOKORO_XDRIVE_SECRETS_JSON='["DAV-BASIC-SECRET"]' \
    kokoro_xdrive_cli template --file "$TMP/nextcloud-template.json" --folder kokoro-dav
status_tpl="$(cli xdrive status)"
grep -Fxq 'service: template' <<<"$status_tpl"
grep -Fxq 'secrets: configured (1)' <<<"$status_tpl"
if grep -Fq 'DAV-BASIC-SECRET' <<<"$status_tpl"; then
    echo "xdrive status leaked template secret!" >&2
    exit 1
fi

# off / on
kokoro_xdrive_cli off
[[ "$(kokoro_cfg '.inbound.xdrive.enabled')" == "false" ]]
health_off="$(kokoro_health)"
grep -q 'xdrive:    false' <<<"$health_off"
kokoro_xdrive_cli on
[[ "$(kokoro_cfg '.inbound.xdrive.enabled')" == "true" ]]

# Reject exit-only preflight check isn't touched by xdrive
kokoro_preflight_edge "both"
echo "xdrive 1/4: CLI & validation checks OK"

# ---------------------------------------------------------------------------
# 2. Server render.jq + xray run -test across s3, google-drive, template
#    on both raw (with Vision on primary) and xhttp edges, plus reverse
# ---------------------------------------------------------------------------
check_server_render() {
    local label="$1" expected_svc="$2" expect_h3="$3"
    local cfg_file="$TMP/srv-${label}.json"
    render >"$cfg_file"

    jq -e --arg svc "$expected_svc" --argjson expect_h3 "$expect_h3" '
        any(.inbounds[];
            .tag == "XDRIVE_IN"
            and .port == 1
            and (has("listen") | not)
            and .protocol == "vless"
            and .streamSettings.network == "xdrive"
            and .streamSettings.security == "tls"
            and .streamSettings.tlsSettings.fingerprint == "chrome"
            and (has("certificates") | not)
            and (.streamSettings.tlsSettings | has("certificates") | not)
            and (if $expect_h3 then .streamSettings.tlsSettings.alpn == ["h3"] else (.streamSettings.tlsSettings | has("alpn") | not) end)
            and .streamSettings.xdriveSettings.service == $svc
            and all(.settings.clients[]; .flow == "")
            and (.streamSettings.xdriveSettings | has("pollIntervalMs") | not)
            and (.streamSettings.xdriveSettings | has("maxPollIntervalMs") | not)
            and (.streamSettings.xdriveSettings | has("flushIntervalMs") | not)
            and (.streamSettings.xdriveSettings | has("segmentBytes") | not)
            and (.streamSettings.xdriveSettings | has("concurrency") | not)
        )
    ' "$cfg_file" >/dev/null || { echo "server render assertion failed for $label" >&2; exit 1; }

    if [[ -n "$XRAY_BIN" ]]; then
        "$XRAY_BIN" run -test -config "$cfg_file" >/dev/null
    fi
}

# s3 on raw edge (verify REALITY_RAW_IN keeps xtls-rprx-vision while XDRIVE_IN has flow "")
kokoro_cfg_set_str '.inbound.transport' 'raw'
kokoro_cfg_set_str '.inbound.mode' 'reality'
KOKORO_XDRIVE_ACCESS_KEY='ak-r2' KOKORO_XDRIVE_SECRET_KEY='sk-r2' \
    kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket r2-bkt --region auto --folder k-r2
check_server_render "s3-raw" "s3" false
jq -e '
    any(.inbounds[]; .tag == "REALITY_RAW_IN" and .settings.clients[0].flow == "xtls-rprx-vision")
    and any(.inbounds[]; .tag == "XDRIVE_IN" and .settings.clients[0].flow == "")
' "$TMP/srv-s3-raw.json" >/dev/null

# Optional tuning keys emitted when > 0
kokoro_cfg_set '.inbound.xdrive.poll_interval_ms' '500'
kokoro_cfg_set '.inbound.xdrive.concurrency' '4'
render | jq -e '
    .inbounds[] | select(.tag == "XDRIVE_IN") | .streamSettings.xdriveSettings
    | .pollIntervalMs == 500 and .concurrency == 4 and (has("segmentBytes") | not)
' >/dev/null
kokoro_cfg_set '.inbound.xdrive.poll_interval_ms' '0'
kokoro_cfg_set '.inbound.xdrive.concurrency' '0'

# google-drive with alpn h3 on xhttp edge + reverse
kokoro_cfg_set_str '.inbound.transport' 'xhttp'
kokoro_cfg_set_str '.inbound.mode' 'tls'
kokoro_cfg_set '.inbound.reverse.enabled' 'true'
kokoro_cfg_set '.inbound.reverse.port' '51413'
KOKORO_XDRIVE_CLIENT_ID='cid' KOKORO_XDRIVE_CLIENT_SECRET='csec' KOKORO_XDRIVE_REFRESH_TOKEN='rtok' \
    kokoro_xdrive_cli google-drive --folder k-gd --alpn h3
check_server_render "gd-xhttp-rev" "google-drive" true
jq -e '
    .inbounds[] | select(.tag == "XDRIVE_IN")
    | (.settings.clients | length == 2)
    and (.settings.clients[1].flow == "")
    and (.settings.clients[1].reverse == { tag: "REVERSE_OUT" })
' "$TMP/srv-gd-xhttp-rev.json" >/dev/null

# template on xhttp edge
KOKORO_XDRIVE_SECRETS_JSON='["dXNlcjpwYXNz"]' \
    kokoro_xdrive_cli template --file "$TMP/nextcloud-template.json" --folder k-tpl
check_server_render "tpl-xhttp" "template" false

kokoro_cfg_set '.inbound.reverse.enabled' 'false'
echo "xdrive 2/4: server render.jq & xray -test OK"

# ---------------------------------------------------------------------------
# 3. Client JSON export + --tun + --reverse + xray run -test
# ---------------------------------------------------------------------------
check_client_export() {
    local label="$1" svc="$2" expected_dns_host="$3"
    local base="$TMP/cli-${label}.json" tun="$TMP/cli-${label}-tun.json" rev="$TMP/cli-${label}-rev.json"

    cli link --json xdrive >"$base"
    jq -e --arg svc "$svc" '
        .outbounds[0].tag == "kokoro-xdrive"
        and .outbounds[0].protocol == "vless"
        and .outbounds[0].settings.address == "127.0.0.1"
        and .outbounds[0].settings.port == 443
        and .outbounds[0].settings.flow == ""
        and .outbounds[0].settings.multiplex == {
            maxInnerConns: 128,
            xudpMaxInnerConns: 128,
            xudpProxyUDP443: "allow"
        }
        and .outbounds[0].streamSettings.network == "xdrive"
        and .outbounds[0].streamSettings.security == "tls"
        and .outbounds[0].streamSettings.xdriveSettings.service == $svc
    ' "$base" >/dev/null || { echo "client base assertion failed for $label" >&2; exit 1; }

    cli link --json xdrive --tun >"$tun"
    jq -e --arg host "full:${expected_dns_host}" '
        .inbounds[0].tag == "tun-in"
        and any(.dns.servers[]; (type == "object") and ((.domains // []) | index($host) != null))
    ' "$tun" >/dev/null || { echo "client tun assertion failed for $label ($expected_dns_host)" >&2; exit 1; }

    kokoro_cfg_set '.inbound.reverse.enabled' 'true'
    kokoro_cfg_set '.inbound.reverse.port' '51413'
    cli link --json xdrive --reverse >"$rev"
    jq -e '
        .routing.rules[0] == { type: "field", inboundTag: ["REVERSE_IN"], outboundTag: "REVERSE_LOCAL" }
        and any(.outbounds[];
            .tag == "kokoro-reverse-bridge"
            and .settings.reverse == { tag: "REVERSE_IN" }
            and (.settings | has("multiplex") | not)
        )
    ' "$rev" >/dev/null || { echo "client reverse assertion failed for $label" >&2; exit 1; }
    kokoro_cfg_set '.inbound.reverse.enabled' 'false'

    if [[ -n "$XRAY_BIN" ]]; then
        "$XRAY_BIN" run -test -config "$base" >/dev/null
        "$XRAY_BIN" run -test -config "$tun" >/dev/null
        "$XRAY_BIN" run -test -config "$rev" >/dev/null
    fi
}

KOKORO_XDRIVE_ACCESS_KEY='ak-r2' KOKORO_XDRIVE_SECRET_KEY='sk-r2' \
    kokoro_xdrive_cli s3 --endpoint https://acct.r2.cloudflarestorage.com --bucket r2-bkt --region auto --folder k-r2
check_client_export "s3" "s3" "acct.r2.cloudflarestorage.com"

KOKORO_XDRIVE_CLIENT_ID='cid' KOKORO_XDRIVE_CLIENT_SECRET='csec' KOKORO_XDRIVE_REFRESH_TOKEN='rtok' \
    kokoro_xdrive_cli google-drive --folder k-gd --alpn h3
check_client_export "google-drive" "google-drive" "www.googleapis.com"
jq -e 'any(.dns.servers[]; (type == "object") and ((.domains // []) | index("full:oauth2.googleapis.com") != null))' \
    "$TMP/cli-google-drive-tun.json" >/dev/null

KOKORO_XDRIVE_SECRETS_JSON='["dXNlcjpwYXNz"]' \
    kokoro_xdrive_cli template --file "$TMP/nextcloud-template.json" --folder k-tpl
check_client_export "template" "template" "dav.example.org"

echo "xdrive 3/4: client JSON export (--tun & --reverse) & xray -test OK"

# ---------------------------------------------------------------------------
# 4. Live loopback E2E test using KOKORO_XDRIVE_ALLOW_LOCAL=1 + service: local
# ---------------------------------------------------------------------------
if [[ -z "$XRAY_BIN" || ! -x "$XRAY_BIN" ]]; then
    echo "xdrive 4/4: skipped (no xray binary)"
    exit 0
fi

read -r http_port socks_port http_in_port <<<"$(python3 - <<'PY'
import socket
socks = []
ports = []
for _ in range(3):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", 0))
    ports.append(s.getsockname()[1])
    socks.append(s)
for s in socks:
    s.close()
print(" ".join(map(str, ports)))
PY
)"

export KOKORO_XDRIVE_ALLOW_LOCAL=1
kokoro_cfg_set '.inbound.xdrive.enabled' 'true'
kokoro_cfg_set_str '.inbound.xdrive.service' 'local'
kokoro_cfg_set_str '.inbound.xdrive.remote_folder' "$TMP/xdrive-local"
kokoro_cfg_set_str '.inbound.xdrive.alpn' ''
kokoro_cfg_set '.inbound.xdrive.poll_interval_ms' '50'
kokoro_cfg_set '.inbound.xdrive.max_poll_interval_ms' '100'
kokoro_cfg_set '.inbound.xdrive.flush_interval_ms' '25'
kokoro_cfg_set '.inbound.vless_encryption.enabled' 'true'

# Keep only XDRIVE_IN on the server copy so we don't try to bind :443 or :8444 in E2E
srv_e2e="$TMP/e2e-srv.json"
cli_e2e="$TMP/e2e-cli.json"

render | jq --argjson http_port "$http_port" '
    .inbounds |= map(select(.tag == "XDRIVE_IN"))
    | .outbounds |= map(
        if .tag == "DIRECT" then
            .settings = { firewall: [{ action: "allow", ip: ["127.0.0.1"], port: $http_port }] }
        else . end
    )
    | .routing.rules |= map(select(((.ip // []) | index("geoip:private")) == null))
' >"$srv_e2e"

kokoro_link_xdrive_json | jq --argjson socks_port "$socks_port" --argjson http_in_port "$http_in_port" '
    .inbounds |= map(
        if .tag == "socks-in" then .port = $socks_port
        elif .tag == "http-in" then .port = $http_in_port
        else . end
    )
    | .routing.rules |= map(select(((.ip // []) | index("geoip:private")) == null))
' >"$cli_e2e"

python3 -u - "$http_port" >"$TMP/e2e-http.log" 2>&1 <<'PY' &
import http.server, sys
port = int(sys.argv[1])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(b"XDRIVE-E2E-OK")
    def log_message(self, *args):
        pass
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
PIDS+=("$!")

"$XRAY_BIN" run -config "$srv_e2e" >"$TMP/e2e-srv.log" 2>&1 &
PIDS+=("$!")

"$XRAY_BIN" run -config "$cli_e2e" >"$TMP/e2e-cli.log" 2>&1 &
PIDS+=("$!")

ok=false
for _ in $(seq 1 30); do
    resp="$(curl -fsS --max-time 3 --socks5-hostname "127.0.0.1:${socks_port}" "http://127.0.0.1:${http_port}/ping" 2>/dev/null || true)"
    if [[ "$resp" == "XDRIVE-E2E-OK" ]]; then
        ok=true
        break
    fi
    sleep 0.3
done

if [[ "$ok" != "true" ]]; then
    echo "=== xdrive E2E server log ===" >&2
    cat "$TMP/e2e-srv.log" >&2 || true
    echo "=== xdrive E2E client log ===" >&2
    cat "$TMP/e2e-cli.log" >&2 || true
    exit 1
fi

echo "xdrive 4/4: live loopback E2E (local service + VLESS Encryption + Multiplex) OK"
