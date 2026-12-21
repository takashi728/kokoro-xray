#!/usr/bin/env bash
# REALITY target network checks, shared by scans and manual selection.

source "$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/common.sh"

kokoro_reality_ip_literal() {
    local ip="$1" octet count=0
    local -a octets
    if [[ "$ip" == *:* ]]; then
        [[ "$ip" =~ ^[0-9a-fA-F:]+$ && "$ip" != *:::* ]] || return 1
        [[ "$ip" != :* || "$ip" == ::* ]] || return 1
        [[ "$ip" != *: || "$ip" == *:: ]] || return 1
        IFS=: read -ra octets <<<"$ip"
        for octet in "${octets[@]}"; do
            [[ "${#octet}" -le 4 ]] || return 1
            [[ -z "$octet" ]] || count=$((count + 1))
        done
        if [[ "$ip" == *::* ]]; then
            [[ "${ip#*::}" != *::* ]] && (( count < 8 ))
        else
            [[ "$ip" != :* && "$ip" != *: ]] && (( count == 8 ))
        fi
    else
        [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
        IFS=. read -ra octets <<<"$ip"
        for octet in "${octets[@]}"; do
            [[ "${#octet}" -le 3 && ( "$octet" == 0 || "$octet" != 0* ) ]] &&
                (( 10#$octet <= 255 )) || return 1
        done
    fi
}

kokoro_reality_endpoint() {
    if [[ "$1" == *:* ]]; then printf '[%s]:443\n' "$1"
    else printf '%s:443\n' "$1"; fi
}

kokoro_reality_lookup_asns() {
    local ip="$1" response cache="" tmp
    kokoro_reality_ip_literal "$ip" || return 1
    if [[ -n "${KOKORO_REALITY_ASN_CACHE:-}" ]]; then
        cache="${KOKORO_REALITY_ASN_CACHE}/${ip//:/_}"
        if [[ -s "$cache" ]]; then cat "$cache"; return 0; fi
    fi
    response="$(curl -fsS --connect-timeout 3 --max-time 8 --get \
        --data-urlencode "resource=$ip" \
        https://stat.ripe.net/data/network-info/data.json)" || return 1
    response="$(jq -er '
        select(.status == "ok") | .data.asns
        | select(type == "array" and length > 0)
        | map(tostring) | select(all(.[]; test("^[0-9]+$")))
        | unique | join(",")
    ' <<<"$response")" || return 1
    [[ -n "$response" ]] || return 1
    if [[ -n "$cache" ]]; then
        tmp="$(mktemp "${cache}.XXXXXX")" || return 1
        printf '%s\n' "$response" >"$tmp"
        mv "$tmp" "$cache"
    fi
    printf '%s\n' "$response"
}

kokoro_reality_is_cdn_asn() {
    local asns="$1" asn
    local -a list
    IFS=, read -ra list <<<"$asns"
    for asn in "${list[@]}"; do
        case "$asn" in
            13335|209242|14789|395747|\
            54113|\
            20940|16625|12222|35994|32787|23454|23455|31107|31108|31109|31110|21342|\
            15133|22822|\
            19551|\
            30148|\
            33438|20446|\
            200325|\
            199524|\
            60068|\
            45102|132203|37963|55990|24429)
                return 0
                ;;
        esac
    done
    return 1
}

kokoro_reality_network_init() {
    local ip asns server_ips v6_list v6 explicit=false
    ip="${KOKORO_PUBLIC_ADDRESS:-}"
    if [[ -n "$ip" ]]; then
        explicit=true
    else
        ip="$(curl -4 -fsS --connect-timeout 3 --max-time 8 https://api.ipify.org)" || {
            kokoro_warn "cannot detect public IPv4; set KOKORO_PUBLIC_ADDRESS to this VPS's public IP"
            return 1
        }
    fi
    kokoro_reality_ip_literal "$ip" || {
        kokoro_warn "REALITY ASN checks require a literal public IP: $ip"
        return 1
    }
    server_ips="$ip"
    if [[ "$explicit" == "false" ]] && command -v ip >/dev/null 2>&1; then
        v6_list="$(ip -j -6 address show scope global 2>/dev/null | jq -r '
            .[].addr_info[] | select(.tentative != true and .dadfailed != true) | .local
        ' 2>/dev/null || true)"
        while IFS= read -r v6; do
            [[ -n "$v6" ]] || continue
            kokoro_reality_ip_literal "$v6" || continue
            [[ ",${server_ips}," == *",${v6},"* ]] || server_ips+=",${v6}"
        done <<<"$v6_list"
    fi
    export KOKORO_REALITY_SERVER_IP="$ip" KOKORO_REALITY_SERVER_IPS="$server_ips"
    if asns="$(kokoro_reality_lookup_asns "$ip")"; then
        export KOKORO_REALITY_SERVER_ASNS="$asns"
    else
        kokoro_warn "cannot establish announcing ASN for $ip; falling back to closest non-CDN targets"
        export KOKORO_REALITY_SERVER_ASNS=""
    fi
}

kokoro_reality_classify_target() {
    local host="$1" ips ip asns asn selected="" all_same_asn=true has_cdn_asn=false
    local server_ips="${KOKORO_REALITY_SERVER_IPS:-${KOKORO_REALITY_SERVER_IP:-}}"
    ips="$(timeout "${KOKORO_REALITY_SCAN_TIMEOUT:-8}" getent ahosts "$host" |
        awk '{print $1}' | sort -u)"
    [[ -n "$ips" ]] || {
        printf 'dns-fail\n'
        return 1
    }
    [[ -n "${KOKORO_REALITY_SERVER_ASNS:-}" ]] || all_same_asn=false
    while IFS= read -r ip; do
        kokoro_reality_ip_literal "$ip" || {
            printf 'dns-fail\n'
            return 1
        }
        if [[ -n "$server_ips" && ",${server_ips}," == *",${ip},"* ]]; then
            printf 'self-ip\t%s\n' "$ip"
            return 2
        fi
        # Prefer IPv4, matching the default client address family.
        if [[ -z "$selected" || ( "$selected" == *:* && "$ip" != *:* ) ]]; then
            selected="$ip"
        fi
        if asns="$(kokoro_reality_lookup_asns "$ip")"; then
            if kokoro_reality_is_cdn_asn "$asns"; then
                has_cdn_asn=true
            fi
            if [[ "$all_same_asn" == "true" ]]; then
                local -a origins
                IFS=, read -ra origins <<<"$asns"
                for asn in "${origins[@]}"; do
                    [[ ",${KOKORO_REALITY_SERVER_ASNS}," == *",${asn},"* ]] || all_same_asn=false
                done
            fi
        else
            all_same_asn=false
        fi
    done <<<"$ips"
    if [[ -n "${KOKORO_REALITY_SERVER_ASNS:-}" && "$all_same_asn" == "true" ]]; then
        printf 'same-asn\t%s\n' "$selected"
        return 0
    fi
    if [[ "$has_cdn_asn" == "true" ]]; then
        printf 'cdn-asn\t%s\n' "$selected"
        return 3
    fi
    printf 'non-cdn\t%s\n' "$selected"
    return 0
}

kokoro_reality_target_ip() {
    local result
    result="$(kokoro_reality_classify_target "$1")" || return 1
    [[ "$result" == same-asn$'\t'* ]] || return 1
    printf '%s\n' "${result#*$'\t'}"
}

kokoro_reality_provider_hosts() {
    local host
    # PTR suffixes are candidate hints only; they still need ASN and TLS checks.
    while IFS= read -r host; do
        host="${host%.}"
        while [[ "$host" == *.* ]]; do
            printf '%s\n' "$host" "www.$host"
            host="${host#*.}"
        done
    done < <(timeout "${KOKORO_REALITY_SCAN_TIMEOUT:-8}" getent hosts \
        "$KOKORO_REALITY_SERVER_IP" 2>/dev/null | awk '{for (i=2;i<=NF;i++) print $i}')
}
