#!/usr/bin/env bash
# kokoro-xray — shared constants and helpers

[[ -n "${KOKORO_COMMON_LOADED:-}" ]] && return 0
KOKORO_COMMON_LOADED=1

PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin:~/bin
export PATH

readonly GREEN='\033[32m'
readonly YELLOW='\033[33m'
readonly RED='\033[31m'
readonly CYAN='\033[36m'
readonly BOLD='\033[1m'
readonly NC='\033[0m'

readonly KOKORO_HOME="${HOME}/.kokoro-xray"
readonly KOKORO_CONFIG="${KOKORO_HOME}/config.json"
readonly KOKORO_SECRETS="${KOKORO_HOME}/secrets.json"
readonly KOKORO_LAST_GOOD="${KOKORO_HOME}/last-good"

readonly KOKORO_CANONICAL_XRAY_BIN="/usr/local/bin/xray"
readonly KOKORO_CANONICAL_XRAY_CONFIG="/usr/local/etc/xray/config.json"
readonly KOKORO_CANONICAL_CADDY_BIN="/usr/local/bin/caddy"
readonly KOKORO_CANONICAL_CADDYFILE="/etc/caddy/Caddyfile"
readonly KOKORO_CANONICAL_GEO_DIR="/usr/local/share/xray"
readonly KOKORO_CANONICAL_HYSTERIA_CERT_ROOT="/var/lib/kokoro-caddy/certificates"

# Set by kokoro-xray.sh entrypoint; fallback for direct lib sourcing
: "${KOKORO_ROOT:=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
export KOKORO_ROOT

source "${KOKORO_ROOT}/lib/state.sh"

kokoro_service_user() {
    local account="$1"
    printf 'u %s - "kokoro-xray service" /nonexistent\n' "$account" |
        systemd-sysusers - || kokoro_die "cannot provision $account"
    [[ "$(id -u "$account")" =~ ^[1-9][0-9]*$ ]] || kokoro_die "invalid $account uid"
}

kokoro_service_validate() {
    local account="$1" config="$2"
    shift 2
    if (( EUID == 0 )); then
        runuser -u "$account" -- "$@" <"$config"
    else
        "$@" <"$config"
    fi
}

