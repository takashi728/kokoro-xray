#!/usr/bin/env bash
# kokoro-xray — main entrypoint

set -euo pipefail

SCRIPT_PATH="$(readlink -f "$0")"
export KOKORO_ROOT="$(cd -P -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
source "${KOKORO_ROOT}/lib/common.sh"

kokoro_ensure_state
kokoro_load_i18n

menu() {
    echo -e "${CYAN}${BOLD}kokoro-xray${NC} $(kokoro_t menu_subtitle)"
    echo ""
    echo "  1) $(kokoro_t menu_edge)"
    echo "  2) $(kokoro_t menu_exit)"
    echo "  3) $(kokoro_t menu_link)"
    echo "  4) $(kokoro_t menu_apply)"
    echo "  5) $(kokoro_t menu_pair)"
    echo "  6) $(kokoro_t menu_tor_on)"
    echo "  7) $(kokoro_t menu_tor_off)"
    echo "  8) $(kokoro_t menu_status)"
    echo "  9) $(kokoro_t menu_validate)"
    echo " 10) $(kokoro_t menu_reality_scan)"
    echo " 11) $(kokoro_t menu_tune)"
    echo " 12) $(kokoro_t menu_outbound_proxy)"
    echo "  q) $(kokoro_t menu_quit)"
    echo ""
}

kokoro_resolve_latest_commit() {
    local repo_url="${KOKORO_REPO_URL:-https://github.com/takashi728/kokoro-xray}"
    local ref="${1:-refs/heads/main}" sha=""
    sha="$(git ls-remote --exit-code --refs "$repo_url" "$ref" 2>/dev/null | awk 'NR == 1 {print $1}')" || return 1
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || return 1
    printf '%s\n' "$sha"
}

kokoro_dispatch() {
    local cmd="${1:-}"
    shift || true
    case "$cmd" in
        edge)    bash "${KOKORO_ROOT}/roles/edge.sh" "$@" ;;
        exit)    bash "${KOKORO_ROOT}/roles/exit.sh" "$@" ;;
        link)    bash "${KOKORO_ROOT}/roles/client.sh" "$@" || exit $? ;;
        firewall)
            source "${KOKORO_ROOT}/lib/firewall.sh"
            kokoro_firewall_cli "$@"
            ;;
        apply)   source "${KOKORO_ROOT}/lib/apply.sh"; kokoro_apply ;;
        xhttp-split)
            kokoro_need_root
            local usage="usage: kokoro-xray xhttp-split on|off|domain NAME"
            case "${1:-}" in
                on)
                    [[ $# == 1 ]] || kokoro_die "$usage"
                    kokoro_xhttp_split_check
                    kokoro_cfg_set '.inbound.xhttp_split' 'true'
                    kokoro_warn "re-export existing REALITY client JSON after applying"
                    ;;
                off)
                    [[ $# == 1 ]] || kokoro_die "$usage"
                    kokoro_cfg_set '.inbound.xhttp_split' 'false'
                    ;;
                domain)
                    [[ $# == 2 ]] || kokoro_die "$usage"
                    local domain="${2,,}"
                    [[ -z "$domain" ]] || kokoro_xhttp_split_domain_check "$domain"
                    kokoro_cfg_set_str '.inbound.tls.split_domain' "$domain"
                    ;;
                *) kokoro_die "$usage" ;;
            esac
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        outbound-proxy)
            source "${KOKORO_ROOT}/lib/onboard.sh"
            kokoro_manage_outbound_proxy "$@" || exit $?
            ;;
        pair)    bash "${KOKORO_ROOT}/roles/pair.sh" ;;
        status)  source "${KOKORO_ROOT}/lib/health.sh"; kokoro_health ;;
        validate) bash "${KOKORO_ROOT}/lib/validate.sh" ;;
        tor)
            case "${1:-}" in
                on)  source "${KOKORO_ROOT}/lib/tor.sh"; kokoro_tor_enable ;;
                off) source "${KOKORO_ROOT}/lib/tor.sh"; kokoro_tor_disable ;;
                *) kokoro_die "usage: kokoro-xray tor on|off" ;;
            esac ;;
        geodata)
            source "${KOKORO_ROOT}/lib/geodata.sh"
            kokoro_need_root
            kokoro_geodata_update
            ;;
        vless-encryption)
            source "${KOKORO_ROOT}/lib/vless-encryption.sh"
            case "${1:-}" in
                on) kokoro_vless_encryption_enable ;;
                off) kokoro_vless_encryption_disable ;;
                status) kokoro_vless_encryption_status ;;
                *) kokoro_die "usage: kokoro-xray vless-encryption on|off|status" ;;
            esac
            ;;
        hysteria)
            kokoro_hysteria_speed_cli "$@"
            ;;
        reverse)
            source "${KOKORO_ROOT}/lib/reverse.sh"
            kokoro_reverse_cli "$@"
            ;;
        xdrive)
            source "${KOKORO_ROOT}/lib/xdrive.sh"
            kokoro_xdrive_cli "$@"
            ;;
        reality)
            case "${1:-}" in
                scan) shift; exec bash "${KOKORO_ROOT}/roles/reality-scan.sh" "$@" ;;
                *) kokoro_die "usage: kokoro-xray reality scan [--apply|--select]" ;;
            esac ;;
        tune)
            source "${KOKORO_ROOT}/lib/network-tune.sh"
            kokoro_network_tune "$@"
            ;;
        update)
            kokoro_need_root
            local usage="usage: kokoro-xray update [--commit COMMIT] [--force]"
            local target_commit="" force=false installed_commit=""
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --commit)
                        [[ "${2:-}" =~ ^[0-9a-f]{40}$ ]] || kokoro_die "$usage"
                        target_commit="$2"
                        shift 2
                        ;;
                    --force)
                        force=true
                        shift
                        ;;
                    *)
                        kokoro_die "$usage"
                        ;;
                esac
            done
            if [[ -f "${KOKORO_HOME}/installed-commit" ]]; then
                installed_commit="$(tr -d '[:space:]' <"${KOKORO_HOME}/installed-commit")"
            fi
            if [[ -z "$target_commit" ]]; then
                target_commit="$(kokoro_resolve_latest_commit)" ||
                    kokoro_die "failed to resolve latest commit on main"
            fi
            if [[ "$force" != "true" && -n "$installed_commit" && "$installed_commit" == "$target_commit" ]]; then
                kokoro_log "already at latest commit ${target_commit}"
                return 0
            fi
            bash "${KOKORO_ROOT}/install.sh" --remote --no-run --commit "$target_commit" || exit $?
            kokoro_log "updated to ${target_commit}; run: sudo kokoro-xray apply"
            ;;
        reinstall)
            kokoro_need_root
            local installed_commit=""
            if [[ -f "${KOKORO_HOME}/installed-commit" ]]; then
                installed_commit="$(tr -d '[:space:]' <"${KOKORO_HOME}/installed-commit")"
            fi
            [[ "$installed_commit" =~ ^[0-9a-f]{40}$ ]] ||
                kokoro_die "installed commit is missing; run the reviewed bootstrap installer"
            bash "${KOKORO_ROOT}/install.sh" --clean-install --commit "$installed_commit" "$@"
            ;;
        *)
            return 1
            ;;
    esac
}

