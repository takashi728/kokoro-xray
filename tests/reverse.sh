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
mkdir -p "$HOME/.kokoro-xray" "$TMP/paths" "$TMP/certs" "$TMP/bin"

if [[ -n "$XRAY_BIN" && -x "$XRAY_BIN" ]]; then
    cp "$XRAY_BIN" "$TMP/paths/xray"
fi

# Generate self-signed cert for render & E2E tests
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

source "$ROOT/lib/reverse.sh"
source "$ROOT/lib/preflight.sh"
source "$ROOT/lib/link.sh"
source "$ROOT/lib/health.sh"

kokoro_ensure_state

# Override root check for non-root unit tests of CLI mutations
kokoro_need_root() { :; }

fails() {
    if ("$@") >"$TMP/rejected" 2>"$TMP/error"; then
        echo "unexpected success: $*" >&2
        exit 1
    fi
}

render() {
    jq -n -f "$ROOT/lib/render.jq" --slurpfile cfg "$KOKORO_CONFIG" \
        --slurpfile sec "$KOKORO_SECRETS"
}

cli() { bash "$ROOT/kokoro-xray.sh" "$@"; }

# ---------------------------------------------------------------------------
# 1. Port validation & collision rejection
# ---------------------------------------------------------------------------
KOKORO_SSHD_CONFIG="$TMP/sshd_config"
printf 'Port 2222\n' >"$KOKORO_SSHD_CONFIG"

kokoro_reverse_port_check 51413
kokoro_reverse_port_check 1024
kokoro_reverse_port_check 65535

for bad in 80 443 1023 65536 abc 8444 8080 8081 8443 8445 9050 2222; do
    fails kokoro_reverse_port_check "$bad"
done

# HY2 range collision
kokoro_cfg_set '.inbound.hysteria.enabled' 'true'
kokoro_cfg_set_str '.inbound.hysteria.ports' '443,20000-20020'
fails kokoro_reverse_port_check 20005
kokoro_reverse_port_check 20021
kokoro_cfg_set '.inbound.hysteria.enabled' 'false'

# Multinode exit_port collision
kokoro_cfg_set '.multinode.enabled' 'true'
kokoro_cfg_set '.multinode.exit_port' '51820'
fails kokoro_reverse_port_check 51820
kokoro_reverse_port_check 51821
kokoro_cfg_set '.multinode.enabled' 'false'
echo "reverse 1/6: port validation & collision rejection OK"

# ---------------------------------------------------------------------------
# 2. CLI (on, port, status, rotate, off) + preflight validation
# ---------------------------------------------------------------------------
main_uuid="$(kokoro_sec '.inbound.uuid')"

# Missing reverse_uuid rejected by preflight when enabled
kokoro_cfg_set '.inbound.reverse.enabled' 'true'
kokoro_sec_set_str '.inbound.reverse_uuid' ''
fails kokoro_preflight_edge "both"

# Duplicate reverse_uuid == main_uuid rejected by preflight
kokoro_sec_set_str '.inbound.reverse_uuid' "$main_uuid"
fails kokoro_preflight_edge "both"

# Reset and exercise CLI
kokoro_cfg_set '.inbound.reverse.enabled' 'false'
kokoro_sec_set_str '.inbound.reverse_uuid' ''

