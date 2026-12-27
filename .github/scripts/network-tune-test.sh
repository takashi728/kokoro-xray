#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export KOKORO_ROOT="$ROOT"
source "${ROOT}/lib/network-tune.sh"

test_cc_prefer() {
    [[ "$(kokoro_network_cc_prefer 'reno cubic bbr')" == "bbr" ]]
    [[ "$(kokoro_network_cc_prefer 'reno cubic bbr2 bbr')" == "bbr2" ]]
    [[ -z "$(kokoro_network_cc_prefer 'reno cubic')" ]]
    echo "cc_prefer OK"
}

test_cpu_mask() {
    [[ "$(kokoro_network_cpu_mask 1)" == "1" ]]
    [[ "$(kokoro_network_cpu_mask 2)" == "3" ]]
    [[ "$(kokoro_network_cpu_mask 3)" == "7" ]]
    [[ "$(kokoro_network_cpu_mask 4)" == "f" ]]
    [[ "$(kokoro_network_cpu_mask 8)" == "ff" ]]
    [[ "$(kokoro_network_cpu_mask 33)" == "1,ffffffff" ]]
    echo "cpu_mask OK"
}

test_buffer_profile() {
    local low mid high ultra
    low="$(kokoro_network_buffer_profile 1024)"
    mid="$(kokoro_network_buffer_profile 2048)"
    high="$(kokoro_network_buffer_profile 3900)"
    ultra="$(kokoro_network_buffer_profile 8192)"

    grep -Fxq 'rmem_max=8388608' <<<"$low"
    grep -Fxq 'tcp_wmem=4096 131072 8388608' <<<"$low"
    grep -Fxq 'tcp_mem=' <<<"$low"

    grep -Fxq 'rmem_max=16777216' <<<"$mid"
    grep -Fxq 'tcp_wmem=4096 262144 16777216' <<<"$mid"

    grep -Fxq 'rmem_max=33554432' <<<"$high"
    grep -Fxq 'tcp_wmem=4096 262144 33554432' <<<"$high"
    grep -Fxq 'tcp_mem=131072 262144 524288' <<<"$high"
    grep -Fxq 'udp_mem=131072 262144 524288' <<<"$high"

    grep -Fxq 'rmem_max=67108864' <<<"$ultra"
    grep -Fxq 'tcp_wmem=4096 524288 67108864' <<<"$ultra"
    grep -Fxq 'tcp_mem=262144 524288 1048576' <<<"$ultra"
    grep -Fxq 'udp_mem=262144 524288 1048576' <<<"$ultra"
    echo "buffer_profile OK"
}

test_sysctl_write() {
    local tmp
    tmp="$(mktemp -d)"
    KOKORO_SYSCTL_NET="${tmp}/99-kokoro-network.conf"
    KOKORO_MOD_BBR="${tmp}/kokoro-bbr.conf"

    kokoro_network_tune_write "bbr" 6144
    grep -Fxq 'net.ipv4.tcp_fastopen = 2' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv6.tcp_fastopen = 2' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_congestion_control = bbr' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.core.default_qdisc = fq' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_slow_start_after_idle = 0' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_window_scaling = 1' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_sack = 1' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_timestamps = 1' "${KOKORO_SYSCTL_NET}"
    grep -Fxq -- '-net.ipv4.tcp_ecn = 2' "${KOKORO_SYSCTL_NET}"
    grep -Fxq -- '-net.ipv4.tcp_notsent_lowat = 131072' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.core.rmem_max = 33554432' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.core.wmem_max = 33554432' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_wmem = 4096 262144 33554432' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_mem = 131072 262144 524288' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.udp_rmem_min = 65536' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.udp_wmem_min = 65536' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_mtu_probing = 1' "${KOKORO_SYSCTL_NET}"
    grep -Fxq -- '-net.core.rps_sock_flow_entries = 32768' "${KOKORO_SYSCTL_NET}"
    grep -Fxq -- '-net.netfilter.nf_conntrack_tcp_timeout_established = 7200' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'tcp_bbr' "${KOKORO_MOD_BBR}"

    kokoro_network_tune_write "bbr" 8192
    grep -Fxq 'net.core.rmem_max = 67108864' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_wmem = 4096 524288 67108864' "${KOKORO_SYSCTL_NET}"

    kokoro_network_tune_write "bbr" 1024
    grep -Fxq 'net.core.rmem_max = 8388608' "${KOKORO_SYSCTL_NET}"
    grep -Fxq 'net.ipv4.tcp_wmem = 4096 131072 8388608' "${KOKORO_SYSCTL_NET}"
    ! grep -q 'net.ipv4.tcp_mem' "${KOKORO_SYSCTL_NET}"

    rm -rf "$tmp"
    echo "sysctl_write OK"
}

test_nic_helper_and_unit() {
    local tmp helper unit
    tmp="$(mktemp -d)"
    helper="${tmp}/kokoro-network-tune"
    kokoro_network_nic_helper_content >"$helper"
    bash -n "$helper"
    grep -q 'rps_cpus' "$helper"
    grep -q 'rps_flow_cnt' "$helper"
    grep -q 'fq limit 20000 flow_limit 1024' "$helper"
    grep -q 'txqueuelen 4096' "$helper"
    grep -q 'resolvectl dns' "$helper"

    unit="$(kokoro_network_tune_unit_content)"
    grep -Fxq 'Type=oneshot' <<<"$unit"
    grep -Fxq 'ExecStart=/usr/local/libexec/kokoro-network-tune' <<<"$unit"
    grep -Fxq 'RemainAfterExit=yes' <<<"$unit"
    rm -rf "$tmp"
    echo "nic_helper_and_unit OK"
}

