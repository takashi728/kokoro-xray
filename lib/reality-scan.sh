#!/usr/bin/env bash
# kokoro-xray — REALITY target scanner (requirement-based validation)

: "${KOKORO_ROOT:=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
source "${KOKORO_ROOT}/lib/common.sh"
source "${KOKORO_ROOT}/lib/reality-asn.sh"

KOKORO_REALITY_SCAN_TIMEOUT="${KOKORO_REALITY_SCAN_TIMEOUT:-8}"

kokoro_reality_blocked() {
    local host="${1,,}"
    [[ "$host" == *apple* ||
        "$host" == *icloud* ||
        "$host" == *microsoft* ||
        "$host" == *.cn ||
        "$host" == *.ru ||
        "$host" == *.ir ]]
}

kokoro_reality_normalize_host() {
    local h="$1"
    h="${h#https://}"
    h="${h#http://}"
    h="${h%%/*}"
    h="${h%%:*}"
    printf '%s\n' "${h,,}"
}

kokoro_reality_cert_covers_host() {
    local host="$1" ip="${2:-$1}" san names name prefix suffix matched=false
    san="$(timeout "${KOKORO_REALITY_SCAN_TIMEOUT}" openssl s_client \
        -connect "$(kokoro_reality_endpoint "$ip")" -servername "$host" </dev/null 2>/dev/null \
        | openssl x509 -noout -ext subjectAltName 2>/dev/null || true)"
    [[ -n "$san" ]] || return 1
    names="$(printf '%s\n' "$san" | tr ',' '\n' | sed -n 's/^[[:space:]]*DNS:\([^[:space:]]*\).*/\1/p')"
    while IFS= read -r name; do
        name="${name,,}"
        if [[ "$name" == "$host" ]]; then
            matched=true
            break
        fi
        if [[ "$name" == '*.'* ]]; then
            suffix="${name#\*.}"
            prefix="${host%"${suffix}"}"
            prefix="${prefix%.}"
            if [[ "$host" == *".${suffix}" && -n "$prefix" && "$prefix" != *.* ]]; then
                matched=true
                break
            fi
        fi
    done <<<"$names"
    [[ "$matched" == "true" ]]
}

kokoro_reality_bad_redirect() {
    local host="$1" ip="${2:-$1}" code loc lh headers
    [[ "$ip" == *:* ]] && ip="[$ip]"
    headers="$(timeout 5 curl --noproxy '*' -sI --max-time 5 --max-redirs 0 \
        --resolve "${host}:443:${ip}" "https://${host}/" 2>/dev/null)" || return 2
    code="$(awk '$1 ~ /^HTTP\// {print $2; exit}' <<<"$headers")"
    loc="$(awk 'tolower($1)=="location:" {print $2; exit}' <<<"$headers" | tr -d '\r')"
    [[ "$code" =~ ^30[1278]$ ]] || return 1
    [[ -n "$loc" ]] || return 1
    lh="$(kokoro_reality_normalize_host "$loc")"
    # REALITY README: apex → www-only redirect is bad
    if [[ "$host" != www.* && "$lh" == "www.${host}" ]]; then
        return 0
    fi
    return 1
}

kokoro_reality_has_ocsp() {
    local host="$1" ip="${2:-$1}"
    timeout "${KOKORO_REALITY_SCAN_TIMEOUT}" openssl s_client \
        -connect "$(kokoro_reality_endpoint "$ip")" -servername "$host" -status </dev/null 2>&1 \
        | grep -q 'OCSP Response Status: successful'
}

kokoro_reality_cdn_headers() {
    local host="$1" ip="${2:-$1}" headers
    [[ "$ip" == *:* ]] && ip="[$ip]"
    headers="$(timeout 5 curl --noproxy '*' -sI --max-time 5 --max-redirs 0 \
        --resolve "${host}:443:${ip}" "https://${host}/" 2>/dev/null)" || return 1
    tr -d '\r' <<<"$headers" | grep -iqE \
        '^(cf-ray|cf-cache-status|x-amz-cf-id|x-amz-cf-pop|x-fastly-request-id|fastly-restarts|x-akamai-[a-z0-9-]+|akamai-grn|cdn-pullzone|x-vercel-id|x-nf-request-id|x-sucuri-id|x-cdn|x-iinfo):|^server:[[:space:]]*(cloudflare|akamaighost|bunnycdn|vercel|netlify|sucuri|gcore|cloudfront)\b|^via:.*cloudfront|^x-cache:.*cloudfront|^x-served-by:[[:space:]]*cache-'
}

