#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FIX="${ROOT}/.github/fixtures"
OUT="/tmp/kokoro-render-test"
mkdir -p "$OUT"

echo "== edge xray =="
jq -n -f "${ROOT}/lib/render.jq" \
    --slurpfile cfg "${FIX}/edge-config.json" \
    --slurpfile sec "${FIX}/edge-secrets.json" \
    >"${OUT}/edge-xray.json"
jq -e '.inbounds | length == 2' "${OUT}/edge-xray.json" >/dev/null
jq -e '(.outbounds | map(.tag) | index("TOR")) | not' "${OUT}/edge-xray.json" >/dev/null
jq -e '.outbounds | map(.tag) | index("WG_TO_EXIT")' "${OUT}/edge-xray.json" >/dev/null
jq -e '.routing.rules[-1].outboundTag == "WG_TO_EXIT"' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="REALITY_XHTTP_IN") | .listen == "127.0.0.1"' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="REALITY_XHTTP_IN") | .streamSettings.sockopt.trustedXForwardedFor == ["Kokoro-Trusted-XFF"]' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="REALITY_XHTTP_IN") | .settings.decryption | startswith("mlkem768x25519plus.native.600s.")' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="TLS_XHTTP_IN") | .settings.decryption | startswith("mlkem768x25519plus.native.600s.")' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="REALITY_XHTTP_IN") | .streamSettings.xhttpSettings.mode == null' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="TLS_XHTTP_IN") | .streamSettings.xhttpSettings.mode == "auto"' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="TLS_XHTTP_IN") | .streamSettings.xhttpSettings.xPaddingObfsMode == true' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="TLS_XHTTP_IN") | .streamSettings.xhttpSettings.xPaddingKey == "v"' "${OUT}/edge-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="TLS_XHTTP_IN") | .streamSettings.xhttpSettings | has("xmux") | not' "${OUT}/edge-xray.json" >/dev/null

echo "== edge single-node xray =="
jq -n -f "${ROOT}/lib/render.jq" \
    --slurpfile cfg "${FIX}/edge-single-config.json" \
    --slurpfile sec "${FIX}/edge-secrets.json" \
    >"${OUT}/edge-single-xray.json"
jq -e '(.outbounds | map(.tag) | index("WG_TO_EXIT")) | not' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules[0].domain[0] == "geosite:google"' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules[0].domain | index("domain:googleapis.cn")' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules[0].domain | index("domain:gstatic.cn")' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules | map(select(.domain[]? == "regexp:.*\\.ru$")) | length > 0' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules | map(select(.domain[]? == "regexp:.*\\.su$")) | length > 0' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules | map(select(.ip[]? == "geoip:ru")) | length > 0' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.routing.rules[-1].outboundTag == "DIRECT"' "${OUT}/edge-single-xray.json" >/dev/null
jq -e '.inbounds[] | select(.tag=="REALITY_XHTTP_IN") | .streamSettings.sockopt.trustedXForwardedFor == null' "${OUT}/edge-single-xray.json" >/dev/null

echo "== edge VLESS Encryption disabled =="
jq '.inbound.vless_encryption.enabled = false' "${FIX}/edge-single-config.json" >"${OUT}/edge-disabled-config.json"
jq -n -f "${ROOT}/lib/render.jq" \
    --slurpfile cfg "${OUT}/edge-disabled-config.json" \
    --slurpfile sec "${FIX}/edge-secrets.json" \
    >"${OUT}/edge-disabled-xray.json"
jq -e '.inbounds[0].settings.decryption == "none"' "${OUT}/edge-disabled-xray.json" >/dev/null

echo "== edge caddy =="
jq -n -r -f "${ROOT}/lib/caddy.jq" \
    --slurpfile cfg "${FIX}/edge-config.json" \
    --slurpfile sec "${FIX}/edge-secrets.json" \
    >"${OUT}/Caddyfile"