test_fast_dns_and_cli_dispatch() {
    local tmp help_out rc_log count
    tmp="$(mktemp -d)"
    KOKORO_RESOLVED_DNS_CONF="${tmp}/99-kokoro-dns.conf"
    kokoro_network_fast_dns_write
    grep -Fxq 'DNS=1.1.1.1 1.0.0.1' "${KOKORO_RESOLVED_DNS_CONF}"
    grep -Fxq 'FallbackDNS=8.8.8.8 8.8.4.4' "${KOKORO_RESOLVED_DNS_CONF}"

    # Stub inactive systemd-resolved and a fake resolvconf command.
    rc_log="${tmp}/resolvconf.log"
    mkdir -p "${tmp}/bin"
    cat >"${tmp}/bin/resolvconf" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"${rc_log}"
EOF
    chmod +x "${tmp}/bin/resolvconf"
    (
        PATH="${tmp}/bin:${PATH}"
        systemctl() { return 3; }
        # 1. openresolv backend (idempotent, preserves existing config)
        KOKORO_OPENRESOLV_CONF="${tmp}/resolvconf.conf"
        KOKORO_RESOLVCONF_HEAD="${tmp}/missing/head"
        KOKORO_RESOLV_CONF="${tmp}/resolv.conf"
        KOKORO_FAST_DNS_MARKER="${tmp}/fast-dns.conf"
        printf 'resolv_conf=/etc/resolv.conf\n' >"${KOKORO_OPENRESOLV_CONF}"
        kokoro_network_fast_dns_apply >/dev/null
        kokoro_network_fast_dns_apply >/dev/null
        grep -Fxq 'resolv_conf=/etc/resolv.conf' "${KOKORO_OPENRESOLV_CONF}"
        grep -Fxq 'name_servers="1.1.1.1 1.0.0.1 8.8.8.8"' "${KOKORO_OPENRESOLV_CONF}"
        count="$(grep -c '^# BEGIN kokoro-xray fast-dns$' "${KOKORO_OPENRESOLV_CONF}")"
        [[ "$count" -eq 1 ]]
        [[ "$(wc -l <"${rc_log}" | tr -d ' ')" -eq 2 ]]
        grep -Fxq -- '-u' "${rc_log}"

        # 2. Debian resolvconf backend (idempotent)
        : >"${rc_log}"
        KOKORO_OPENRESOLV_CONF="${tmp}/missing-resolvconf.conf"
        KOKORO_RESOLVCONF_HEAD="${tmp}/resolv.conf.d/head"
        mkdir -p "$(dirname "${KOKORO_RESOLVCONF_HEAD}")"
        printf '# base head\n' >"${KOKORO_RESOLVCONF_HEAD}"
        kokoro_network_fast_dns_apply >/dev/null
        kokoro_network_fast_dns_apply >/dev/null
        grep -Fxq '# base head' "${KOKORO_RESOLVCONF_HEAD}"
        grep -Fxq 'nameserver 1.1.1.1' "${KOKORO_RESOLVCONF_HEAD}"
        grep -Fxq 'nameserver 1.0.0.1' "${KOKORO_RESOLVCONF_HEAD}"
        grep -Fxq 'nameserver 8.8.8.8' "${KOKORO_RESOLVCONF_HEAD}"
        count="$(grep -c '^# BEGIN kokoro-xray fast-dns$' "${KOKORO_RESOLVCONF_HEAD}")"
        [[ "$count" -eq 1 ]]
        [[ "$(wc -l <"${rc_log}" | tr -d ' ')" -eq 2 ]]

        # 3. Plain /etc/resolv.conf fallback (preserves search/options)
        KOKORO_RESOLVCONF_HEAD="${tmp}/missing2/head"
        printf 'search example.internal\nnameserver 8.8.8.8\noptions edns0\n' >"${KOKORO_RESOLV_CONF}"
        kokoro_network_fast_dns_apply >/dev/null
        grep -Fxq 'nameserver 1.1.1.1' "${KOKORO_RESOLV_CONF}"
        grep -Fxq 'nameserver 1.0.0.1' "${KOKORO_RESOLV_CONF}"
        grep -Fxq 'nameserver 8.8.8.8' "${KOKORO_RESOLV_CONF}"
        grep -Fxq 'search example.internal' "${KOKORO_RESOLV_CONF}"
        grep -Fxq 'options edns0' "${KOKORO_RESOLV_CONF}"
        [[ -f "${KOKORO_FAST_DNS_MARKER}" ]]
    )

    help_out="$(HOME="$tmp" bash "${ROOT}/kokoro-xray.sh" tune --help)"
    grep -q -- '--fast-dns' <<<"$help_out"
    grep -q -- '--check' <<<"$help_out"
    grep -q 'openresolv' <<<"$help_out"
    rm -rf "$tmp"
    echo "fast_dns_and_cli_dispatch OK"
}

test_cc_prefer
test_cpu_mask
test_buffer_profile
test_sysctl_write
test_nic_helper_and_unit
test_fast_dns_and_cli_dispatch
echo "network-tune-test OK"
