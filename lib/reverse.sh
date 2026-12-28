#!/usr/bin/env bash
# kokoro-xray — VLESS Reverse management

[[ -n "${KOKORO_REVERSE_LOADED:-}" ]] && return 0
KOKORO_REVERSE_LOADED=1

: "${KOKORO_ROOT:=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
source "${KOKORO_ROOT}/lib/common.sh"
source "${KOKORO_ROOT}/lib/keys.sh"
source "${KOKORO_ROOT}/lib/firewall.sh"

kokoro_reverse_valid_port() {
    local p="${1:-}"
    [[ "$p" =~ ^[1-9][0-9]{3,4}$ ]] && (( 10#$p >= 1024 && 10#$p <= 65535 ))
}

kokoro_reverse_port_in_range() {
    local p="$1" spec="$2" start end
    spec="${spec#"${spec%%[![:space:]]*}"}"
    spec="${spec%"${spec##*[![:space:]]}"}"
    [[ -n "$spec" ]] || return 1
    if [[ "$spec" == *-* ]]; then
        start="${spec%%-*}"
        end="${spec#*-}"
    elif [[ "$spec" == *:* ]]; then
        start="${spec%%:*}"
        end="${spec#*:}"
    else
        start="$spec"
        end="$spec"
    fi
    [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
    (( 10#$p >= 10#$start && 10#$p <= 10#$end ))
}

kokoro_reverse_port_check() {
    local port="${1:-}" ssh_port exit_port hy_ports item
    kokoro_reverse_valid_port "$port" ||
        kokoro_die "invalid reverse port: $port (must be 1024..65535)"

    case "$port" in
        80|443|8080|8081|8443|8444|8445|9050)
            kokoro_die "reverse port $port conflicts with a reserved kokoro-xray port"
            ;;
    esac

    ssh_port="$(kokoro_firewall_ssh_port)"
    if (( 10#$port == 10#$ssh_port )); then
        kokoro_die "reverse port $port conflicts with SSH port $ssh_port"
    fi

    if [[ "$(kokoro_cfg '.multinode.enabled // false')" == "true" ]]; then
        exit_port="$(kokoro_cfg '.multinode.exit_port // 0')"
        if [[ "$exit_port" =~ ^[0-9]+$ ]] && (( 10#$port == 10#$exit_port )); then
            kokoro_die "reverse port $port conflicts with multinode.exit_port $exit_port"
        fi
    fi

    if [[ "$(kokoro_cfg '.inbound.hysteria.enabled // false')" == "true" ]]; then
        hy_ports="$(kokoro_cfg '.inbound.hysteria.ports // ""')"
        while IFS= read -r item; do
            if kokoro_reverse_port_in_range "$port" "$item"; then
                kokoro_die "reverse port $port conflicts with Hysteria2 port range ($hy_ports)"
            fi
        done <<<"${hy_ports//,/$'\n'}"
    fi
}

kokoro_reverse_cli() {
    local usage="usage: kokoro-xray reverse on [PORT] | off | port PORT | rotate | status"
    local sub="${1:-}" port="" main_uuid="" cur_rev="" new_rev="" i enabled rev_uuid

    case "$sub" in
        on)
            kokoro_need_root
            [[ $# -le 2 ]] || kokoro_die "$usage"
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "VLESS reverse is edge-only"
            if [[ $# -eq 2 ]]; then
                port="$2"
            else
                port="$(kokoro_cfg '.inbound.reverse.port // 51413')"
            fi
            kokoro_reverse_port_check "$port"
            kokoro_cfg_set '.inbound.reverse.enabled' 'true'
            kokoro_cfg_set '.inbound.reverse.port' "$((10#$port))"
            kokoro_ensure_reverse_uuid
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        off)
            kokoro_need_root
            [[ $# -eq 1 ]] || kokoro_die "$usage"
            kokoro_cfg_set '.inbound.reverse.enabled' 'false'
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        port)
            kokoro_need_root
            [[ $# -eq 2 ]] || kokoro_die "$usage"
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "VLESS reverse is edge-only"
            port="$2"
            kokoro_reverse_port_check "$port"
            kokoro_cfg_set '.inbound.reverse.port' "$((10#$port))"
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        rotate)
            kokoro_need_root
            [[ $# -eq 1 ]] || kokoro_die "$usage"
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "VLESS reverse is edge-only"
            main_uuid="$(kokoro_sec '.inbound.uuid')"
            cur_rev="$(kokoro_sec '.inbound.reverse_uuid')"
            new_rev=""
            for (( i = 0; i < 5; i++ )); do
                new_rev="$(kokoro_gen_uuid)"
                [[ -n "$new_rev" && "$new_rev" != "$main_uuid" && "$new_rev" != "$cur_rev" ]] && break
                new_rev=""
            done
            [[ -n "$new_rev" ]] || kokoro_die "failed to generate distinct reverse_uuid"
            kokoro_sec_set_str '.inbound.reverse_uuid' "$new_rev"
            kokoro_warn "re-export existing --reverse client JSON after applying"
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        status)
            [[ $# -eq 1 ]] || kokoro_die "$usage"
            enabled="$(kokoro_cfg '.inbound.reverse.enabled // false')"
            port="$(kokoro_cfg '.inbound.reverse.port // 51413')"
            rev_uuid="$(kokoro_sec '.inbound.reverse_uuid')"
            if [[ "$enabled" == "true" ]]; then
                echo "reverse: enabled"
            else
                echo "reverse: disabled"
            fi
            echo "port: ${port}/tcp+udp"
            if [[ -n "$rev_uuid" && "$rev_uuid" != "null" ]]; then
                echo "reverse_uuid: configured"
            else
                echo "reverse_uuid: missing"
            fi
            ;;
        -h|--help)
            cat <<'EOF'
kokoro-xray reverse — VLESS Reverse inbound forwarding

Usage:
  kokoro-xray reverse on [PORT]
  kokoro-xray reverse off
  kokoro-xray reverse port PORT
  kokoro-xray reverse rotate
  kokoro-xray reverse status
EOF
            ;;
        *)
            kokoro_die "$usage"
            ;;
    esac
}
