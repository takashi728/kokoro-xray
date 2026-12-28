#!/usr/bin/env bash
# kokoro-xray — XDrive transport management

[[ -n "${KOKORO_XDRIVE_LOADED:-}" ]] && return 0
KOKORO_XDRIVE_LOADED=1

: "${KOKORO_ROOT:=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
source "${KOKORO_ROOT}/lib/common.sh"

kokoro_xdrive_validate_alpn() {
    local alpn="${1:-}" service="${2:-}"
    case "$alpn" in
        "") return 0 ;;
        h3)
            [[ "$service" != "local" ]] ||
                kokoro_die "XDrive ALPN h3 is not valid for local service"
            return 0
            ;;
        *)
            kokoro_die "invalid XDrive alpn: $alpn (expected empty or h3)"
            ;;
    esac
}

kokoro_xdrive_validate_folder() {
    local folder="${1:-}" service="${2:-}"
    [[ -n "$folder" && "$folder" =~ ^[^[:space:][:cntrl:]]+$ && "$folder" != *..* ]] ||
        kokoro_die "invalid XDrive remote_folder: must be non-empty without whitespace, control chars, or '..'"
    if [[ "$service" == "local" ]]; then
        [[ "$folder" == /* ]] ||
            kokoro_die "XDrive local remote_folder must start with '/'"
    else
        [[ "$folder" != /* ]] ||
            kokoro_die "XDrive remote_folder must not start with '/'"
    fi
}

kokoro_xdrive_validate_s3_fields() {
    local endpoint="$1" bucket="$2" region="$3" path_style="$4"
    [[ "$endpoint" != *"@"* && "$endpoint" != *"?"* && "$endpoint" != *"#"* ]] ||
        kokoro_die "invalid XDrive S3 endpoint: must not contain credentials, query, or fragment"
    [[ "$endpoint" =~ ^https?://[A-Za-z0-9._:-]+(/[A-Za-z0-9._/-]*)?$ ]] ||
        kokoro_die "invalid XDrive S3 endpoint: $endpoint"
    [[ "$bucket" =~ ^[A-Za-z0-9._-]{1,255}$ ]] ||
        kokoro_die "invalid XDrive S3 bucket: $bucket"
    [[ -n "$region" && "$region" =~ ^[^/,[:space:]]+$ ]] ||
        kokoro_die "invalid XDrive S3 region: $region"
    [[ "$path_style" == "true" || "$path_style" == "false" ]] ||
        kokoro_die "invalid XDrive S3 path_style: $path_style (expected true or false)"
}

kokoro_xdrive_validate_template_file() {
    local path="${1:-}"
    [[ -f "$path" && -r "$path" ]] ||
        kokoro_die "XDrive template file is not a readable regular file: $path"
    jq -e 'type == "object" and has("put") and has("get") and has("delete") and has("list")' "$path" >/dev/null 2>&1 ||
        kokoro_die "XDrive template JSON must be an object containing put, get, delete, and list"
}

kokoro_xdrive_save_secrets_json() {
    local json_in="$1"
    (
        local tmp_in
        tmp_in="$(mktemp -- "${KOKORO_SECRETS}.xdrive.XXXXXX")" || exit 1
        trap 'rm -f -- "$tmp_in"' EXIT
        chmod 600 -- "$tmp_in" || exit 1
        printf '%s\n' "$json_in" >"$tmp_in" || exit 1
        jq -e 'type == "array" and all(.[]; type == "string")' "$tmp_in" >/dev/null 2>&1 || exit 1
        kokoro_write_private "$KOKORO_SECRETS" jq --slurpfile xs "$tmp_in" \
            '.inbound.xdrive.secrets = $xs[0]' "$KOKORO_SECRETS"
    ) || kokoro_die "failed to save XDrive secrets"
    kokoro_state_refresh_sec
}

kokoro_xdrive_save_config_from_file() {
    local xdrive_file="$1"
    kokoro_write_private "$KOKORO_CONFIG" jq --slurpfile xd "$xdrive_file" \
        '.inbound.xdrive = $xd[0]' "$KOKORO_CONFIG" ||
        kokoro_die "failed to save XDrive config"
    chmod 644 "$KOKORO_CONFIG" || kokoro_die "failed to chmod config.json"
    kokoro_state_refresh_cfg
}

kokoro_xdrive_require_vless_enc() {
    if [[ "$(kokoro_cfg '.inbound.vless_encryption.enabled // false')" != "true" ]]; then
        kokoro_die "XDrive requires VLESS Encryption; run: sudo kokoro-xray vless-encryption on"
    fi
}

kokoro_xdrive_validate_config() {
    local service folder alpn
    [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "XDrive is edge-only"
    kokoro_xdrive_require_vless_enc

    service="$(kokoro_cfg '.inbound.xdrive.service // ""')"
    case "$service" in
        s3|google-drive|template) ;;
        local)
            if [[ "${KOKORO_XDRIVE_ALLOW_LOCAL:-0}" != "1" ]]; then
                kokoro_die "XDrive service 'local' is restricted to offline tests (set KOKORO_XDRIVE_ALLOW_LOCAL=1)"
            fi
            ;;
        *)
            kokoro_die "invalid XDrive service: $service (expected s3, google-drive, or template)"
            ;;
    esac

    folder="$(kokoro_cfg '.inbound.xdrive.remote_folder // ""')"
    kokoro_xdrive_validate_folder "$folder" "$service"

    alpn="$(kokoro_cfg '.inbound.xdrive.alpn // ""')"
    kokoro_xdrive_validate_alpn "$alpn" "$service"

    jq -e '
        (.inbound.xdrive // {}) as $x
        | all(["poll_interval_ms","max_poll_interval_ms","flush_interval_ms","segment_bytes","concurrency"][];
            ($x[.] // 0) | (type == "number" and floor == . and . >= 0))
    ' "$KOKORO_CONFIG" >/dev/null 2>&1 ||
        kokoro_die "invalid XDrive tuning field: values must be integers >= 0"

    case "$service" in
        s3)
            jq -e '
                (.inbound.xdrive.s3 // {}) as $s
                | ($s.endpoint | type == "string"
                    and (contains("@") | not)
                    and (contains("?") | not)
                    and (contains("#") | not)
                    and test("^https?://[A-Za-z0-9._:-]+(/[A-Za-z0-9._/-]*)?$"))
                and ($s.bucket | type == "string" and test("^[A-Za-z0-9._-]{1,255}$"))
                and ($s.region | type == "string" and length > 0 and test("^[^/,[:space:]]+$"))
                and ($s.path_style | type == "boolean")
            ' "$KOKORO_CONFIG" >/dev/null 2>&1 ||
                kokoro_die "invalid XDrive S3 configuration (check endpoint, bucket, region, path_style)"
            jq -e '
                (.inbound.xdrive.secrets // null) as $sec
                | ($sec | type == "array")
                and (($sec | length) == 2 or ($sec | length) == 3)
                and all($sec[]; type == "string" and length > 0)
            ' "$KOKORO_SECRETS" >/dev/null 2>&1 ||
                kokoro_die "invalid XDrive S3 secrets: expected 2 or 3 non-empty strings"
            ;;
        google-drive)
            jq -e '
                (.inbound.xdrive.secrets // null) as $sec
                | ($sec | type == "array")
                and (($sec | length) == 3)
                and all($sec[]; type == "string" and length > 0)
            ' "$KOKORO_SECRETS" >/dev/null 2>&1 ||
                kokoro_die "invalid XDrive Google Drive secrets: expected exactly 3 non-empty strings"
            ;;
        template)
            jq -e '
                (.inbound.xdrive.template // null) as $t
                | ($t | type == "object" and has("put") and has("get") and has("delete") and has("list"))
            ' "$KOKORO_CONFIG" >/dev/null 2>&1 ||
                kokoro_die "invalid XDrive template: expected JSON object with put, get, delete, and list"
            jq -e '
                (.inbound.xdrive.secrets // []) as $sec
                | ($sec | type == "array")
                and all($sec[]; type == "string")
            ' "$KOKORO_SECRETS" >/dev/null 2>&1 ||
                kokoro_die "invalid XDrive template secrets: expected array of strings"
            ;;
        local)
            # remote_folder leading '/' already validated above
            ;;
    esac
}

kokoro_xdrive_prompt_secret() {
    local prompt="$1" outvar="$2" val=""
    read -r -s -p "$prompt" val
    echo "" >&2
    printf -v "$outvar" '%s' "$val"
}

kokoro_xdrive_parse_alpn_flag() {
    case "${1:-}" in
        auto|"") printf '\n' ;;
        h3) printf 'h3\n' ;;
        *) kokoro_die "invalid --alpn value: $1 (expected h3 or auto)" ;;
    esac
}

kokoro_xdrive_write_cfg_object() {
    local service="$1" folder="$2" alpn="$3" extra_json="${4:-null}"
    (
        local tmp_xd
        tmp_xd="$(mktemp -- "${KOKORO_CONFIG}.xdrive.XXXXXX")" || exit 1
        trap 'rm -f -- "$tmp_xd"' EXIT
        chmod 600 -- "$tmp_xd" || exit 1
        jq --arg svc "$service" \
           --arg folder "$folder" \
           --arg alpn "$alpn" \
           --argjson extra "$extra_json" '
            (.inbound.xdrive // {}) as $cur
            | {
                enabled: true,
                service: $svc,
                remote_folder: $folder,
                alpn: $alpn,
                s3: (if $svc == "s3" then $extra else ($cur.s3 // {endpoint:"",region:"auto",bucket:"",path_style:true}) end),
                template: (if $svc == "template" then $extra else ($cur.template // null) end),
                poll_interval_ms: ($cur.poll_interval_ms // 0),
                max_poll_interval_ms: ($cur.max_poll_interval_ms // 0),
                flush_interval_ms: ($cur.flush_interval_ms // 0),
                segment_bytes: ($cur.segment_bytes // 0),
                concurrency: ($cur.concurrency // 0)
              }
        ' "$KOKORO_CONFIG" >"$tmp_xd" || exit 1
        kokoro_xdrive_save_config_from_file "$tmp_xd"
    ) || kokoro_die "failed to update XDrive config"
    kokoro_state_refresh_cfg
}

kokoro_xdrive_cli() {
    local usage="usage: kokoro-xray xdrive s3|google-drive|template|on|off|status"
    local sub="${1:-}"
    shift || true

    case "$sub" in
        s3)
            kokoro_need_root
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "XDrive is edge-only"
            local endpoint="" bucket="" region="auto" folder="kokoro-xdrive" path_style="true" alpn=""
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --endpoint)   [[ $# -ge 2 ]] || kokoro_die "missing value for --endpoint"; endpoint="$2"; shift 2 ;;
                    --bucket)     [[ $# -ge 2 ]] || kokoro_die "missing value for --bucket"; bucket="$2"; shift 2 ;;
                    --region)     [[ $# -ge 2 ]] || kokoro_die "missing value for --region"; region="$2"; shift 2 ;;
                    --folder)     [[ $# -ge 2 ]] || kokoro_die "missing value for --folder"; folder="$2"; shift 2 ;;
                    --path-style) [[ $# -ge 2 ]] || kokoro_die "missing value for --path-style"; path_style="$2"; shift 2 ;;
                    --alpn)       [[ $# -ge 2 ]] || kokoro_die "missing value for --alpn"; alpn="$(kokoro_xdrive_parse_alpn_flag "$2")"; shift 2 ;;
                    *) kokoro_die "unknown option for xdrive s3: $1" ;;
                esac
            done
            kokoro_xdrive_require_vless_enc
            kokoro_xdrive_validate_s3_fields "$endpoint" "$bucket" "$region" "$path_style"
            kokoro_xdrive_validate_folder "$folder" "s3"
            kokoro_xdrive_validate_alpn "$alpn" "s3"

            local access_key="${KOKORO_XDRIVE_ACCESS_KEY:-}"
            local secret_key="${KOKORO_XDRIVE_SECRET_KEY:-}"
            local session_token="${KOKORO_XDRIVE_SESSION_TOKEN:-}"
            local prompted_s3=false
            if [[ -z "$access_key" && -t 0 ]]; then
                prompted_s3=true
                kokoro_xdrive_prompt_secret "S3 access key: " access_key
            fi
            if [[ -z "$secret_key" && -t 0 ]]; then
                prompted_s3=true
                kokoro_xdrive_prompt_secret "S3 secret key: " secret_key
            fi
            if [[ "$prompted_s3" == "true" && -z "$session_token" && -t 0 ]]; then
                kokoro_xdrive_prompt_secret "S3 session token (optional, Enter to skip): " session_token
            fi
            [[ -n "$access_key" && -n "$secret_key" ]] ||
                kokoro_die "XDrive S3 requires access key and secret key (set KOKORO_XDRIVE_ACCESS_KEY and KOKORO_XDRIVE_SECRET_KEY)"

            local sec_json s3_json
            if [[ -n "$session_token" ]]; then
                sec_json="$(printf '%s\0%s\0%s\0' "$access_key" "$secret_key" "$session_token" | jq -Rsc 'split("\u0000")[:-1]')"
            else
                sec_json="$(printf '%s\0%s\0' "$access_key" "$secret_key" | jq -Rsc 'split("\u0000")[:-1]')"
            fi
            s3_json="$(jq -n \
                --arg endpoint "$endpoint" \
                --arg region "$region" \
                --arg bucket "$bucket" \
                --argjson path_style "$path_style" \
                '{endpoint: $endpoint, region: $region, bucket: $bucket, path_style: $path_style}')"

            kokoro_xdrive_write_cfg_object "s3" "$folder" "$alpn" "$s3_json"
            kokoro_xdrive_save_secrets_json "$sec_json"
            kokoro_xdrive_validate_config
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        google-drive)
            kokoro_need_root
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "XDrive is edge-only"
            local folder="kokoro-xdrive" alpn=""
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --folder) [[ $# -ge 2 ]] || kokoro_die "missing value for --folder"; folder="$2"; shift 2 ;;
                    --alpn)   [[ $# -ge 2 ]] || kokoro_die "missing value for --alpn"; alpn="$(kokoro_xdrive_parse_alpn_flag "$2")"; shift 2 ;;
                    *) kokoro_die "unknown option for xdrive google-drive: $1" ;;
                esac
            done
            kokoro_xdrive_require_vless_enc
            kokoro_xdrive_validate_folder "$folder" "google-drive"
            kokoro_xdrive_validate_alpn "$alpn" "google-drive"

            local client_id="${KOKORO_XDRIVE_CLIENT_ID:-}"
            local client_secret="${KOKORO_XDRIVE_CLIENT_SECRET:-}"
            local refresh_token="${KOKORO_XDRIVE_REFRESH_TOKEN:-}"
            if [[ -z "$client_id" && -t 0 ]]; then
                kokoro_xdrive_prompt_secret "Google Drive client ID: " client_id
            fi
            if [[ -z "$client_secret" && -t 0 ]]; then
                kokoro_xdrive_prompt_secret "Google Drive client secret: " client_secret
            fi
            if [[ -z "$refresh_token" && -t 0 ]]; then
                kokoro_xdrive_prompt_secret "Google Drive refresh token: " refresh_token
            fi
            [[ -n "$client_id" && -n "$client_secret" && -n "$refresh_token" ]] ||
                kokoro_die "XDrive Google Drive requires client ID, client secret, and refresh token"

            local sec_json
            sec_json="$(printf '%s\0%s\0%s\0' "$client_id" "$client_secret" "$refresh_token" | jq -Rsc 'split("\u0000")[:-1]')"
            kokoro_xdrive_write_cfg_object "google-drive" "$folder" "$alpn" "null"
            kokoro_xdrive_save_secrets_json "$sec_json"
            kokoro_xdrive_validate_config
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        template)
            kokoro_need_root
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "XDrive is edge-only"
            local file="" folder="kokoro-xdrive" alpn=""
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --file)   [[ $# -ge 2 ]] || kokoro_die "missing value for --file"; file="$2"; shift 2 ;;
                    --folder) [[ $# -ge 2 ]] || kokoro_die "missing value for --folder"; folder="$2"; shift 2 ;;
                    --alpn)   [[ $# -ge 2 ]] || kokoro_die "missing value for --alpn"; alpn="$(kokoro_xdrive_parse_alpn_flag "$2")"; shift 2 ;;
                    *) kokoro_die "unknown option for xdrive template: $1" ;;
                esac
            done
            kokoro_xdrive_require_vless_enc
            [[ -n "$file" ]] || kokoro_die "XDrive template requires --file PATH"
            kokoro_xdrive_validate_template_file "$file"
            kokoro_xdrive_validate_folder "$folder" "template"
            kokoro_xdrive_validate_alpn "$alpn" "template"

            local sec_json="${KOKORO_XDRIVE_SECRETS_JSON:-[]}"
            printf '%s\n' "$sec_json" | jq -e 'type == "array" and all(.[]; type == "string")' >/dev/null 2>&1 ||
                kokoro_die "KOKORO_XDRIVE_SECRETS_JSON must be a JSON array of strings"

            local tpl_json
            tpl_json="$(jq -c '.' "$file")"
            kokoro_xdrive_write_cfg_object "template" "$folder" "$alpn" "$tpl_json"
            kokoro_xdrive_save_secrets_json "$sec_json"
            kokoro_xdrive_validate_config
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        on)
            kokoro_need_root
            [[ $# -eq 0 ]] || kokoro_die "$usage"
            [[ "$(kokoro_cfg '.role')" == "edge" ]] || kokoro_die "XDrive is edge-only"
            kokoro_xdrive_validate_config
            kokoro_cfg_set '.inbound.xdrive.enabled' 'true'
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        off)
            kokoro_need_root
            [[ $# -eq 0 ]] || kokoro_die "$usage"
            kokoro_cfg_set '.inbound.xdrive.enabled' 'false'
            kokoro_log "saved; run kokoro-xray apply to activate"
            ;;
        status)
            [[ $# -eq 0 ]] || kokoro_die "$usage"
            local enabled service folder alpn sec_count
            enabled="$(kokoro_cfg '.inbound.xdrive.enabled // false')"
            service="$(kokoro_cfg '.inbound.xdrive.service // "s3"')"
            folder="$(kokoro_cfg '.inbound.xdrive.remote_folder // ""')"
            alpn="$(kokoro_cfg '.inbound.xdrive.alpn // ""')"
            sec_count="$(jq -r '(.inbound.xdrive.secrets // []) | length' "$KOKORO_SECRETS" 2>/dev/null || echo 0)"
            if [[ "$enabled" == "true" ]]; then
                echo "xdrive: enabled"
            else
                echo "xdrive: disabled"
            fi
            echo "service: ${service}"
            echo "remote_folder: ${folder}"
            if [[ "$alpn" == "h3" ]]; then
                echo "alpn: h3"
            else
                echo "alpn: auto"
            fi
            if [[ "$service" == "s3" ]]; then
                echo "endpoint: $(kokoro_cfg '.inbound.xdrive.s3.endpoint // ""')"
                echo "bucket: $(kokoro_cfg '.inbound.xdrive.s3.bucket // ""')"
                echo "region: $(kokoro_cfg '.inbound.xdrive.s3.region // ""')"
                echo "path_style: $(kokoro_cfg '.inbound.xdrive.s3.path_style // true')"
            fi
            if (( sec_count > 0 )); then
                echo "secrets: configured (${sec_count})"
            else
                echo "secrets: missing"
            fi
            ;;
        -h|--help)
            cat <<'EOF'
kokoro-xray xdrive — XDrive cloud-storage transport

Usage:
  kokoro-xray xdrive s3 --endpoint URL --bucket NAME [--region REGION] [--folder PREFIX] [--path-style true|false] [--alpn h3|auto]
  kokoro-xray xdrive google-drive [--folder NAME] [--alpn h3|auto]
  kokoro-xray xdrive template --file PATH [--folder PREFIX] [--alpn h3|auto]
  kokoro-xray xdrive on | off | status
EOF
            ;;
        *)
            kokoro_die "$usage"
            ;;
    esac
}
