#!/usr/bin/env bash
# kokoro-xray — Xray-core install and service

source "$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/common.sh"
source "${KOKORO_ROOT}/lib/geodata.sh"
source "${KOKORO_ROOT}/lib/runtime-policy.sh"

kokoro_xray_load_paths() {
    dest="$(kokoro_cfg '.paths.xray_bin')"
    geo_dir="$(kokoro_cfg '.paths.geo_dir')"
    xray_config="$(kokoro_cfg '.paths.xray_config')"

    kokoro_validate_service_paths
}

kokoro_xray_install() {
    local zip dest geo_dir xray_config tmp staged
    kokoro_need_root
    kokoro_xray_load_paths
    tmp="$(mktemp -d)"
    zip="$(kokoro_xray_download_release_zip "$tmp")" && unzip -qo "${tmp}/${zip}" -d "$tmp" ||
        { rm -rf -- "$tmp"; kokoro_die "failed to obtain verified Xray release"; }
    staged="${dest}.new.$$"
    install -m 755 "${tmp}/xray" "$staged"
    "$staged" version >/dev/null 2>&1 ||
        { rm -f "$staged"; rm -rf "$tmp"; kokoro_die "downloaded Xray binary is not executable"; }
    if [[ -e "$dest" ]]; then
        mv "$dest" "${dest}.old.$$"
    fi
    if ! mv "$staged" "$dest"; then
        [[ -e "${dest}.old.$$" ]] && mv "${dest}.old.$$" "$dest"
        rm -f "$staged"
        rm -rf "$tmp"
        kokoro_die "failed to activate downloaded Xray binary"
    fi
    rm -f "${dest}.old.$$"
    install -d "$geo_dir"
    install -m 644 "${tmp}/geoip.dat" "${tmp}/geosite.dat" "$geo_dir/"
    rm -rf "$tmp"
    kokoro_xray_install_service
    kokoro_log "xray ${KOKORO_XRAY_VERSION} installed"
}

kokoro_xray_install_service() {
    local cfg unit
    kokoro_validate_service_paths
    cfg="$(kokoro_cfg '.paths.xray_config')"
    install -d "$(dirname "$cfg")"
    kokoro_service_user kokoro-xray
    install -D -m 0755 "${KOKORO_ROOT}/lib/xray-input.sh" /usr/local/libexec/kokoro-xray-input ||
        kokoro_die "cannot install Xray input helper"
    unit="$(kokoro_xray_unit_content)"
    kokoro_install_systemd_unit xray.service "$unit"
    systemctl daemon-reload || kokoro_die "cannot reload Xray unit"
    systemctl enable xray >/dev/null 2>&1 || true
}

kokoro_xray_unit_content() {
    local bin mem_mib sandbox go_env
    bin="$(kokoro_cfg '.paths.xray_bin')"
    kokoro_validate_service_paths
    mem_mib="$(kokoro_runtime_host_mem_mib)" || return 1
    sandbox="$(kokoro_runtime_systemd_sandbox xray)" || return 1
    go_env="$(kokoro_runtime_go_env xray "$mem_mib")" || return 1
    cat <<EOF
[Unit]
Description=Xray Service (kokoro-xray)
After=network.target

[Service]
Type=simple
User=kokoro-xray
Group=kokoro-xray
${sandbox}
${go_env}
ExecStartPre=+/usr/local/libexec/kokoro-xray-input --stage
ExecStart=${bin} run -config /run/kokoro-xray-input/config.json
Restart=on-failure
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
}