if kokoro_dispatch "${1:-}" "${@:2}"; then
    exit 0
fi

if [[ ! -t 0 ]]; then
    menu
    exit 0
fi

while true; do
    menu
    read -r -p "$(kokoro_t menu_choice): " choice
    case "$choice" in
        1) bash "${KOKORO_ROOT}/roles/edge.sh" --keep-secrets --apply-edge ;;
        2) bash "${KOKORO_ROOT}/roles/exit.sh" --keep-secrets ;;
        3) bash "${KOKORO_ROOT}/roles/client.sh" --qr ;;
        4) source "${KOKORO_ROOT}/lib/apply.sh"; kokoro_apply ;;
        5) bash "${KOKORO_ROOT}/roles/pair.sh" ;;
        6)
            if [[ "$(kokoro_cfg '.role')" != "exit" ]]; then
                kokoro_warn "Tor is exit-only — install exit, pair, then enable Tor there"
            else
                source "${KOKORO_ROOT}/lib/tor.sh"; kokoro_tor_enable
            fi
            ;;
        7)
            if [[ "$(kokoro_cfg '.role')" != "exit" ]]; then
                kokoro_warn "Tor is exit-only"
            else
                source "${KOKORO_ROOT}/lib/tor.sh"; kokoro_tor_disable
            fi
            ;;
        8) source "${KOKORO_ROOT}/lib/health.sh"; kokoro_health ;;
        9) bash "${KOKORO_ROOT}/lib/validate.sh" ;;
        10) bash "${KOKORO_ROOT}/roles/reality-scan.sh" --limit 10 ;;
        11) source "${KOKORO_ROOT}/lib/network-tune.sh"; kokoro_need_root; kokoro_network_tune ;;
        12) bash "$SCRIPT_PATH" outbound-proxy || true ;;
        q|Q) exit 0 ;;
        *) kokoro_warn "$(kokoro_t invalid_choice)" ;;
    esac
    echo ""
done