kokoro_path_is_systemd_safe() { # path
    local path="$1"
    [[ -n "$path" && "$path" != "null" ]] || return 1
    [[ "${#path}" -le 4096 ]] || return 1
    [[ "$path" == /* ]] || return 1
    [[ "$path" != *$'\n'* && "$path" != *$'\r'* && "$path" != *$'\t'* ]] || return 1
    [[ "$path" != *" "* && "$path" != *'"'* && "$path" != *"'"* ]] || return 1
    [[ "$path" != *'\'* && "$path" != *'%'* ]] || return 1
    [[ "$path" =~ ^/[A-Za-z0-9._/+@:-]+$ ]]
}

kokoro_require_safe_path() { # label path
    local label="$1" path="$2" canonical
    kokoro_path_is_systemd_safe "$path" ||
        kokoro_die "unsafe ${label} path: ${path}"
    canonical="$(realpath -m -- "$path")" ||
        kokoro_die "cannot canonicalize ${label} path: ${path}"
    [[ "$canonical" == "$path" ]] ||
        kokoro_die "non-canonical ${label} path: ${path}"
}

kokoro_path_test_allowed() { # path
    local root="${KOKORO_TEST_PATH_ROOT:-}" canonical
    [[ "${EUID}" -ne 0 && -n "$root" && "$root" == /* ]] || return 1
    canonical="$(realpath -m -- "$root")" || return 1
    [[ "$1" == "${canonical}/"* ]]
}

kokoro_require_service_path() { # config-key label canonical
    local key="$1" label="$2" canonical="$3" value
    value="$(kokoro_cfg "$key")"
    kokoro_require_safe_path "$key" "$value"
    if [[ "${EUID}" -ne 0 ]] && kokoro_path_test_allowed "$value"; then
        return 0
    fi
    [[ "$value" == "$canonical" ]] ||
        kokoro_die "${key} must be the canonical ${label}: ${canonical}"
}

kokoro_hysteria_cert_root() {
    if [[ "${EUID}" -ne 0 && "${KOKORO_TEST_HYSTERIA_CERT_ROOT:-}" == /* ]]; then
        printf '%s\n' "$KOKORO_TEST_HYSTERIA_CERT_ROOT"
    else
        printf '%s\n' "$KOKORO_CANONICAL_HYSTERIA_CERT_ROOT"
    fi
}

kokoro_require_hysteria_file() { # config-key suffix; shared by HY2 and RAW TLS
    local key="$1" suffix="$2" path root canonical uid mode test_root=""
    local root_uid root_mode
    if [[ "${EUID}" -ne 0 ]]; then
        test_root="${KOKORO_TEST_HYSTERIA_CERT_ROOT:-}"
    fi
    path="$(kokoro_cfg "$key")"
    kokoro_require_safe_path "$key" "$path"
    [[ -f "$path" && ! -L "$path" ]] ||
        kokoro_die "missing regular ${key} file: ${path}"
    canonical="$(realpath -e -- "$path")" ||
        kokoro_die "cannot resolve ${key}: ${path}"
    if [[ -n "$test_root" ]]; then
        root="$(realpath -m -- "$test_root")"
    else
        root="$(kokoro_hysteria_cert_root)"
    fi
    [[ "$canonical" == "${root}/"* && "$canonical" != "$root" ]] ||
        kokoro_die "${key} must stay inside ${root}: ${path}"
    [[ "$canonical" == *"${suffix}" ]] ||
        kokoro_die "${key} must end with ${suffix}: ${path}"

    if [[ -z "$test_root" ]]; then
        [[ -d "$root" && ! -L "$root" ]] ||
            kokoro_die "managed certificate root is not a directory: ${root}"
        root_uid="$(stat -c '%u' "$root")"
        root_mode="$(stat -c '%a' "$root")"
        local caddy_uid
        caddy_uid="$(id -u kokoro-caddy 2>/dev/null || true)"
        [[ "$root_uid" == 0 || "$root_uid" == "$caddy_uid" ]] ||
            kokoro_die "unexpected owner of managed certificate root"
        (( (8#${root_mode} & 8#022) == 0 )) ||
            kokoro_die "managed certificate root must not be group/world writable: ${root}"
        uid="$(stat -c '%u' "$canonical")"
        mode="$(stat -c '%a' "$canonical")"
        [[ "$uid" == 0 || "$uid" == "$caddy_uid" ]] || kokoro_die "unexpected ${key} owner"
        (( (8#${mode} & 8#022) == 0 )) ||
            kokoro_die "${key} must not be group/world writable: ${path}"
    fi
}

kokoro_validate_service_paths() {
    kokoro_require_service_path '.paths.xray_bin' 'Xray executable' "$KOKORO_CANONICAL_XRAY_BIN"
    kokoro_require_service_path '.paths.xray_config' 'Xray config' "$KOKORO_CANONICAL_XRAY_CONFIG"
    kokoro_require_service_path '.paths.caddy_bin' 'Caddy executable' "$KOKORO_CANONICAL_CADDY_BIN"
    kokoro_require_service_path '.paths.caddyfile' 'Caddy config' "$KOKORO_CANONICAL_CADDYFILE"
    kokoro_require_service_path '.paths.geo_dir' 'geodata directory' "$KOKORO_CANONICAL_GEO_DIR"
}

kokoro_systemd_unit_dir() {
    if [[ "${EUID}" -ne 0 && -n "${KOKORO_TEST_SYSTEMD_UNIT_DIR:-}" ]]; then
        printf '%s\n' "$KOKORO_TEST_SYSTEMD_UNIT_DIR"
    else
        printf '/etc/systemd/system\n'
    fi
}

kokoro_verify_systemd_unit() { # file
    command -v systemd-analyze >/dev/null 2>&1 ||
        kokoro_die "systemd-analyze is required to verify service units"
    local output
    if output="$(systemd-analyze verify "$1" 2>&1)"; then
        return 0
    fi
    # Unprivileged containerized verify can fail after parsing because it
    # cannot create its user-lookup socket. Treat only that known host failure
    # as non-fatal; any unit diagnostic still fails closed.
    if [[ "$output" != *"SO_PASSRIGHTS"* && "$output" != *"SO_PASSCRED"* ]]; then
        printf '%s\n' "$output" >&2
        return 1
    fi
    if grep -Ev 'SO_PASSRIGHTS|SO_PASSCRED' <<<"$output" | grep -q .; then
        printf '%s\n' "$output" >&2
        return 1
    fi
    return 0
}

kokoro_install_systemd_unit() { # name content
    local name="$1" content="$2" unit_dir tmp
    [[ "$name" =~ ^[A-Za-z0-9_.@-]+\.(service|path)$ ]] ||
        kokoro_die "invalid systemd unit name: ${name}"
    unit_dir="$(kokoro_systemd_unit_dir)"
    install -d -m 755 "$unit_dir"
    tmp="$(mktemp -d)"
    printf '%s\n' "$content" >"${tmp}/${name}"
    if ! kokoro_verify_systemd_unit "${tmp}/${name}"; then
        rm -rf "$tmp"
        kokoro_die "generated systemd unit failed verification: ${name}"
    fi
    install -m 644 "${tmp}/${name}" "${unit_dir}/${name}" ||
        { rm -rf -- "$tmp"; kokoro_die "cannot install ${name}"; }
    rm -rf "$tmp"
}

kokoro_ensure_state() {
    install -d -m 700 "${KOKORO_HOME}"
    install -d -m 700 "${KOKORO_LAST_GOOD}"
    if [[ -f "${KOKORO_CONFIG}" ]] && { [[ ! -s "${KOKORO_CONFIG}" ]] || ! jq -e type "${KOKORO_CONFIG}" >/dev/null 2>&1; }; then
        mv "${KOKORO_CONFIG}" "${KOKORO_CONFIG}.broken.$(date +%s)"
    fi
    if [[ ! -f "${KOKORO_CONFIG}" ]]; then
        cp "${KOKORO_ROOT}/config.defaults.json" "${KOKORO_CONFIG}"
        chmod 644 "${KOKORO_CONFIG}"
    fi
    if [[ -f "${KOKORO_SECRETS}" ]] && { [[ ! -s "${KOKORO_SECRETS}" ]] || ! jq -e type "${KOKORO_SECRETS}" >/dev/null 2>&1; }; then
        mv "${KOKORO_SECRETS}" "${KOKORO_SECRETS}.broken.$(date +%s)"
    fi
    if [[ ! -f "${KOKORO_SECRETS}" ]]; then
        cp "${KOKORO_ROOT}/secrets.defaults.json" "${KOKORO_SECRETS}"
        chmod 600 "${KOKORO_SECRETS}"
    fi
    if [[ -f "${KOKORO_ROOT}/lib/migrate.sh" ]]; then
        # shellcheck source=lib/migrate.sh
        source "${KOKORO_ROOT}/lib/migrate.sh"
        kokoro_migrate 2>/dev/null || true
    fi
    kokoro_state_refresh
}

kokoro_ensure_config() { kokoro_ensure_state; }

kokoro_check_secret_perms() {
    local perms
    perms="$(stat -c '%a' "${KOKORO_SECRETS}" 2>/dev/null || echo '')"
    if [[ "$perms" != "600" && "$perms" != "400" ]]; then
        kokoro_warn "secrets.json should be mode 600 (got ${perms:-unknown})"
        chmod 600 "${KOKORO_SECRETS}" 2>/dev/null || true
    fi
}

kokoro_log() { echo -e "${GREEN}[kokoro]${NC} $*"; }
kokoro_warn() { echo -e "${YELLOW}[warn]${NC} $*" >&2; }
kokoro_die() { echo -e "${RED}[error]${NC} $*" >&2; exit 1; }

kokoro_need_root() {
    [[ "${EUID}" -eq 0 ]] || kokoro_die "run as root"
}

kokoro_need_cmd() {
    command -v "$1" >/dev/null 2>&1 || kokoro_die "missing command: $1"
}

kokoro_raw_tls_enabled() {
    [[ "$(kokoro_cfg '.role')" == edge && "$(kokoro_cfg '.inbound.transport // "xhttp"')" == raw &&
       "$(kokoro_cfg '.inbound.mode')" =~ ^(tls|both)$ ]]
}

kokoro_xhttp_split_check() {
    jq -e '
        . as $cfg | (.inbound.tls.cdn_domain // "" | ascii_downcase) as $cdn
        | [.inbound.reality.server_names[] | ascii_downcase] as $snis
        | .role == "edge" and .inbound.transport == "xhttp"
          and .inbound.mode == "both" and .caddy.use_l4 == true
          and ($cdn | test("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,63}$"))
          and ($snis | length > 0 and index($cdn) == null)
          and ($snis | index(($cfg.inbound.tls.split_domain // "") | ascii_downcase) == null)
          and (if .inbound.hysteria.enabled then
              $snis | index(($cfg.inbound.hysteria.domain // "") | ascii_downcase) == null
            else true end)
    ' "${KOKORO_CONFIG}" >/dev/null ||
        kokoro_die "XHTTP split requires an XHTTP edge in both mode, Caddy L4, and TLS/HY2 domains distinct from the REALITY SNI"
}

kokoro_xhttp_split_domain_check() {
    local domain="${1,,}"
    [[ "$domain" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}$ ]] &&
        jq -e --arg domain "$domain" '
            .role == "edge" and .inbound.transport == "xhttp"
            and (.inbound.mode == "tls" or .inbound.mode == "both")
            and ([.inbound.tls.cdn_domain, .inbound.hysteria.domain,
                  .inbound.reality.server_names[]] | map((. // "") | ascii_downcase) | index($domain) == null)
        ' "${KOKORO_CONFIG}" >/dev/null ||
        kokoro_die "split domain requires XHTTP TLS and must differ from existing TLS, HY2 and REALITY names"
}

kokoro_tls_domain() {
    if kokoro_raw_tls_enabled; then kokoro_cfg '.inbound.tls.domain'
    else kokoro_cfg '.inbound.tls.cdn_domain'; fi
}

kokoro_caddy_required() {
    local mode
    mode="$(kokoro_cfg '.inbound.mode')"
    [[ "$mode" == "tls" || "$mode" == "both" ||
       "$(kokoro_cfg '.inbound.hysteria.enabled // false')" == "true" ]]
}

kokoro_hysteria_parse_mbps() {
    local raw="${1:-}" num unit val
    raw="$(printf '%s' "$raw" | tr -d '[:space:]')"
    raw="${raw,,}"
    [[ -n "$raw" ]] || return 1
    if [[ "$raw" =~ ^([0-9]+)(m|mb|mbps|g|gb|gbps)?$ ]]; then
        num="${BASH_REMATCH[1]}"
        unit="${BASH_REMATCH[2]:-}"
        # Strip leading zeros before arithmetic to avoid octal parsing and overflow.
        val="${num#"${num%%[!0]*}"}"
        if [[ -z "$val" ]]; then
            printf '0\n'
            return 0
        fi
        case "$unit" in
            ""|m|mb|mbps)
                (( ${#val} <= 6 && 10#$val <= 100000 )) || return 1
                printf '%d\n' "$(( 10#$val ))"
                ;;
            g|gb|gbps)
                (( ${#val} <= 3 && 10#$val <= 100 )) || return 1
                printf '%d\n' "$(( 10#$val * 1000 ))"
                ;;
            *) return 1 ;;
        esac
        return 0
    fi
    return 1
}

kokoro_hysteria_speed_cli() {
    local usage="usage: kokoro-xray hysteria speed [--up SPEED] [--down SPEED] | reset"
    kokoro_need_root
    [[ "${1:-}" == "speed" ]] || kokoro_die "$usage"
    shift
    [[ $# -gt 0 ]] || kokoro_die "$usage"

    if [[ "$1" == "reset" ]]; then
        [[ $# -eq 1 ]] || kokoro_die "$usage"
        kokoro_cfg_set '.inbound.hysteria.up_mbps' '0'
        kokoro_cfg_set '.inbound.hysteria.down_mbps' '0'
        kokoro_cfg_set_str '.inbound.hysteria.congestion' 'bbr'
        kokoro_log "saved; run kokoro-xray apply to activate"
        return 0
    fi

    local has_up=false has_down=false up_val="" down_val=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --up)
                [[ $# -ge 2 ]] || kokoro_die "$usage"
                up_val="$(kokoro_hysteria_parse_mbps "$2")" ||
                    kokoro_die "invalid Hysteria2 upload speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                has_up=true
                shift 2
                ;;
            --down)
                [[ $# -ge 2 ]] || kokoro_die "$usage"
                down_val="$(kokoro_hysteria_parse_mbps "$2")" ||
                    kokoro_die "invalid Hysteria2 download speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                has_down=true
                shift 2
                ;;
            *) kokoro_die "$usage" ;;
        esac
    done

    [[ "$has_up" == "true" || "$has_down" == "true" ]] || kokoro_die "$usage"

    local eff_up eff_down
    if [[ "$has_up" == "true" ]]; then
        kokoro_cfg_set '.inbound.hysteria.up_mbps' "$up_val"
        eff_up="$up_val"
    else
        eff_up="$(kokoro_cfg '.inbound.hysteria.up_mbps // 0')"
    fi
    if [[ "$has_down" == "true" ]]; then
        kokoro_cfg_set '.inbound.hysteria.down_mbps' "$down_val"
        eff_down="$down_val"
    else
        eff_down="$(kokoro_cfg '.inbound.hysteria.down_mbps // 0')"
    fi

    if (( eff_up > 0 || eff_down > 0 )); then
        kokoro_cfg_set_str '.inbound.hysteria.congestion' 'brutal'
    else
        kokoro_cfg_set_str '.inbound.hysteria.congestion' 'bbr'
    fi
    kokoro_log "saved; run kokoro-xray apply to activate"
}

kokoro_load_i18n() {
    local lang file
    lang="$(kokoro_cfg '.language')"
    if [[ "$lang" == "auto" || -z "$lang" || "$lang" == "null" ]]; then
        lang="${LANG%%_*}"
        lang="${lang:-en}"
    fi
    file="${KOKORO_ROOT}/i18n/${lang}.json"
    [[ -f "$file" ]] || file="${KOKORO_ROOT}/i18n/en.json"
    [[ -f "$file" ]] || kokoro_die "i18n file not found"
    KOKORO_I18N_FILE="$file"
}

kokoro_t() {
    jq -r --arg k "$1" '.[$k] // $k' "${KOKORO_I18N_FILE}"
}

# Backward compat shim (removed in v0.2)
kokoro_project_root() { printf '%s\n' "${KOKORO_ROOT}"; }
