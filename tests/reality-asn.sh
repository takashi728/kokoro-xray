#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export KOKORO_ROOT="$ROOT" KOKORO_PUBLIC_ADDRESS=203.0.113.10
export HOME="$TMP" TMP
source "$ROOT/lib/reality-scan.sh"
source "$ROOT/lib/reality-asn.sh"

curl() {
    local resource="" arg
    for arg in "$@"; do
        [[ "$arg" == resource=* ]] && resource="${arg#resource=}"
    done
    if [[ -z "$resource" ]]; then
        if [[ "$*" == *https://cdn-hdr.example/* ]]; then
            printf 'HTTP/2 200\r\ncf-ray: 12345-NRT\r\n\r\n'
            return 0
        fi
        printf 'HTTP/2 200\r\n\r\n'
        return 0
    fi
    case "$resource" in
        203.0.113.10|203.0.113.20|2001:db8::20)
            printf '{"status":"ok","data":{"asns":[64500]}}' ;;
        203.0.113.30)
            printf '{"status":"ok","data":{"asns":[64501]}}' ;;
        203.0.113.35)
            printf '{"status":"ok","data":{"asns":[13335]}}' ;;
        203.0.113.36)
            printf '{"status":"ok","data":{"asns":[64502]}}' ;;
        203.0.113.40)
            printf '{"status":"ok","data":{"asns":[64500,64501]}}' ;;
        203.0.113.50)
            printf '{"status":"ok","data":{"asns":[]}}' ;;
        *) return 1 ;;
    esac
}
getent() {
    case "$2" in
        match.example) printf '203.0.113.20 STREAM match.example\n' ;;
        foreign.example) printf '203.0.113.30 STREAM foreign.example\n' ;;
        cdn.example) printf '203.0.113.35 STREAM cdn.example\n' ;;
        cdn-hdr.example) printf '203.0.113.36 STREAM cdn-hdr.example\n' ;;
        mixed.example) printf '203.0.113.20 STREAM mixed.example\n203.0.113.30 STREAM mixed.example\n' ;;
        moas.example) printf '203.0.113.40 STREAM moas.example\n' ;;
        unknown.example) printf '203.0.113.50 STREAM unknown.example\n' ;;
        self.example) printf '203.0.113.10 STREAM self.example\n' ;;
        dual.example) printf '2001:db8::20 STREAM dual.example\n203.0.113.20 STREAM dual.example\n' ;;
        ipv6.example) printf '2001:db8::20 STREAM ipv6.example\n' ;;
        203.0.113.10) printf '203.0.113.10 vps.provider.example\n' ;;
        *) return 2 ;;
    esac
}
openssl() {
    printf '%s\n' "$*" >>"$TMP/tls-calls"
    if [[ "$1" == x509 ]]; then
        printf 'X509v3 Subject Alternative Name:\n    DNS:match.example, DNS:foreign.example, DNS:cdn-hdr.example\n'
    else
        printf 'Protocol version: TLSv1.3\nALPN protocol: h2\n'
    fi
}
kokoro_reality_cert_covers_host() { return 0; }
kokoro_reality_bad_redirect() { return 1; }
kokoro_reality_has_ocsp() { return 1; }
timeout() { shift; "$@"; }

kokoro_reality_network_init
[[ "$KOKORO_REALITY_SERVER_ASNS" == 64500 ]]
for address in 999.0.0.1 '::::' '1:2:3' '1:2:3:4:5:6:7:8:9' '2001::db8::1'; do
    if kokoro_reality_ip_literal "$address"; then
        echo "invalid IP accepted: $address" >&2; exit 1
    fi
done

# Strict same-ASN helper keeps exact semantics.
[[ "$(kokoro_reality_target_ip match.example)" == 203.0.113.20 ]]
[[ "$(kokoro_reality_target_ip dual.example)" == 203.0.113.20 ]]
[[ "$(kokoro_reality_target_ip ipv6.example)" == 2001:db8::20 ]]
[[ "$(kokoro_reality_endpoint 2001:db8::20)" == '[2001:db8::20]:443' ]]
for host in foreign.example cdn.example mixed.example moas.example unknown.example self.example; do
    if kokoro_reality_target_ip "$host" >/dev/null; then
        echo "strict same-ASN helper accepted unsafe target: $host" >&2
        exit 1
    fi
