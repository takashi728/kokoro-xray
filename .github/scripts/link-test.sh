#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FIX="${ROOT}/.github/fixtures"
tmp_home="$(mktemp -d)"
install -d -m 700 "${tmp_home}/.kokoro-xray"
cp "${FIX}/edge-config.json" "${tmp_home}/.kokoro-xray/config.json"
cp "${FIX}/edge-secrets.json" "${tmp_home}/.kokoro-xray/secrets.json"
export KOKORO_PUBLIC_ADDRESS=203.0.113.10

HOME="$tmp_home" KOKORO_ROOT="$ROOT" bash <<'SCRIPT'
set -euo pipefail
source "${KOKORO_ROOT}/lib/link.sh"
kokoro_ensure_state >/dev/null

expected_pbk="$(kokoro_sec '.inbound.reality.public_key')"
expected_encryption="$(kokoro_sec '.inbound.vless_encryption.encryption')"
reality="$(kokoro_link_reality_url | tr -d '\n')"
[[ "$reality" == vless://* ]]
[[ "$reality" == *"security=reality"* ]]
[[ "$reality" == *"type=xhttp"* ]]
[[ "$reality" == *"pbk=${expected_pbk}"* ]]
[[ "$reality" == *"encryption=${expected_encryption}"* ]]
[[ "$reality" == *"@203.0.113.10:443"* ]]

reality_json="$(kokoro_link_show --json reality)"
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].tag == "kokoro-reality"' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].settings.address == "203.0.113.10" and (.outbounds[0].settings | has("vnext") | not)' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].streamSettings.network == "xhttp"' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].streamSettings.security == "reality"' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].streamSettings.realitySettings.serverName == "www.cloudflare.com"' >/dev/null
printf '%s\n' "$reality_json" | jq -e --arg key "$expected_pbk" '.outbounds[0].streamSettings.realitySettings.publicKey == $key' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].streamSettings.realitySettings.shortId == "0123abcd"' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.outbounds[0].streamSettings.xhttpSettings.path | startswith("/")' >/dev/null
expected_xmux='{"maxConcurrency":"8-16","hMaxRequestTimes":"600-900","hMaxReusableSecs":"1800-3000","hKeepAlivePeriod":30}'
printf '%s\n' "$reality_json" | jq -e --argjson xmux "$expected_xmux" '
    .outbounds[0].streamSettings.xhttpSettings | . == {path, xmux: $xmux}
' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.policy.levels["0"] == {handshake: 4, connIdle: 300, bufferSize: 512}' >/dev/null
printf '%s\n' "$reality_json" | jq -e 'all(.inbounds[]; .sniffing.enabled == true and .sniffing.routeOnly == true)' >/dev/null
printf '%s\n' "$reality_json" | jq -e --arg encryption "$expected_encryption" '.outbounds[0].settings.encryption == $encryption' >/dev/null
printf '%s\n' "$reality_json" | jq -e '.routing.rules[-1].outboundTag == "kokoro-reality"' >/dev/null

if command -v xray >/dev/null 2>&1; then
    printf '%s\n' "$reality_json" >"${HOME}/.kokoro-xray/client-reality.json"
    xray run -test -config "${HOME}/.kokoro-xray/client-reality.json"
fi