kokoro_reality_validate_one() {
    local host="$1"
    local latency=0 score=0 tags="" log ip redirect_status
    local classification="" classify_rc=0 tier=""

    host="$(kokoro_reality_normalize_host "$host")"
    if [[ ! "$host" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}$ ]]; then
        echo -e "FAIL\t0\t0\tinvalid-host\t${host}"
        return
    fi

    if kokoro_reality_blocked "$host"; then
        echo -e "FAIL\t0\t0\tupstream-risk-blocked\t${host}"
        return
    fi

    if classification="$(kokoro_reality_classify_target "$host")"; then
        classify_rc=0
    else
        classify_rc=$?
    fi
    if [[ "$classify_rc" -ne 0 ]]; then
        local reason="${classification%%$'\t'*}"
        printf 'FAIL\t0\t0\t%s\t%s\n' "${reason:-dns-fail}" "$host"
        return
    fi
    tier="${classification%%$'\t'*}"
    ip="${classification#*$'\t'}"

    log="$(mktemp)"
    local t0 t1
    t0="$(( $(date +%s%N) / 1000000 ))"
    if ! timeout "${KOKORO_REALITY_SCAN_TIMEOUT}" openssl s_client \
        -connect "$(kokoro_reality_endpoint "$ip")" -servername "$host" \
        -verify_hostname "$host" -verify_return_error -alpn h2 -tls1_3 \
        </dev/null >"$log" 2>&1; then
        echo -e "FAIL\t0\t0\tconnect-fail\t${host}"
        rm -f "$log"
        return
    fi
    t1="$(( $(date +%s%N) / 1000000 ))"
    latency="$(( t1 - t0 ))"

    if ! grep -qE 'Protocol version: TLSv1.3|^Protocol: TLSv1.3|New, TLSv1.3' "$log"; then
        echo -e "FAIL\t${latency}\t0\tno-tls1.3\t${host}"
        rm -f "$log"
        return
    fi
    if ! grep -q 'ALPN protocol: h2' "$log"; then
        echo -e "FAIL\t${latency}\t0\tno-alpn-h2\t${host}"
        rm -f "$log"
        return
    fi
    rm -f "$log"
    tags="tls1.3,h2,${tier}"
    score=40

    if kokoro_reality_cert_covers_host "$host" "$ip"; then
        tags+=",san-ok"
        score=$(( score + 25 ))
    else
        echo -e "FAIL\t${latency}\t0\tsan-mismatch\t${host}"
        return
    fi

    if kokoro_reality_bad_redirect "$host" "$ip"; then
        echo -e "FAIL\t${latency}\t0\tapex-redirect\t${host}"
        return
    else
        redirect_status=$?
        if [[ "$redirect_status" -ne 1 ]]; then
            printf 'FAIL\t%s\t0\thttps-check-fail\t%s\n' "$latency" "$host"
            return
        fi
    fi
    tags+=",no-bad-redirect"
    score=$(( score + 20 ))

    if [[ "$tier" == "non-cdn" ]] && kokoro_reality_cdn_headers "$host" "$ip"; then
        printf 'FAIL\t%s\t0\tcdn-detected\t%s\n' "$latency" "$host"
        return
    fi

    if kokoro_reality_has_ocsp "$host" "$ip"; then
        tags+=",ocsp"
        score=$(( score + 10 ))
    fi

    if [[ "$latency" -lt 200 ]]; then score=$(( score + 5 ))
    elif [[ "$latency" -lt 500 ]]; then score=$(( score + 3 ))
    elif [[ "$latency" -lt 1000 ]]; then score=$(( score + 1 ))
    fi

    printf 'OK\t%s\t%s\t%s\t%s\t%s\n' "$score" "$latency" "$tags" "$host" "$ip"
}