done

# Self-IP must report self-ip (not asn-mismatch-or-unknown) and never touch TLS.
row="$(kokoro_reality_validate_one self.example)"
[[ "$row" == $'FAIL\t0\t0\tself-ip\tself.example' ]] || {
    echo "expected self-ip rejection, got: $row" >&2; exit 1
}
# Known CDN ASN must be rejected before TLS.
row="$(kokoro_reality_validate_one cdn.example)"
[[ "$row" == $'FAIL\t0\t0\tcdn-asn\tcdn.example' ]] || {
    echo "expected cdn-asn rejection, got: $row" >&2; exit 1
}
[[ ! -e "$TMP/tls-calls" ]]

# Same-ASN target passes with same-asn tag.
row="$(kokoro_reality_validate_one match.example)"
[[ "$row" == OK$'\t'* && "$row" == *same-asn* ]] || {
    echo "expected same-asn OK, got: $row" >&2; exit 1
}
[[ "$(cut -f6 <<<"$row")" == 203.0.113.20 ]]
grep -q -- '-connect 203.0.113.20:443' "$TMP/tls-calls"
grep -q -- '-verify_hostname match.example -verify_return_error' "$TMP/tls-calls"

# Non-CDN foreign-ASN target passes with non-cdn tag; CDN headers are rejected.
row="$(kokoro_reality_validate_one foreign.example)"
[[ "$row" == OK$'\t'* && "$row" == *non-cdn* ]] || {
    echo "expected non-cdn OK, got: $row" >&2; exit 1
}
row="$(kokoro_reality_validate_one cdn-hdr.example)"
[[ "$row" == FAIL$'\t'*$'\t0\tcdn-detected\tcdn-hdr.example' ]] || {
    echo "expected cdn-detected rejection, got: $row" >&2; exit 1
}

# Manual selection pins tested address and emits clear reasons on rejection.
kokoro_ensure_state
kokoro_reality_apply_host match.example >/dev/null
[[ "$(kokoro_cfg '.inbound.reality.dest')" == '203.0.113.20:443' ]]
[[ "$(kokoro_cfg '.inbound.reality.server_names[0]')" == match.example ]]
before="$(sha256sum "$KOKORO_CONFIG")"
if kokoro_reality_apply_host self.example 2>"$TMP/self.err"; then
    echo 'manual selection accepted self-ip target' >&2; exit 1
fi
grep -qi "own IP" "$TMP/self.err"
[[ "$(sha256sum "$KOKORO_CONFIG")" == "$before" ]]
if kokoro_reality_apply_host cdn.example 2>"$TMP/cdn.err"; then
    echo 'manual selection accepted CDN target' >&2; exit 1
fi
grep -qi "CDN" "$TMP/cdn.err"
[[ "$(sha256sum "$KOKORO_CONFIG")" == "$before" ]]
kokoro_reality_apply_host foreign.example >"$TMP/foreign.log" 2>&1
[[ "$(kokoro_cfg '.inbound.reality.dest')" == '203.0.113.30:443' ]]
[[ "$(kokoro_cfg '.inbound.reality.server_names[0]')" == foreign.example ]]
grep -q 'non-CDN fallback' "$TMP/foreign.log"

# Non-literal server address is rejected; unknown server ASN falls back cleanly.
if (KOKORO_PUBLIC_ADDRESS=vps.example; kokoro_reality_network_init) 2>/dev/null; then
    echo 'hostname accepted as the server IP' >&2; exit 1
fi
(
    KOKORO_PUBLIC_ADDRESS=203.0.113.50
    kokoro_reality_network_init 2>"$TMP/unknown-asn.err"
    [[ -z "$KOKORO_REALITY_SERVER_ASNS" ]]
    grep -q 'falling back to closest non-CDN targets' "$TMP/unknown-asn.err"
    row="$(kokoro_reality_validate_one foreign.example)"
    [[ "$row" == OK$'\t'* && "$row" == *non-cdn* ]]
)
kokoro_reality_provider_hosts | grep -qx 'www.provider.example'

# Ranking prefers latency over score for same-asn.
printf 'OK\t100\t200\ttls1.3,h2,same-asn\tslow.example\t203.0.113.20\nOK\t90\t10\ttls1.3,h2,same-asn\tmatch.example\t203.0.113.20\n' >"$TMP/ranked"
kokoro_reality_scan_pick "$TMP/ranked" 10 false same-asn >/dev/null
[[ "$(kokoro_cfg '.inbound.reality.server_names[0]')" == match.example ]]