kokoro_reverse_cli on
[[ "$(kokoro_cfg '.inbound.reverse.enabled')" == "true" ]]
[[ "$(kokoro_cfg '.inbound.reverse.port')" == "51413" ]]
rev_uuid_1="$(kokoro_sec '.inbound.reverse_uuid')"
[[ "$rev_uuid_1" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
[[ "$rev_uuid_1" != "$main_uuid" ]]

# Preflight passes once valid
kokoro_preflight_edge "both"

# Port update
kokoro_reverse_cli port 51414
[[ "$(kokoro_cfg '.inbound.reverse.port')" == "51414" ]]

# Status via real dispatcher (does not need root) — must NOT leak raw UUID
status_out="$(cli reverse status)"
grep -Fxq 'reverse: enabled' <<<"$status_out"
grep -Fxq 'port: 51414/tcp+udp' <<<"$status_out"
grep -Fxq 'reverse_uuid: configured' <<<"$status_out"
if grep -Fq "$rev_uuid_1" <<<"$status_out"; then
    echo "reverse status leaked raw reverse_uuid!" >&2
    exit 1
fi

# Health output shows reverse enabled
health_out="$(kokoro_health)"
grep -q 'reverse:   enabled (port 51414/tcp+udp)' <<<"$health_out"

# Rotate generates a new UUID distinct from both main_uuid and rev_uuid_1
kokoro_reverse_cli rotate
rev_uuid_2="$(kokoro_sec '.inbound.reverse_uuid')"
[[ -n "$rev_uuid_2" && "$rev_uuid_2" != "$main_uuid" && "$rev_uuid_2" != "$rev_uuid_1" ]]

# Off disables while preserving port
kokoro_reverse_cli off
[[ "$(kokoro_cfg '.inbound.reverse.enabled')" == "false" ]]
[[ "$(kokoro_cfg '.inbound.reverse.port')" == "51414" ]]
status_off="$(cli reverse status)"
grep -Fxq 'reverse: disabled' <<<"$status_off"
health_off="$(kokoro_health)"
grep -q 'reverse:   false' <<<"$health_off"

# Restore enabled with port 51413 for subsequent tests
kokoro_reverse_cli on 51413
echo "reverse 2/6: CLI & preflight checks OK"

# ---------------------------------------------------------------------------
# 3. Firewall rules
# ---------------------------------------------------------------------------
fw_on="$(kokoro_firewall_rules)"
grep -Fxq '51413 kokoro-reverse' <<<"$fw_on"
warn_on="$(kokoro_firewall_warn_only 2>&1)"
grep -q 'TCP+UDP: 51413' <<<"$warn_on"

kokoro_cfg_set '.inbound.reverse.enabled' 'false'
fw_off="$(kokoro_firewall_rules)"
if grep -q 'kokoro-reverse' <<<"$fw_off"; then
    echo "firewall emitted kokoro-reverse when disabled!" >&2
    exit 1
fi
kokoro_cfg_set '.inbound.reverse.enabled' 'true'
echo "reverse 3/6: firewall rules OK"

# ---------------------------------------------------------------------------
# 4. Server render matrix (all 6 combos + vless_encryption true/false)
# ---------------------------------------------------------------------------
rev_uuid="$(kokoro_sec '.inbound.reverse_uuid')"
check_server_render() {
    local transport="$1" mode="$2" enc="$3" split="$4" label="$5" cfg_file
    cfg_file="$TMP/srv-${label}.json"
    kokoro_cfg_set_str '.inbound.transport' "$transport"
    kokoro_cfg_set_str '.inbound.mode' "$mode"
    kokoro_cfg_set '.inbound.vless_encryption.enabled' "$enc"
    kokoro_cfg_set '.inbound.xhttp_split' "$split"
    render >"$cfg_file"

    jq -e --arg main "$main_uuid" --arg rev "$rev_uuid" --argjson port 51413 --arg transport "$transport" '
        def expected_flow: if $transport == "raw" then "xtls-rprx-vision" else "" end;
        .routing.rules[0] == { type: "field", inboundTag: ["REVERSE_PUBLIC_IN"], outboundTag: "REVERSE_OUT" }
        and (all(.outbounds[]; .tag != "REVERSE_OUT"))
        and any(.inbounds[];
            .tag == "REVERSE_PUBLIC_IN"
            and .listen == "0.0.0.0"
            and .port == $port
            and .protocol == "dokodemo-door"
            and .settings == { address: "127.0.0.1", port: $port, network: "tcp,udp" }
        )
        and (
            [.inbounds[] | select(.protocol == "vless" and .tag != "REALITY_XHTTP_BRIDGE")]
            | length >= 1
            and all(.[]; .settings.clients == [
                { id: $main, flow: expected_flow },
                { id: $rev, flow: expected_flow, reverse: { tag: "REVERSE_OUT" } }
            ])
        )
        and (
            [.inbounds[] | select(.tag == "REALITY_XHTTP_BRIDGE")]
            | all(.[]; .settings.clients == [])
        )
        and (
            (.routing.rules | map(.outboundTag == "REVERSE_OUT") | index(true))
            < (.routing.rules | map((.ip // []) | index("geoip:private") != null) | index(true))
        )
    ' "$cfg_file" >/dev/null || { echo "server render assertion failed for $label" >&2; exit 1; }

    if [[ -n "$XRAY_BIN" ]]; then
        "$XRAY_BIN" run -test -config "$cfg_file" >/dev/null
    fi
}

check_server_render raw reality true false  "raw-reality-enc"
check_server_render raw reality false false "raw-reality-noenc"
check_server_render raw tls false false     "raw-tls-noenc"
check_server_render raw both true false     "raw-both-enc"
check_server_render raw both false false    "raw-both-noenc"
check_server_render xhttp reality true false  "xhttp-reality-enc"
check_server_render xhttp reality false false "xhttp-reality-noenc"
check_server_render xhttp tls true false      "xhttp-tls-enc"
check_server_render xhttp tls false false     "xhttp-tls-noenc"
check_server_render xhttp both true true      "xhttp-both-split-enc"
check_server_render xhttp both false true     "xhttp-both-split-noenc"

# Also check multinode routing places REVERSE_PUBLIC_IN -> REVERSE_OUT at rule 0
kokoro_cfg_set '.multinode.enabled' 'true'
kokoro_cfg_set_str '.multinode.exit_ip' '198.51.100.10'
kokoro_cfg_set_str '.multinode.peer_exit_pubkey' 'xeHyAXou8NfGeJCN36T70le4P41PIPixLaGigwFiw9c='
render | jq -e '
    .routing.rules[0] == { type: "field", inboundTag: ["REVERSE_PUBLIC_IN"], outboundTag: "REVERSE_OUT" }
    and .routing.rules[-1].outboundTag == "WG_TO_EXIT"
' >/dev/null
kokoro_cfg_set '.multinode.enabled' 'false'
echo "reverse 4/6: server render matrix & xray -test OK"

# ---------------------------------------------------------------------------
# 5. Client JSON export checks
# ---------------------------------------------------------------------------
check_client_reverse() {
    local file="$1" expected_port="$2" expected_flow="$3" expected_primary_flow="$4"
    jq -e \
        --arg rev "$rev_uuid" \
        --arg main "$main_uuid" \
        --argjson port "$expected_port" \
        --arg flow "$expected_flow" \
        --arg pflow "$expected_primary_flow" '
        .routing.rules[0] == { type: "field", inboundTag: ["REVERSE_IN"], outboundTag: "REVERSE_LOCAL" }
        and .outbounds[0].settings.id == $main
        and .outbounds[0].settings.flow == $pflow
        and any(.outbounds[];
            .tag == "kokoro-reverse-bridge"
            and .protocol == "vless"
            and .settings.id == $rev
            and .settings.flow == $flow
            and .settings.reverse == { tag: "REVERSE_IN" }
        )
        and any(.outbounds[];
            .tag == "REVERSE_LOCAL"
            and .protocol == "freedom"
            and .settings == {
                redirect: "127.0.0.1:\($port)",
                firewall: [{ action: "allow", ip: ["127.0.0.1"], port: $port }]
            }
        )
    ' "$file" >/dev/null || { echo "client reverse assertion failed for $file" >&2; exit 1; }
    if [[ -n "$XRAY_BIN" ]]; then
        "$XRAY_BIN" run -test -config "$file" >/dev/null
    fi
}

# XHTTP client exports
kokoro_cfg_set_str '.inbound.transport' 'xhttp'
kokoro_cfg_set_str '.inbound.mode' 'both'
kokoro_cfg_set '.inbound.xhttp_split' 'true'
kokoro_cfg_set '.inbound.vless_encryption.enabled' 'true'

cli link --json reality --reverse >"$TMP/cli-xhttp-reality.json"
check_client_reverse "$TMP/cli-xhttp-reality.json" 51413 "" ""

cli link --json tls --reverse >"$TMP/cli-xhttp-tls.json"
check_client_reverse "$TMP/cli-xhttp-tls.json" 51413 "" ""

cli link --json xhttp-split cdn-h2 reality=2001:db8::42 --reverse >"$TMP/cli-xhttp-split.json"
check_client_reverse "$TMP/cli-xhttp-split.json" 51413 "" ""

cli link --json xhttp-split cdn-h2 reality=2001:db8::42 --reverse-port 51414 >"$TMP/cli-xhttp-split-port.json"
check_client_reverse "$TMP/cli-xhttp-split-port.json" 51414 "" ""

cli link --json reality --reverse --tun >"$TMP/cli-xhttp-tun.json"
check_client_reverse "$TMP/cli-xhttp-tun.json" 51413 "" ""
jq -e '.routing.rules[1].inboundTag == ["tun-in"] and .inbounds[0].tag == "tun-in"' "$TMP/cli-xhttp-tun.json" >/dev/null

# RAW Vision client exports (-udp443 stripped on bridge, kept on primary)
kokoro_cfg_set_str '.inbound.transport' 'raw'
kokoro_cfg_set_str '.inbound.mode' 'both'
kokoro_cfg_set '.inbound.xhttp_split' 'false'

cli link --json reality --reverse >"$TMP/cli-raw-reality.json"
check_client_reverse "$TMP/cli-raw-reality.json" 51413 "xtls-rprx-vision" "xtls-rprx-vision-udp443"

cli link --json tls --reverse --reverse-port 51414 >"$TMP/cli-raw-tls.json"
check_client_reverse "$TMP/cli-raw-tls.json" 51414 "xtls-rprx-vision" "xtls-rprx-vision-udp443"

# Rejections
fails cli link --reverse
fails cli link --json hysteria --reverse
fails cli link --json round-robin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 --reverse
fails cli link --json reality --reverse-port 0
fails cli link --json reality --reverse-port 70000
fails cli link --json reality --reverse-port abc

kokoro_cfg_set '.inbound.reverse.enabled' 'false'
fails cli link --json reality --reverse
kokoro_cfg_set '.inbound.reverse.enabled' 'true'
echo "reverse 5/6: client JSON export & rejection checks OK"

# ---------------------------------------------------------------------------
# 6. Live loopback E2E test (xhttp+tls and raw+vision+tls)
# ---------------------------------------------------------------------------
if [[ -z "$XRAY_BIN" ]]; then
    echo "reverse 6/6: skipped (no xray binary)"
    exit 0
fi

pick_ports() {
    python3 - <<'PY'
import socket
ports = []
socks = []
for _ in range(5):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", 0))
    ports.append(s.getsockname()[1])
    socks.append(s)
for s in socks:
    s.close()
print(" ".join(map(str, ports)))
PY
}

cert_hash="$("$XRAY_BIN" tls hash --cert "$TMP/certs/tls.crt" | awk 'NF {print $NF; exit}')"

run_e2e() {
    local transport="$1" label="e2e-${1}"
    local tls_port rev_port local_port socks_port http_port http_in_port
    local srv_cfg cli_cfg echo_pid http_pid srv_pid cli_pid

    read -r tls_port rev_port local_port socks_port http_port <<<"$(pick_ports)"
    read -r http_in_port _ <<<"$(pick_ports)"

    kokoro_cfg_set_str '.inbound.transport' "$transport"
    kokoro_cfg_set_str '.inbound.mode' 'tls'
    kokoro_cfg_set '.inbound.xhttp_split' 'false'
    kokoro_cfg_set '.inbound.vless_encryption.enabled' 'false'
    kokoro_cfg_set '.inbound.reverse.enabled' 'true'
    kokoro_cfg_set '.inbound.reverse.port' "$rev_port"

    srv_cfg="$TMP/${label}-srv.json"
    cli_cfg="$TMP/${label}-cli.json"

    # Build server config from real render.jq, rewriting only listen/ports & omitting
    # geoip:private block so simultaneous loopback SOCKS5 -> local HTTP test works offline.
    render | jq \
        --argjson tls_port "$tls_port" \
        --argjson rev_port "$rev_port" \
        --argjson http_port "$http_port" \
        --arg transport "$transport" '
        .log.loglevel = "warning"
        | .inbounds |= map(
            if .tag == "TLS_XHTTP_IN" or .tag == "TLS_RAW_IN" then
                .listen = "127.0.0.1"
                | .port = $tls_port
                | if $transport == "xhttp" then
                    .streamSettings.security = "tls"
                    | .streamSettings.tlsSettings = {
                        minVersion: "1.3",
                        alpn: ["h2"],
                        certificates: [{ certificateFile: "'"$TMP/certs/tls.crt"'", keyFile: "'"$TMP/certs/tls.key"'" }]
                    }
                  else . end
            elif .tag == "REVERSE_PUBLIC_IN" then
                .listen = "127.0.0.1"
                | .port = $rev_port
                | .settings.port = $rev_port
            else . end
        )
        | .outbounds |= map(
            if .tag == "DIRECT" then
                .settings = { firewall: [{ action: "allow", ip: ["127.0.0.1"], port: $http_port }] }
            else . end
        )
        | .routing.rules |= map(select(((.ip // []) | index("geoip:private")) == null))
    ' >"$srv_cfg"

    # Build client config via real kokoro_link_tls_json + kokoro_link_apply_reverse,
    # pinning the self-signed cert and rewriting addresses/ports for loopback.
    kokoro_link_tls_json "127.0.0.1" "h2" "direct.example" "auto" "0" \
        | kokoro_link_apply_reverse "$local_port" "$rev_uuid" \
        | jq \
            --argjson tls_port "$tls_port" \
            --argjson socks_port "$socks_port" \
            --argjson http_in_port "$http_in_port" \
            --arg pin "$cert_hash" '
            .log.loglevel = "warning"
            | .inbounds |= map(
                if .tag == "socks-in" then .port = $socks_port
                elif .tag == "http-in" then .port = $http_in_port
                else . end
            )
            | .outbounds |= map(
                if .protocol == "vless" then
                    .settings.address = "127.0.0.1"
                    | .settings.port = $tls_port
                    | .streamSettings.tlsSettings.serverName = "direct.example"
                    | .streamSettings.tlsSettings.pinnedPeerCertSha256 = $pin
                else . end
            )
            | .routing.rules |= map(select(((.ip // []) | index("geoip:private")) == null))
        ' >"$cli_cfg"

    # Local TCP+UDP echo listener representing qBittorrent listening port
    python3 -u - "$local_port" >"$TMP/${label}-echo.log" 2>&1 <<'PY' &
import socket, sys, threading
port = int(sys.argv[1])

def tcp_srv():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(16)
    while True:
        conn, _ = s.accept()
        try:
            data = conn.recv(4096)
            if data:
                conn.sendall(b"TCP-ECHO:" + data)
        finally:
            conn.close()

def udp_srv():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", port))
    while True:
        data, addr = s.recvfrom(4096)
        s.sendto(b"UDP-ECHO:" + data, addr)

threading.Thread(target=tcp_srv, daemon=True).start()
threading.Thread(target=udp_srv, daemon=True).start()
threading.Event().wait()
PY
    echo_pid=$!
    PIDS+=("$echo_pid")

    # Local HTTP server representing an outbound target via socks-in
    python3 -u - "$http_port" >"$TMP/${label}-http.log" 2>&1 <<'PY' &
import http.server, sys
port = int(sys.argv[1])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(b"FWD-OK")
    def log_message(self, *args):
        pass
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
    http_pid=$!
    PIDS+=("$http_pid")

    "$XRAY_BIN" run -config "$srv_cfg" >"$TMP/${label}-srv.log" 2>&1 &
    srv_pid=$!
    PIDS+=("$srv_pid")

    "$XRAY_BIN" run -config "$cli_cfg" >"$TMP/${label}-cli.log" 2>&1 &
    cli_pid=$!
    PIDS+=("$cli_pid")

    # Verify incoming TCP & UDP reverse echo (retry up to 10s for ~2s StartIntranet delay)
    # and simultaneous outbound SOCKS5 -> local HTTP server.
    if ! python3 - "$rev_port" "$socks_port" "$http_port" "$transport" <<'PY'
import socket, sys, time

rev_port, socks_port, http_port = map(int, sys.argv[1:4])
transport = sys.argv[4]
deadline = time.time() + 10.0

def try_tcp():
    with socket.create_connection(("127.0.0.1", rev_port), timeout=1.5) as s:
        s.settimeout(1.5)
        s.sendall(b"hello-rev")
        return s.recv(1024) == b"TCP-ECHO:hello-rev"

def try_udp():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(1.0)
        s.sendto(b"hello-udp", ("127.0.0.1", rev_port))
        data, _ = s.recvfrom(1024)
        return data == b"UDP-ECHO:hello-udp"

def try_socks_http():
    with socket.create_connection(("127.0.0.1", socks_port), timeout=2.0) as s:
        s.settimeout(2.0)
        # SOCKS5 no-auth greeting
        s.sendall(b"\x05\x01\x00")
        if s.recv(2) != b"\x05\x00":
            return False
        # CONNECT 127.0.0.1:http_port
        s.sendall(b"\x05\x01\x00\x01" + socket.inet_aton("127.0.0.1") + http_port.to_bytes(2, "big"))
        resp = s.recv(10)
        if len(resp) < 2 or resp[1] != 0x00:
            return False
        s.sendall(f"GET /ping HTTP/1.0\r\nHost: 127.0.0.1:{http_port}\r\n\r\n".encode())
        chunks = []
        while True:
            b = s.recv(4096)
            if not b:
                break
            chunks.append(b)
        return b"FWD-OK" in b"".join(chunks)

tcp_ok = udp_ok = fwd_ok = False
while time.time() < deadline and not (tcp_ok and udp_ok and fwd_ok):
    if not tcp_ok:
        try: tcp_ok = try_tcp()
        except OSError: pass
    if not udp_ok:
        try: udp_ok = try_udp()
        except OSError: pass
    if not fwd_ok:
        try: fwd_ok = try_socks_http()
        except OSError: pass
    if not (tcp_ok and udp_ok and fwd_ok):
        time.sleep(0.25)

if not (tcp_ok and udp_ok and fwd_ok):
    print(f"E2E failed ({transport}): tcp_ok={tcp_ok} udp_ok={udp_ok} fwd_ok={fwd_ok}", file=sys.stderr)
    sys.exit(1)
PY
    then
        echo "=== ${label} server log ===" >&2
        cat "$TMP/${label}-srv.log" >&2 || true
        echo "=== ${label} client log ===" >&2
        cat "$TMP/${label}-cli.log" >&2 || true
        exit 1
    fi

    # Stop this E2E round's daemons before next round
    for pid in "$cli_pid" "$srv_pid" "$http_pid" "$echo_pid"; do
        kill "$pid" 2>/dev/null || true
    done
    for pid in "$cli_pid" "$srv_pid" "$http_pid" "$echo_pid"; do
        wait "$pid" 2>/dev/null || true
    done
}

run_e2e xhttp
run_e2e raw
echo "reverse 6/6: live loopback E2E (xhttp+tls & raw+vision+tls TCP+UDP+SOCKS5) OK"