kokoro_reality_collect_hosts() {
    local seeds="${KOKORO_ROOT}/data/reality-seeds.txt"
    local file_arg="" domain_arg=""
    local -a extra=()

    kokoro_reality_provider_hosts
    if [[ -f "$KOKORO_CONFIG" ]]; then
        jq -r '.inbound.reality.server_names[]? // empty' "$KOKORO_CONFIG"
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --file) file_arg="$2"; shift 2 ;;
            --domains) domain_arg="$2"; shift 2 ;;
            *) extra+=("$1"); shift ;;
        esac
    done

    if [[ -f "$seeds" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ "$line" =~ ^[[:space:]]*# ]] && continue
            [[ -z "${line// }" ]] && continue
            kokoro_reality_normalize_host "$line"
        done <"$seeds"
    fi

    if [[ -n "$file_arg" && -f "$file_arg" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ "$line" =~ ^[[:space:]]*# ]] && continue
            [[ -z "${line// }" ]] && continue
            kokoro_reality_normalize_host "$line"
        done <"$file_arg"
    fi

    if [[ -n "$domain_arg" ]]; then
        local IFS=',' d
        for d in $domain_arg; do
            d="$(echo "$d" | xargs)"
            [[ -n "$d" ]] && kokoro_reality_normalize_host "$d"
        done
    fi

    for line in "${extra[@]}"; do
        [[ -n "$line" ]] && kokoro_reality_normalize_host "$line"
    done
}

kokoro_reality_apply_host() {
    local host="$1" row ip reason tags
    host="$(kokoro_reality_normalize_host "$host")"
    if [[ ! "$host" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}$ ]]; then
        kokoro_warn "invalid REALITY host: ${host}"
        return 1
    fi
    kokoro_reality_network_init || return 1
    row="$(kokoro_reality_validate_one "$host")" || return 1
    if [[ "$row" != OK$'\t'* ]]; then
        reason="$(cut -f4 <<<"$row")"
        case "$reason" in
            self-ip)
                kokoro_warn "REALITY target rejected: ${host} resolves to this VPS's own IP (${KOKORO_REALITY_SERVER_IP}); REALITY dest cannot forward back to itself on :443 (use RAW TLS mode for your own domain, or choose a remote non-CDN domain)"
                ;;
            cdn-asn|cdn-detected)
                kokoro_warn "REALITY target rejected: ${host} is behind a CDN; choose a non-CDN domain"
                ;;
            *)
                kokoro_warn "REALITY target rejected: $row"
                ;;
        esac
        return 1
    fi
    tags="$(cut -f4 <<<"$row")"
    ip="$(cut -f6 <<<"$row")"
    kokoro_ensure_state
    kokoro_cfg_set_str '.inbound.reality.dest' "$(kokoro_reality_endpoint "$ip")"
    kokoro_cfg_set '.inbound.reality.server_names' "[\"${host}\"]"
    if [[ ",${tags}," == *",same-asn,"* ]]; then
        kokoro_log "REALITY target: ${host} (${ip}, same-ASN ${KOKORO_REALITY_SERVER_ASNS})"
    else
        kokoro_log "REALITY target: ${host} (${ip}, non-CDN fallback)"
    fi
}

kokoro_reality_pick_random_close() {
    local sorted_file="$1" count best_lat threshold=0 pool_count idx
    count="$(wc -l <"$sorted_file" | tr -d ' ')"
    [[ "$count" -gt 0 ]] || return 1
    best_lat="$(head -n 1 "$sorted_file" | cut -f3)"
    if [[ "$best_lat" =~ ^[0-9]+$ ]]; then
        local a=$(( best_lat + 80 )) b=$(( best_lat * 2 ))
        threshold=$(( a > b ? a : b ))
    fi
    pool_count="$(awk -F'\t' -v thr="$threshold" 'NR <= 3 && ($3 + 0) <= thr {n++} END {print (n > 0 ? n : 1)}' "$sorted_file")"
    idx=$(( RANDOM % pool_count + 1 ))
    sed -n "${idx}p" "$sorted_file"
}

