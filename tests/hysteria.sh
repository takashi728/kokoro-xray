#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=hy.example.com \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" >/dev/null 2>&1

jq --arg cert "$TMP/cert.pem" --arg key "$TMP/key.pem" '
  .role = "edge"
  | .inbound.mode = "reality"
  | .inbound.hysteria.enabled = true
  | .inbound.hysteria.domain = "hy.example.com"
  | .inbound.hysteria.acme_email = "admin@example.com"
  | .paths.hysteria_cert = $cert
  | .paths.hysteria_key = $key
' "$ROOT/config.defaults.json" >"$TMP/config.json"

jq '
  .inbound.uuid = "11111111-1111-4111-8111-111111111111"
  | .inbound.xhttp_path = "/test"
  | .inbound.vless_encryption.decryption = "none"
  | .inbound.reality.private_key = "KHF8yTqYvT0t4JihrG0dtPDnXwb8OVDS18pcZboL-Tw"
  | .inbound.reality.short_ids = ["01234567"]
  | .inbound.hysteria.auth = "aaaaaaaa"
  | .inbound.hysteria.obfs_password = "bbbbbbbb"
' "$ROOT/secrets.defaults.json" >"$TMP/secrets.json"

jq -n -f "$ROOT/lib/render.jq" \
    --slurpfile cfg "$TMP/config.json" \
    --slurpfile sec "$TMP/secrets.json" >"$TMP/xray.json"
jq -n -r -f "$ROOT/lib/caddy.jq" \
    --slurpfile cfg "$TMP/config.json" \
    --slurpfile sec "$TMP/secrets.json" >"$TMP/Caddyfile"

jq -e '
  any(.inbounds[];
    .tag == "HYSTERIA2_IN"
    and .port == 443
    and .streamSettings.method == "hysteria"
    and .streamSettings.tlsSettings.minVersion == "1.3"
    and .streamSettings.finalmask.quicParams.bbrProfile == "aggressive"
    and .streamSettings.finalmask.quicParams.maxStreamReceiveWindow == 16777216
    and .streamSettings.finalmask.quicParams.maxConnectionReceiveWindow == 41943040
    and .streamSettings.finalmask.udp[0].type == "salamander"
    and (.streamSettings.finalmask.udp[0].settings | has("packetSize") | not)
    and (.streamSettings.finalmask.udp | length == 1)
    and (.streamSettings.finalmask.quicParams | has("udpHop") | not))
  and any(.inbounds[]; .tag == "REALITY_XHTTP_IN" and .listen == "127.0.0.1" and .port == 8443)
  and (.inbounds[] | select(.tag == "REALITY_XHTTP_IN") | .streamSettings.sockopt.trustedXForwardedFor == ["Kokoro-Trusted-XFF"])
' "$TMP/xray.json" >/dev/null
grep -q 'protocols h1 h2' "$TMP/Caddyfile"
! grep -q 'protocols.*h3' "$TMP/Caddyfile"

# TLS and Hysteria2 may share one direct domain. The XHTTP path must still go
# to the loopback TLS inbound, while other requests reach the masquerade.
jq '.inbound.mode = "both"
    | .inbound.tls.cdn_domain = "hy.example.com"' "$TMP/config.json" >"$TMP/same-domain-config.json"
jq -n -r -f "$ROOT/lib/caddy.jq" \
    --slurpfile cfg "$TMP/same-domain-config.json" \
    --slurpfile sec "$TMP/secrets.json" >"$TMP/Caddyfile.same"
[[ "$(grep -c '^hy.example.com {' "$TMP/Caddyfile.same")" -eq 1 ]]
tls_line="$(grep -n 'reverse_proxy 127.0.0.1:8444' "$TMP/Caddyfile.same" | cut -d: -f1)"
masquerade_line="$(grep -n 'reverse_proxy https://www.cloudflare.com' "$TMP/Caddyfile.same" | cut -d: -f1)"
[[ -n "$tls_line" && -n "$masquerade_line" && "$tls_line" -lt "$masquerade_line" ]]

jq '.inbound.mode = "both"
    | .inbound.tls.cdn_domain = "HY.EXAMPLE.COM"' "$TMP/config.json" >"$TMP/uppercase-config.json"
jq -n -r -f "$ROOT/lib/caddy.jq" \
    --slurpfile cfg "$TMP/uppercase-config.json" \
    --slurpfile sec "$TMP/secrets.json" >"$TMP/Caddyfile.uppercase"
[[ "$(grep -c '^hy.example.com {' "$TMP/Caddyfile.uppercase")" -eq 1 ]]

mkdir -p "$TMP/.kokoro-xray"
cp "$TMP/config.json" "$TMP/.kokoro-xray/config.json"
cp "$TMP/secrets.json" "$TMP/.kokoro-xray/secrets.json"
rules="$(
    HOME="$TMP" KOKORO_ROOT="$ROOT" bash -c '
      source "$KOKORO_ROOT/lib/firewall.sh"
      kokoro_firewall_ufw_allow() { printf "%s\n" "$1"; }
      kokoro_firewall_service_rules
    '
)"
grep -qx '443/udp' <<<"$rules"
grep -qx '20000:20020/udp' <<<"$rules"

if [[ -n "${XRAY_BIN:-}" ]]; then
    "$XRAY_BIN" run -test -config "$TMP/xray.json"