tls="$(kokoro_link_tls_url | tr -d '\n')"
[[ "$tls" == vless://* ]]
[[ "$tls" == *"security=tls"* ]]
[[ "$tls" == *"cdn.example.com"* ]]
[[ "$tls" == *"host=cdn.example.com"* ]]
[[ "$tls" == *"sni=cdn.example.com"* ]]
[[ "$tls" == *"fp=chrome"* ]]
[[ "$tls" == *"alpn=h2"* ]]
[[ "$tls" == *"encryption=${expected_encryption}"* ]]

tls_json="$(kokoro_link_tls_json)"
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].tag == "kokoro-tls"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.security == "tls"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.tlsSettings.serverName == "cdn.example.com"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.tlsSettings.minVersion == "1.3"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.tlsSettings.fingerprint == "chrome"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.tlsSettings.alpn[0] == "h2"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.xhttpSettings.mode == "auto"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.xhttpSettings.scMinPostsIntervalMs == 1' >/dev/null
printf '%s\n' "$tls_json" | jq -e --arg encryption "$expected_encryption" '.outbounds[0].settings.encryption == $encryption and (.outbounds[0].settings | has("vnext") | not)' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.outbounds[0].streamSettings.xhttpSettings.xPaddingObfsMode == true' >/dev/null
printf '%s\n' "$tls_json" | jq -e --argjson xmux "$expected_xmux" '.outbounds[0].streamSettings.xhttpSettings.xmux == $xmux' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.policy.levels["0"] == {handshake: 4, connIdle: 300, bufferSize: 512}' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.dns.servers == ["https://cloudflare-dns.com/dns-query"]' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.dns.queryStrategy == "UseIP"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[0].outboundTag == "BLOCK"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[0].domain | index("geosite:category-ads-all")' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[1].outboundTag == "BLOCK"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[1].domain | index("domain:dns.google")' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[2].outboundTag == "BLOCK"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[2].ip | index("8.8.8.8")' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[3].outboundTag == "kokoro-tls"' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[3].domain | index("domain:googleapis.cn")' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[3].domain | index("domain:gstatic.cn")' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules | map(select(.domain[]? == "regexp:.*\\.ru$")) | length > 0' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules | map(select(.ip[]? == "geoip:cn")) | length > 0' >/dev/null
printf '%s\n' "$tls_json" | jq -e '.routing.rules[-1].outboundTag == "kokoro-tls"' >/dev/null

cli_tls_json="$(kokoro_link_show --json tls)"
printf '%s\n' "$cli_tls_json" | jq -e '
    .outbounds[0] | .tag == "kokoro-tls" and
    (.streamSettings.xhttpSettings | .sessionIDTable == "Base62" and .sessionIDLength == "22-26")
' >/dev/null

if command -v xray >/dev/null 2>&1; then
    printf '%s\n' "$cli_tls_json" >"${HOME}/.kokoro-xray/client-tls.json"
    xray run -test -config "${HOME}/.kokoro-xray/client-tls.json"
fi

kokoro_cfg_set '.inbound.vless_encryption.enabled' 'false'
disabled_tls="$(kokoro_link_tls_url | tr -d '\n')"
[[ "$disabled_tls" == *"encryption=none"* ]]

kokoro_cfg_set '.inbound.hysteria.enabled' 'true'
kokoro_cfg_set_str '.inbound.hysteria.domain' 'hy2.example.com'
kokoro_cfg_set_str '.inbound.hysteria.ports' '443,20000-20020'
kokoro_sec_set_str '.inbound.hysteria.auth' 'test-auth'
kokoro_sec_set_str '.inbound.hysteria.obfs_password' 'test-obfs'
hysteria="$(kokoro_link_hysteria_url | tr -d '\n')"
[[ "$hysteria" == hysteria2://test-auth@hy2.example.com:443/\?* ]]
[[ "$hysteria" != *":443,20000-20020"* ]]
[[ "$hysteria" == *"obfs=salamander"* ]]
[[ "$hysteria" != *"obfs=gecko"* ]]
[[ "$hysteria" == *"sni=hy2.example.com"* ]]
[[ "$hysteria" == *"mport=443%2C20000-20020"* ]]
[[ "$hysteria" == *"&port=443%2C20000-20020"* ]]
[[ "$hysteria" == *"&mportHopInt=10"* ]]
[[ "$hysteria" != *"upmbps="* ]]
[[ "$hysteria" != *"downmbps="* ]]

hysteria_json="$(kokoro_link_show --json hysteria)"
printf '%s\n' "$hysteria_json" | jq -e '.outbounds[0].settings.port == 443' >/dev/null
printf '%s\n' "$hysteria_json" | jq -e '.routing.rules == [{"type":"field","network":"tcp,udp","outboundTag":"kokoro-hysteria2"}]' >/dev/null
printf '%s\n' "$hysteria_json" | jq -e '.policy.levels["0"] == {handshake: 4, connIdle: 300, bufferSize: 512}' >/dev/null
printf '%s\n' "$hysteria_json" | jq -e '
    .outbounds[0].streamSettings.finalmask.udp[1] == {
      "type": "udphop",
      "settings": {"mode":"intervalremote","interval":"10-20","remotePorts":"443,20000-20020"}
    }
    and (.outbounds[0].streamSettings.finalmask.quicParams | has("udpHop") | not)
    and (.outbounds[0].streamSettings.finalmask.quicParams | has("brutalUp") | not)
    and (.outbounds[0].streamSettings.finalmask.quicParams | has("brutalDown") | not)
    and .outbounds[0].streamSettings.finalmask.quicParams.maxStreamReceiveWindow == 16777216
    and .outbounds[0].streamSettings.finalmask.quicParams.maxConnectionReceiveWindow == 41943040
    and .outbounds[0].streamSettings.finalmask.quicParams.keepAlivePeriod == 15
' >/dev/null
printf '%s\n' "$hysteria_json" | jq -e '.outbounds[0].streamSettings.tlsSettings.serverName == "hy2.example.com"' >/dev/null
printf '%s\n' "$hysteria_json" | jq -e '.outbounds[0].streamSettings.tlsSettings.minVersion == "1.3"' >/dev/null
printf '%s\n' "$hysteria_json" | jq -e '
    .outbounds[0].streamSettings.finalmask.udp[0].type == "salamander"
    and (.outbounds[0].streamSettings.finalmask.udp[0].settings | has("packetSize") | not)
' >/dev/null

if command -v xray >/dev/null 2>&1; then
    printf '%s\n' "$hysteria_json" >"${HOME}/.kokoro-xray/client-hysteria.json"
    xray run -test -config "${HOME}/.kokoro-xray/client-hysteria.json"
fi

# Client-side Hysteria2 Brutal speed overrides.
hy2_override="$(kokoro_link_show --json hysteria --down 500 --up 100)"
printf '%s\n' "$hy2_override" | jq -e '
    .outbounds[0].streamSettings.finalmask.quicParams.congestion == "brutal"
    and .outbounds[0].streamSettings.finalmask.quicParams.brutalDown == "500 mbps"
    and .outbounds[0].streamSettings.finalmask.quicParams.brutalUp == "100 mbps"
    and .outbounds[0].streamSettings.finalmask.quicParams.bbrProfile == "aggressive"
' >/dev/null
if command -v xray >/dev/null 2>&1; then
    printf '%s\n' "$hy2_override" >"${HOME}/.kokoro-xray/client-hysteria-brutal.json"
    xray run -test -config "${HOME}/.kokoro-xray/client-hysteria-brutal.json"
fi

# Server-to-client direction inversion (server up=500 -> client down=500, server down=100 -> client up=100).
kokoro_cfg_set '.inbound.hysteria.up_mbps' '500'
kokoro_cfg_set '.inbound.hysteria.down_mbps' '100'
hy2_inverted_url="$(kokoro_link_hysteria_url | tr -d '\n')"
[[ "$hy2_inverted_url" == *"&upmbps=100"* ]]
[[ "$hy2_inverted_url" == *"&downmbps=500"* ]]
hy2_inverted_json="$(kokoro_link_show --json hysteria)"
printf '%s\n' "$hy2_inverted_json" | jq -e '
    .outbounds[0].streamSettings.finalmask.quicParams.congestion == "brutal"
    and .outbounds[0].streamSettings.finalmask.quicParams.brutalDown == "500 mbps"
    and .outbounds[0].streamSettings.finalmask.quicParams.brutalUp == "100 mbps"
' >/dev/null
kokoro_cfg_set '.inbound.hysteria.up_mbps' '0'
kokoro_cfg_set '.inbound.hysteria.down_mbps' '0'

# Invalid speed must fail non-zero.
if (kokoro_link_show --json hysteria --up abc) >/dev/null 2>&1; then
    echo "invalid --up unexpectedly succeeded" >&2
    exit 1
fi

# Native Linux TUN mode export checks across profiles.
if (kokoro_link_show --tun) >/dev/null 2>&1; then
    echo "--tun without --json unexpectedly succeeded" >&2
    exit 1
fi

check_tun_common() {
    local json="$1" auto_dns="$2" label="$3"
    printf '%s\n' "$json" | jq -e --argjson auto_dns "$auto_dns" '
        .inbounds[0].tag == "tun-in"
        and .inbounds[0].protocol == "tun"
        and .inbounds[0].port == 0
        and .inbounds[0].settings.name == "xray_tun"
        and .inbounds[0].settings.mtu == 1500
        and .inbounds[0].settings.gateway == ["172.19.0.1/30", "fdfe:dcba:9876::1/126"]
        and .inbounds[0].settings.autoSystemRoutingTable == ["0.0.0.0/0", "::/0"]
        and .inbounds[0].settings.autoOutboundsInterface == "auto"
        and .inbounds[0].settings.autoSystemDnsToGateway == $auto_dns
        and .inbounds[0].sniffing.enabled == true
        and .inbounds[0].sniffing.routeOnly == true
        and any(.inbounds[]; .tag == "socks-in")
        and any(.inbounds[]; .tag == "http-in")
        and any(.outbounds[]; .tag == "DIRECT" and .protocol == "freedom")
        and any(.outbounds[]; .tag == "BLOCK" and .protocol == "blackhole")
        and any(.outbounds[]; .tag == "dns-out" and .protocol == "dns")
        and .routing.rules[0] == {type:"field", inboundTag:["tun-in"], port:53, outboundTag:"dns-out"}
        and .routing.rules[1] == {type:"field", inboundTag:["tun-in"], ip:["geoip:private"], outboundTag:"DIRECT"}
        and .routing.rules[2] == {type:"field", inboundTag:["tun-in"], domain:["geosite:private"], outboundTag:"DIRECT"}
        and .dns.queryStrategy == "UseIP"
        and .dns.servers[-1] == "https://1.1.1.1/dns-query"
    ' >/dev/null || { echo "TUN common assertions failed for ${label}" >&2; exit 1; }
    if command -v xray >/dev/null 2>&1; then
        printf '%s\n' "$json" >"${HOME}/.kokoro-xray/client-tun-${label}.json"
        xray run -test -config "${HOME}/.kokoro-xray/client-tun-${label}.json" >/dev/null
    fi
}

reality_tun="$(kokoro_link_show --json reality --tun)"
check_tun_common "$reality_tun" true reality
printf '%s\n' "$reality_tun" | jq -e '.dns.servers == ["https://1.1.1.1/dns-query"]' >/dev/null

tls_tun="$(kokoro_link_show --json tls --tun)"
tls_tun_before="$(kokoro_link_show --tun --json tls)"
[[ "$tls_tun" == "$tls_tun_before" ]]
check_tun_common "$tls_tun" true tls
printf '%s\n' "$tls_tun" | jq -e '
    .dns.servers[0] == {address:"https+local://1.1.1.1/dns-query", domains:["full:cdn.example.com"], skipFallback:true}
    and .dns.servers[1] == {address:"223.5.5.5", domains:["full:cdn.example.com"], skipFallback:true}
' >/dev/null

tls_tun_nodns="$(kokoro_link_show --json tls --tun-no-dns)"
check_tun_common "$tls_tun_nodns" false tls-nodns

hy2_tun="$(kokoro_link_show --json hysteria --tun)"
check_tun_common "$hy2_tun" true hysteria
printf '%s\n' "$hy2_tun" | jq -e '
    .dns.servers[0].domains == ["full:hy2.example.com"]
    and .dns.servers[1].domains == ["full:hy2.example.com"]
' >/dev/null

hy2_tun_brutal="$(kokoro_link_show --json hysteria --down 1gbps --up 200m --tun)"
check_tun_common "$hy2_tun_brutal" true hysteria-brutal
printf '%s\n' "$hy2_tun_brutal" | jq -e '
    (.outbounds[] | select(.tag == "kokoro-hysteria2").streamSettings.finalmask.quicParams) as $q
    | $q.congestion == "brutal" and $q.brutalDown == "1000 mbps" and $q.brutalUp == "200 mbps"
' >/dev/null

kokoro_cfg_set '.inbound.xhttp_split' 'true'
split_tun="$(kokoro_link_show --json xhttp-split cdn-h2 reality=203.0.113.10 --tun)"
check_tun_common "$split_tun" true xhttp-split
printf '%s\n' "$split_tun" | jq -e '.dns.servers[0].domains == ["full:cdn.example.com"]' >/dev/null

rr_tun="$(kokoro_link_show --tun --json round-robin --strategy roundRobin 203.0.113.10 cdn-h2 reality=203.0.113.10)"
check_tun_common "$rr_tun" true round-robin
printf '%s\n' "$rr_tun" | jq -e '
    (.routing.balancers | length > 0)
    and (.dns.servers[0].domains | sort) == ["full:cdn.example.com", "full:hy2.example.com"]
' >/dev/null

rr_tun_brutal="$(kokoro_link_show --down 1gbps --up 200m --tun --json round-robin --strategy roundRobin 203.0.113.10 cdn-h2 reality=203.0.113.10)"
check_tun_common "$rr_tun_brutal" true round-robin-brutal
printf '%s\n' "$rr_tun_brutal" | jq -e '
    (.outbounds[] | select(.tag == "kokoro-rr-hy2").streamSettings.finalmask.quicParams) as $q
    | $q.congestion == "brutal" and $q.brutalDown == "1000 mbps" and $q.brutalUp == "200 mbps"
' >/dev/null
SCRIPT

rm -rf "$tmp_home"
echo "link-test OK"
