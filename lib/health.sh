#!/usr/bin/env bash
# kokoro-xray — node health status

source "$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/common.sh"
source "${KOKORO_ROOT}/lib/caddy.sh"

# Pure: map (distro id, version, kernel release) -> "safe|safe_abi|cves".
# Floors cover CVE-2026-98432 (MPTCP), CVE-2026-139281 (IPv6 nf_conntrack),
# and CVE-2026-143532 (SO_REUSEPORT bind cache, where released by distro).
kokoro_kernel_cve_floor() { # id ver rel
    local id="${1:-}" ver="${2:-}" rel="${3:-}"
    case "$id:$ver" in
        debian:12)
            if [[ "$rel" == 6.12.* ]]; then
                printf '6.12.121||CVE-2026-98432/CVE-2026-139281/CVE-2026-143532\n'
            else
                printf '6.1.194||CVE-2026-98432/CVE-2026-139281/CVE-2026-143532\n'
            fi
            ;;
        debian:13)
            printf '6.12.121||CVE-2026-98432/CVE-2026-139281/CVE-2026-143532\n'
            ;;
        ubuntu:22.04)
            printf '5.15.0|217|CVE-2026-98432/CVE-2026-139281\n'
            ;;
        ubuntu:24.04)
            printf '6.8.0|163|CVE-2026-98432/CVE-2026-139281\n'
            ;;
        ubuntu:26.04)
            printf '7.0.0|56|CVE-2026-98432/CVE-2026-139281\n'
            ;;
        ubuntu:26.10)
            printf '7.3.0|23|CVE-2026-98432/CVE-2026-139281\n'
            ;;
        *) return 1 ;;
    esac
}