fi

# Customized Brutal bandwidth caps switch congestion to brutal and keep bbrProfile.
jq '.inbound.hysteria.up_mbps = 500
    | .inbound.hysteria.down_mbps = 100' "$TMP/config.json" >"$TMP/brutal-config.json"
jq -n -f "$ROOT/lib/render.jq" \
    --slurpfile cfg "$TMP/brutal-config.json" \
    --slurpfile sec "$TMP/secrets.json" >"$TMP/xray-brutal.json"
jq -e '
  any(.inbounds[];
    .tag == "HYSTERIA2_IN"
    and .streamSettings.finalmask.quicParams.congestion == "brutal"
    and .streamSettings.finalmask.quicParams.brutalUp == "500 mbps"
    and .streamSettings.finalmask.quicParams.brutalDown == "100 mbps"
    and .streamSettings.finalmask.quicParams.bbrProfile == "aggressive")
' "$TMP/xray-brutal.json" >/dev/null
if [[ -n "${XRAY_BIN:-}" ]]; then
    "$XRAY_BIN" run -test -config "$TMP/xray-brutal.json"
fi

# Parse helper checks
HOME="$TMP" KOKORO_ROOT="$ROOT" bash <<'SCRIPT'
set -euo pipefail
source "$KOKORO_ROOT/lib/common.sh"

check_ok() {
    local input="$1" expected="$2" got
    got="$(kokoro_hysteria_parse_mbps "$input")"
    [[ "$got" == "$expected" ]] || { echo "parse '$input': expected '$expected', got '$got'" >&2; exit 1; }
}
check_bad() {
    local input="$1"
    if kokoro_hysteria_parse_mbps "$input" >/dev/null 2>&1; then
        echo "parse '$input': unexpectedly succeeded" >&2
        exit 1
    fi
}

check_ok "0" "0"
check_ok "0mbps" "0"
check_ok "0gbps" "0"
check_ok "100" "100"
check_ok "100m" "100"
check_ok "100mb" "100"
check_ok "100mbps" "100"
check_ok "1g" "1000"
check_ok "1gb" "1000"
check_ok "1gbps" "1000"
check_ok " 500 Mbps " "500"
check_ok "00100m" "100"
check_ok "100000" "100000"
check_ok "100g" "100000"

check_bad ""
check_bad "-1"
check_bad "1.5"
check_bad "abc"
check_bad "100kbps"
check_bad "101g"
check_bad "100001"
check_bad "99999999999999999999999"
SCRIPT

# Preflight validation checks (invalid congestion / up_mbps / down_mbps)
HOME="$TMP" KOKORO_ROOT="$ROOT" TEST_TMP="$TMP" bash <<'SCRIPT'
set -euo pipefail
source "$KOKORO_ROOT/lib/preflight.sh"
kokoro_ensure_state

if (
    kokoro_cfg_set_str '.inbound.hysteria.congestion' 'cubic'
    kokoro_preflight_hysteria
) >/dev/null 2>&1; then
    echo "preflight unexpectedly accepted invalid congestion" >&2
    exit 1
fi

for bad_json in '"100"' '-1' '1.5' '100001' 'false'; do
    if (
        kokoro_cfg_set '.inbound.hysteria.up_mbps' "$bad_json"
        kokoro_preflight_hysteria
    ) >/dev/null 2>&1; then
        echo "preflight unexpectedly accepted up_mbps=$bad_json" >&2
        exit 1
    fi
    if (
        kokoro_cfg_set '.inbound.hysteria.down_mbps' "$bad_json"
        kokoro_preflight_hysteria
    ) >/dev/null 2>&1; then
        echo "preflight unexpectedly accepted down_mbps=$bad_json" >&2
        exit 1
    fi
done

# Verify CLI speed handler without root
kokoro_need_root() { :; }
kokoro_cfg_set '.inbound.hysteria.up_mbps' '0'
kokoro_cfg_set '.inbound.hysteria.down_mbps' '0'
kokoro_cfg_set_str '.inbound.hysteria.congestion' 'bbr'

kokoro_hysteria_speed_cli speed --up 1gbps --down 200mbps >/dev/null
[[ "$(kokoro_cfg '.inbound.hysteria.up_mbps')" == "1000" ]]
[[ "$(kokoro_cfg '.inbound.hysteria.down_mbps')" == "200" ]]
[[ "$(kokoro_cfg '.inbound.hysteria.congestion')" == "brutal" ]]

kokoro_hysteria_speed_cli speed --up 0 >/dev/null
[[ "$(kokoro_cfg '.inbound.hysteria.up_mbps')" == "0" ]]
[[ "$(kokoro_cfg '.inbound.hysteria.down_mbps')" == "200" ]]
[[ "$(kokoro_cfg '.inbound.hysteria.congestion')" == "brutal" ]]

kokoro_hysteria_speed_cli speed reset >/dev/null
[[ "$(kokoro_cfg '.inbound.hysteria.up_mbps')" == "0" ]]
[[ "$(kokoro_cfg '.inbound.hysteria.down_mbps')" == "0" ]]
[[ "$(kokoro_cfg '.inbound.hysteria.congestion')" == "bbr" ]]
SCRIPT

echo "hysteria render: ok"