kokoro_reality_scan_pick() {
    local tmp_ranked="$1" limit="$2" select="$3" tier="${4:-same-asn}"
    local n shown choice row host score tmp_sorted

    n="$(awk -F'\t' '$1 == "OK" {n++} END {print n+0}' "$tmp_ranked")"
    [[ "$n" -gt 0 ]] || return 1
    shown="$n"
    [[ "$shown" -gt "$limit" ]] && shown="$limit"

    tmp_sorted="$(mktemp)"
    grep '^OK' "$tmp_ranked" | sort -t$'\t' -k3,3n -k2,2nr | head -n "$shown" >"$tmp_sorted"

    if [[ "$select" == "true" && -t 0 ]]; then
        echo ""
        printf '%s\n' "#  host                             score latency tags"
        awk -F'\t' '
            { printf " %d  %-32s %5s %5sms %s\n", NR, $5, $2, $3, $4 }
        ' "$tmp_sorted"
        echo ""
        while true; do
            if [[ "$tier" == "non-cdn" ]]; then
                read -r -p "Choice [1-${shown}] (Enter=random close target): " choice
                if [[ -z "$choice" ]]; then
                    row="$(kokoro_reality_pick_random_close "$tmp_sorted")"
                    choice="random"
                    break
                fi
            else
                read -r -p "Choice [1-${shown}] (1=best): " choice
                choice="${choice:-1}"
            fi
            if [[ "$choice" =~ ^[0-9]+$ ]] && [[ "$choice" -ge 1 && "$choice" -le "$shown" ]]; then
                row="$(sed -n "${choice}p" "$tmp_sorted")"
                [[ -n "$row" ]] && break
            fi
            kokoro_warn "enter a number between 1 and ${shown}"
        done
        rm -f "$tmp_sorted"
        host="$(printf '%s' "$row" | awk -F'\t' '{print $5}')"
        score="$(printf '%s' "$row" | awk -F'\t' '{print $2}')"
        kokoro_reality_apply_host "$host" || return 1
        kokoro_log "selected #${choice}: ${host} (score=${score})"
        return 0
    fi

    if [[ "$tier" == "non-cdn" ]]; then
        row="$(kokoro_reality_pick_random_close "$tmp_sorted")"
    else
        row="$(head -n 1 "$tmp_sorted")"
    fi
    rm -f "$tmp_sorted"
    host="$(printf '%s' "$row" | awk -F'\t' '{print $5}')"
    score="$(printf '%s' "$row" | awk -F'\t' '{print $2}')"
    kokoro_reality_apply_host "$host" || return 1
    if [[ "$tier" == "non-cdn" ]]; then
        kokoro_log "selected close non-CDN target: ${host} (score=${score})"
    else
        kokoro_log "best: ${host} (score=${score})"
    fi
    return 0
}

kokoro_reality_scan() {
    local limit=15 apply=false select=false jobs=4
    local -a collect_args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --limit) limit="$2"; shift 2 ;;
            --apply) apply=true; shift ;;
            --select) select=true; shift ;;
            --jobs) jobs="$2"; shift 2 ;;
            --file|--domains) collect_args+=("$1" "$2"); shift 2 ;;
            -h|--help)
                cat <<'EOF'
kokoro-xray reality scan — validate REALITY targets

Checks each hostname (no bulk third-party import):
  Prefers same announcing ASN as this VPS; falls back to closest non-CDN targets.
  Validates TLS 1.3, ALPN h2, cert SAN, and redirects.
Rejects Apple/iCloud/Microsoft names, .cn/.ru/.ir TLDs, CDNs, and this VPS's own IP.
Discovers candidates from the VPS PTR suffixes plus curated and supplied hosts.

Usage:
  kokoro-xray reality scan
  kokoro-xray reality scan --domains www.sky.com,github.com
  kokoro-xray reality scan --file extra-hosts.txt --limit 10
  kokoro-xray reality scan --apply
  kokoro-xray reality scan --select

Options:
  --limit N     Show top N (default 15)
  --jobs N      Parallel probes (default 4)
  --apply       Set best result in config.json
  --select      Interactive menu — pick from ranked results
  --domains     Comma-separated hosts to probe
  --file        Extra hosts file (one per line)