# Pure: evaluate (id, ver, rel) -> "ok" | "skip" | "warn|<rel>|<floor>|<cves>".
kokoro_kernel_cve_eval() { # id ver rel
    local id="${1:-}" ver="${2:-}" rel="${3:-}"
    local floor_line safe safe_abi cves base abi fixed=false norm_rel

    floor_line="$(kokoro_kernel_cve_floor "$id" "$ver" "$rel")" || {
        printf 'skip\n'
        return 0
    }
    IFS='|' read -r safe safe_abi cves <<<"$floor_line"

    if [[ "$id" == "ubuntu" && "$rel" == *-* ]]; then
        base="${rel%%-*}"
        abi="${rel#*-}"
        abi="${abi%%[!0-9]*}"
        if [[ "$base" == "$safe" && "$abi" =~ ^[0-9]+$ && "$abi" -ge "$safe_abi" ]]; then
            fixed=true
        elif [[ "$base" != "$safe" ]] &&
             [[ "$base" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
             kokoro_version_ge "$base" "$safe"; then
            fixed=true
        fi
        norm_rel="$rel"
    else
        norm_rel="${rel%%-*}"
        norm_rel="${norm_rel%%+*}"
        kokoro_version_ge "$norm_rel" "$safe" && fixed=true
    fi

    if [[ "$fixed" == "true" ]]; then
        printf 'ok\n'
    else
        printf 'warn|%s|%s|%s\n' "$norm_rel" "${safe}${safe_abi:+-$safe_abi}" "$cves"
    fi
}

kokoro_health_kernel_cve() {
    local id="${KOKORO_OS_ID:-}" ver="${KOKORO_OS_VER:-}"
    local rel result status disp_rel floor cves mptcp migrate
    if [[ -z "$id" ]]; then
        if [[ -f /etc/os-release ]]; then
            # shellcheck disable=SC1091
            . /etc/os-release
            id="${ID:-}"
            ver="${VERSION_ID:-}"
        fi
    fi
    rel="$(uname -r)"
    result="$(kokoro_kernel_cve_eval "$id" "$ver" "$rel")"
    IFS='|' read -r status disp_rel floor cves <<<"$result"
    [[ "$status" == "warn" ]] || return 0

    mptcp="$(sysctl -n net.mptcp.enabled 2>/dev/null || echo unknown)"
    migrate="$(sysctl -n net.ipv4.tcp_migrate_req 2>/dev/null || echo unknown)"
    echo "kernel:   ${disp_rel} is below the ${cves} fix ${floor} (mptcp=${mptcp}, migrate_req=${migrate})"
}

kokoro_health() {
    local role
    role="$(kokoro_cfg '.role')"

    echo "role:     $(kokoro_cfg '.role')"
    echo "mode:     $(kokoro_cfg '.inbound.mode')"
    echo "transport: $(kokoro_cfg '.inbound.transport // "xhttp"')"
    echo "xray:     $(systemctl is-active xray 2>/dev/null || echo unknown)"

    if [[ -f "${KOKORO_ROOT}/lib/network-tune.sh" ]]; then
        # shellcheck source=lib/network-tune.sh
        source "${KOKORO_ROOT}/lib/network-tune.sh"
        kokoro_network_tune_check >/dev/null 2>&1 \
            && echo "network:  TFO+BBR+throughput ok" \
            || echo "network:  tuning suboptimal (run: kokoro-xray tune)"
    fi

    kokoro_health_kernel_cve

    if [[ "$role" == "edge" ]]; then
        local mode
        mode="$(kokoro_cfg '.inbound.mode')"
        echo "vless enc: $(kokoro_cfg '.inbound.vless_encryption.enabled // false')"
        echo "hysteria:  $(kokoro_cfg '.inbound.hysteria.enabled // false')"
        if [[ "$(kokoro_cfg '.inbound.reverse.enabled // false')" == "true" ]]; then
            echo "reverse:   enabled (port $(kokoro_cfg '.inbound.reverse.port')/tcp+udp)"
        else
            echo "reverse:   false"
        fi
        if [[ "$(kokoro_cfg '.inbound.xdrive.enabled // false')" == "true" ]]; then
            echo "xdrive:    enabled ($(kokoro_cfg '.inbound.xdrive.service'))"
        else
            echo "xdrive:    false"
        fi
        if kokoro_raw_tls_enabled; then
            echo "fallback: $(systemctl is-active kokoro-fallback.service 2>/dev/null || echo unknown)"
            echo "raw TLS:  TLS + Vision; VLESS payload encryption off (fallback requirement)"
        fi
        if [[ "$(kokoro_cfg '.inbound.hysteria.enabled // false')" == "true" ]]; then
            local hy_up hy_down hy_congestion hy_up_label hy_down_label
            hy_up="$(kokoro_cfg '.inbound.hysteria.up_mbps // 0')"
            hy_down="$(kokoro_cfg '.inbound.hysteria.down_mbps // 0')"
            hy_congestion="$(kokoro_cfg '.inbound.hysteria.congestion // "bbr"')"
            echo "hy2 domain: $(kokoro_cfg '.inbound.hysteria.domain')"
            echo "hy2 ports:  $(kokoro_cfg '.inbound.hysteria.ports')/udp"
            if (( hy_up > 0 || hy_down > 0 )); then
                [[ "$hy_congestion" == "bbr" ]] && hy_congestion="brutal"
                hy_up_label="auto"
                hy_down_label="auto"
                (( hy_up > 0 )) && hy_up_label="${hy_up}Mbps"
                (( hy_down > 0 )) && hy_down_label="${hy_down}Mbps"
                echo "hy2 speed:  up=${hy_up_label} down=${hy_down_label} (${hy_congestion})"
            else
                echo "hy2 speed:  auto (${hy_congestion})"
            fi
        fi
        if kokoro_caddy_required; then
            echo "caddy:    $(systemctl is-active caddy 2>/dev/null || echo unknown)"
        fi
        if [[ "$mode" == "tls" && "$(kokoro_cfg '.inbound.transport // "xhttp"')" == xhttp ]]; then
            echo
            echo -e "${YELLOW}${BOLD}TLS mode client note${NC}"
            echo -e "${RED}Please use HApp or another client that supports JSON copy-paste input.${NC}"
            echo "Generate the full client JSON with: kokoro-xray link --json tls"
        fi
        if [[ "$(kokoro_cfg '.multinode.enabled')" == "true" ]]; then
            local ip port
            ip="$(kokoro_cfg '.multinode.exit_ip')"
            port="$(kokoro_cfg '.multinode.exit_port')"
            if command -v nc >/dev/null 2>&1; then
                nc -zvu -w 2 "$ip" "$port" 2>/dev/null && echo "exit wg:  udp ${ip}:${port} reachable" \
                    || echo "exit wg:  udp ${ip}:${port} NOT reachable"
            else
                echo "exit wg:  check UDP ${ip}:${port} manually"
            fi
        fi
    fi

    if [[ "$role" == "exit" ]]; then
        echo "wg port:  $(kokoro_cfg '.multinode.exit_port')/udp"
        if [[ "$(kokoro_cfg '.tor.enabled')" == "true" ]]; then
            echo "tor:      $(systemctl is-active tor 2>/dev/null || echo unknown)"
        fi
    fi
}