# Onboarding retries rejected self/CDN input and accepts verified non-CDN or same-ASN.
source "$ROOT/lib/onboard.sh"
kokoro_onboard_reality_target false <<< $'self.example\ncdn.example\nmatch.example' >"$TMP/onboard.log" 2>&1
[[ "$(kokoro_cfg '.inbound.reality.server_names[0]')" == match.example ]]
if kokoro_onboard_reality_target false <<< '' >/dev/null 2>&1; then
    echo 'empty onboarding input selected an unchecked target' >&2; exit 1
fi
kokoro_cfg_set '.inbound.mode' '"reality"'
kokoro_cfg_set_str '.inbound.transport' raw
for bad_host in self.example cdn.example; do
    kokoro_cfg_set '.inbound.reality.server_names' "[\"${bad_host}\"]"
    if (kokoro_onboard_edge </dev/null) >"$TMP/unattended.log" 2>&1; then
        echo "noninteractive onboarding accepted $bad_host" >&2; exit 1
    fi
done
kokoro_cfg_set '.inbound.reality.server_names' '["foreign.example"]'
kokoro_onboard_edge </dev/null >/dev/null
kokoro_cfg_set '.inbound.reality.server_names' '["match.example"]'
kokoro_onboard_edge </dev/null >/dev/null

# Worker subprocess tests: prefer same-asn when both same-asn and non-cdn pass.
export -f curl getent openssl timeout kokoro_reality_cert_covers_host kokoro_reality_bad_redirect kokoro_reality_has_ocsp
kokoro_reality_scan --domains match.example,foreign.example,cdn.example,self.example --apply >"$TMP/scan-same.log" 2>&1
grep -q 'same-asn' "$TMP/scan-same.log"
[[ "$(jq -r '.inbound.reality.server_names[0]' "$KOKORO_CONFIG")" == match.example ]]
[[ "$(jq -r '.inbound.reality.dest' "$KOKORO_CONFIG")" == '203.0.113.20:443' ]]

# When no same-asn target exists, fall back to verified non-cdn target.
kokoro_cfg_set '.inbound.reality.server_names' '[]'
kokoro_reality_scan --domains foreign.example,cdn.example,cdn-hdr.example,self.example --apply >"$TMP/scan-fallback.log" 2>&1
grep -q 'falling back to closest verified non-CDN targets' "$TMP/scan-fallback.log"
[[ "$(jq -r '.inbound.reality.server_names[0]' "$KOKORO_CONFIG")" == foreign.example ]]
[[ "$(jq -r '.inbound.reality.dest' "$KOKORO_CONFIG")" == '203.0.113.30:443' ]]

# When server ASN is unknown, scan still succeeds with non-cdn fallback.
(
    export KOKORO_PUBLIC_ADDRESS=203.0.113.50
    kokoro_reality_scan --domains foreign.example,cdn.example --apply >"$TMP/scan-unknown-asn.log" 2>&1
    grep -q 'ASN unknown' "$TMP/scan-unknown-asn.log"
    [[ "$(jq -r '.inbound.reality.server_names[0]' "$KOKORO_CONFIG")" == foreign.example ]]
)

# When only CDN and self-ip candidates exist, scan fails without changing config.
cp "$KOKORO_CONFIG" "$TMP/saved-config"
getent() {
    case "$2" in
        203.0.113.10) printf '203.0.113.10 vps.provider.example\n' ;;
        self.example) printf '203.0.113.10 STREAM self.example\n' ;;
        *) printf '203.0.113.35 STREAM cdn.example\n' ;;
    esac
}
export -f getent
if kokoro_reality_scan --domains cdn.example,self.example --apply >"$TMP/empty.log" 2>&1; then
    echo 'all-CDN/self-ip scan unexpectedly applied a target' >&2; exit 1
fi
grep -q 'no verified same-ASN or non-CDN target' "$TMP/empty.log"
cmp "$KOKORO_CONFIG" "$TMP/saved-config"
[[ -z "${KOKORO_REALITY_ASN_CACHE:-}" ]]
echo 'reality-asn-test OK'