EOF
                return 0
                ;;
            *) collect_args+=("$1"); shift ;;
        esac
    done

    if [[ "$apply" == "true" && "$select" == "true" ]]; then
        kokoro_die "use --apply or --select, not both"
    fi

    kokoro_need_cmd openssl
    kokoro_need_cmd curl
    kokoro_need_cmd getent
    kokoro_need_cmd jq

    [[ "$limit" =~ ^[1-9][0-9]*$ ]] || kokoro_die "invalid --limit: ${limit}"
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]] || kokoro_die "invalid --jobs: ${jobs}"
    (( jobs <= 32 )) || kokoro_die "--jobs must be <= 32"

    local tmp_hosts tmp_out tmp_pool
    tmp_hosts="$(mktemp)"
    tmp_out="$(mktemp)"
    tmp_pool="$(mktemp)"
    export KOKORO_REALITY_ASN_CACHE
    KOKORO_REALITY_ASN_CACHE="$(mktemp -d)"
    if ! kokoro_reality_network_init; then
        rm -rf "$tmp_hosts" "$tmp_out" "$tmp_pool" "$KOKORO_REALITY_ASN_CACHE"
        unset KOKORO_REALITY_ASN_CACHE
        return 1
    fi
    if [[ -n "${KOKORO_REALITY_SERVER_ASNS:-}" ]]; then
        kokoro_log "REALITY network: ${KOKORO_REALITY_SERVER_IP}, ASN ${KOKORO_REALITY_SERVER_ASNS}; preferring same-ASN, fallback to closest non-CDN"
    else
        kokoro_log "REALITY network: ${KOKORO_REALITY_SERVER_IP}, ASN unknown; using closest non-CDN targets"
    fi
    kokoro_reality_collect_hosts "${collect_args[@]}" | sort -u | grep -v '^$' >"$tmp_hosts"

    local count
    count="$(wc -l <"$tmp_hosts" | tr -d ' ')"
    [[ "$count" -gt 0 ]] || kokoro_die "no hosts to scan"

    kokoro_log "scanning ${count} host(s) (REALITY requirement validation)..."

    export KOKORO_ROOT KOKORO_REALITY_SCAN_TIMEOUT
    export KOKORO_REALITY_SERVER_IP KOKORO_REALITY_SERVER_IPS KOKORO_REALITY_SERVER_ASNS

    while IFS= read -r h; do
        while [[ "$(jobs -rp | wc -l)" -ge "$jobs" ]]; do
            sleep 0.1
        done
        bash "${KOKORO_ROOT}/lib/reality-scan.sh" probe "$h" >>"$tmp_out" 2>/dev/null &
    done <"$tmp_hosts"
    wait

    local fail_n same_asn_n non_cdn_n active_tier=""
    fail_n="$(awk -F'\t' '$1 == "FAIL" {n++} END {print n+0}' "$tmp_out")"
    same_asn_n="$(awk -F'\t' '$1 == "OK" && $4 ~ /(^|,)same-asn(,|$)/ {n++} END {print n+0}' "$tmp_out")"
    non_cdn_n="$(awk -F'\t' '$1 == "OK" && $4 ~ /(^|,)non-cdn(,|$)/ {n++} END {print n+0}' "$tmp_out")"

    if [[ "$same_asn_n" -gt 0 ]]; then
        active_tier="same-asn"
        awk -F'\t' '$1 == "OK" && $4 ~ /(^|,)same-asn(,|$)/' "$tmp_out" >"$tmp_pool"
    elif [[ "$non_cdn_n" -gt 0 ]]; then
        active_tier="non-cdn"
        awk -F'\t' '$1 == "OK" && $4 ~ /(^|,)non-cdn(,|$)/' "$tmp_out" >"$tmp_pool"
        kokoro_warn "no verified same-ASN target; falling back to closest verified non-CDN targets"
    else
        echo ""
        echo -e "${YELLOW}sample failures:${NC}"
        grep '^FAIL' "$tmp_out" | head -10 \
            | awk -F'\t' '{printf "  %-32s %s\n", $5, $4}'
        echo ""
        kokoro_log "passed: 0  failed: ${fail_n}"
        kokoro_warn "no verified same-ASN or non-CDN target; supply a remote non-CDN domain with --domains or --file, or use TLS"
        rm -rf "$tmp_hosts" "$tmp_out" "$tmp_pool" "$KOKORO_REALITY_ASN_CACHE"
        unset KOKORO_REALITY_ASN_CACHE
        return 1
    fi

    echo ""
    printf '%s\n' "host                             score latency tags"
    sort -t$'\t' -k3,3n -k2,2nr "$tmp_pool" | head -n "$limit" \
        | awk -F'\t' '{printf "%-32s %5s %5sms %s\n", $5, $2, $3, $4}'

    echo ""
    kokoro_log "same-asn: ${same_asn_n}  non-cdn: ${non_cdn_n}  failed: ${fail_n}"

    if [[ "$apply" == "true" || "$select" == "true" ]]; then
        if kokoro_reality_scan_pick "$tmp_pool" "$limit" "$select" "$active_tier"; then
            kokoro_log "config updated — run: kokoro-xray apply"
        else
            rm -rf "$tmp_hosts" "$tmp_out" "$tmp_pool" "$KOKORO_REALITY_ASN_CACHE"
            unset KOKORO_REALITY_ASN_CACHE
            return 1
        fi
    else
        local best best_host best_score
        best="$(sort -t$'\t' -k3,3n -k2,2nr "$tmp_pool" | head -1)"
        best_host="$(printf '%s' "$best" | awk -F'\t' '{print $5}')"
        best_score="$(printf '%s' "$best" | awk -F'\t' '{print $2}')"
        echo ""
        kokoro_log "best (${active_tier}): ${best_host} (score=${best_score})"
    fi

    rm -rf "$tmp_hosts" "$tmp_out" "$tmp_pool" "$KOKORO_REALITY_ASN_CACHE"
    unset KOKORO_REALITY_ASN_CACHE
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    export KOKORO_ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
    case "${1:-}" in
        probe) kokoro_reality_validate_one "${2:-}" ;;
        *) kokoro_reality_scan "$@" ;;
    esac
fi