grep -q 'layer4' "${OUT}/Caddyfile"
grep -q 'listener_wrappers' "${OUT}/Caddyfile"
grep -q 'proxy tcp/127.0.0.1:8443' "${OUT}/Caddyfile"
grep -q 'header_up Kokoro-Trusted-XFF 1' "${OUT}/Caddyfile"
grep -q 'flush_interval -1' "${OUT}/Caddyfile"
grep -q 'read_buffer 65536' "${OUT}/Caddyfile"
grep -q 'write_buffer 65536' "${OUT}/Caddyfile"
jq -e '.inbounds[] | select(.tag=="TLS_XHTTP_IN") | .streamSettings.sockopt.trustedXForwardedFor == ["Kokoro-Trusted-XFF"]' "${OUT}/edge-xray.json" >/dev/null

echo "== exit xray =="
jq -n -f "${ROOT}/lib/render.jq" \
    --slurpfile cfg "${FIX}/exit-config.json" \
    --slurpfile sec "${FIX}/exit-secrets.json" \
    >"${OUT}/exit-xray.json"
jq -e '.inbounds[0].protocol == "wireguard"' "${OUT}/exit-xray.json" >/dev/null
jq -e '.outbounds | map(.tag) | index("TOR")' "${OUT}/exit-xray.json" >/dev/null
jq -e '.outbounds[] | select(.tag=="TOR") | .settings == {address: "127.0.0.1", port: 9050}' "${OUT}/exit-xray.json" >/dev/null
jq -e '.routing.rules[0].outboundTag == "TOR"' "${OUT}/exit-xray.json" >/dev/null
jq -e '.routing.rules[-1].outboundTag == "DIRECT"' "${OUT}/exit-xray.json" >/dev/null

echo "== authenticated outbound proxy =="
for protocol in socks http; do
    for role in edge exit; do
        jq --arg protocol "$protocol" '
            .outbound_proxy = {protocol: $protocol, address: "proxy.example.com", port: 1080,
                domains: ["google.com", "geosite:youtube", "geoip:ru"], user: "test-user", pass: "test-password"}
        ' "${FIX}/${role}-secrets.json" >"${OUT}/proxy-secrets.json"
        jq -n -f "${ROOT}/lib/render.jq" --slurpfile cfg "${FIX}/${role}-config.json" \
            --slurpfile sec "${OUT}/proxy-secrets.json" >"${OUT}/proxy-${role}.json"
        jq -e --arg protocol "$protocol" '
            .outbounds[-1] == {tag: "CUSTOM_PROXY", protocol: $protocol,
                settings: {address: "proxy.example.com", port: 1080, user: "test-user", pass: "test-password"}}
            and .routing.domainStrategy == "IPOnDemand"
            and ([.routing.rules[] | select(.network == "tcp" or .network == "udp")
                    | [.domain, .ip, .network, .outboundTag]] == [
                [["domain:google.com","geosite:youtube"], null, "tcp", "CUSTOM_PROXY"],
                [["domain:google.com","geosite:youtube"], null, "udp", "BLOCK"],
                [null, ["geoip:ru"], "tcp", "CUSTOM_PROXY"],
                [null, ["geoip:ru"], "udp", "BLOCK"]])
            and (.routing.rules[-1].outboundTag == (if .inbounds[0].protocol == "wireguard" then "DIRECT" else "WG_TO_EXIT" end))
        ' "${OUT}/proxy-${role}.json" >/dev/null
        if command -v xray >/dev/null 2>&1; then
            xray run -test -config "${OUT}/proxy-${role}.json"
        fi
    done
done
jq '.outbound_proxy.pass = ""' "${OUT}/proxy-secrets.json" >"${OUT}/proxy-invalid.json"
if jq -n -f "${ROOT}/lib/render.jq" --slurpfile cfg "${FIX}/exit-config.json" \
    --slurpfile sec "${OUT}/proxy-invalid.json" >/dev/null 2>&1; then
    echo "renderer accepted an empty proxy password" >&2
    exit 1
fi

if command -v xray >/dev/null 2>&1; then
    echo "== xray -test =="
    xray run -test -config "${OUT}/edge-xray.json"
    xray run -test -config "${OUT}/exit-xray.json"
else
    echo "skip xray -test (binary not installed)"
fi

echo "render-test OK"
