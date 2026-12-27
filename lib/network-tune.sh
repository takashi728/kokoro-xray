#!/usr/bin/env bash
# kokoro-xray — High-BDP proxy network, NIC, and DNS tuning

: "${KOKORO_ROOT:=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
source "${KOKORO_ROOT}/lib/common.sh"

: "${KOKORO_SYSCTL_NET:=/etc/sysctl.d/99-kokoro-network.conf}"
: "${KOKORO_MOD_BBR:=/etc/modules-load.d/kokoro-bbr.conf}"
: "${KOKORO_NET_TUNE_HELPER:=/usr/local/libexec/kokoro-network-tune}"
: "${KOKORO_RESOLVED_DNS_CONF:=/etc/systemd/resolved.conf.d/99-kokoro-dns.conf}"
: "${KOKORO_OPENRESOLV_CONF:=/etc/resolvconf.conf}"
: "${KOKORO_RESOLVCONF_HEAD:=/etc/resolvconf/resolv.conf.d/head}"
: "${KOKORO_RESOLV_CONF:=/etc/resolv.conf}"
: "${KOKORO_FAST_DNS_MARKER:=/etc/kokoro-fast-dns.conf}"

kokoro_network_sysctl() {
    sysctl -n "$1" 2>/dev/null || echo ""
}

kokoro_network_cc_list() {
    kokoro_network_sysctl net.ipv4.tcp_available_congestion_control
}

kokoro_network_cc_prefer() {
    local avail="$1"
    if echo "$avail" | grep -qw bbr2; then
        echo "bbr2"
    elif echo "$avail" | grep -qw bbr; then
        echo "bbr"
    fi
}

kokoro_network_cc_ensure() {
    local avail pref
    avail="$(kokoro_network_cc_list)"
    pref="$(kokoro_network_cc_prefer "$avail")"
    [[ -n "$pref" ]] && { echo "$pref"; return 0; }

    modprobe tcp_bbr2 2>/dev/null || true
    modprobe tcp_bbr 2>/dev/null || true
    avail="$(kokoro_network_cc_list)"
    pref="$(kokoro_network_cc_prefer "$avail")"
    [[ -n "$pref" ]] && { echo "$pref"; return 0; }
    return 1
}

kokoro_network_ram_mib() {
    local kib=""
    if [[ -r /proc/meminfo ]]; then
        kib="$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || true)"
    fi
    if [[ "$kib" =~ ^[0-9]+$ && "$kib" -gt 0 ]]; then
        echo $(( kib / 1024 ))
    else
        echo 1024
    fi
}

kokoro_network_cpu_count() {
    local cpus=""
    if command -v nproc >/dev/null 2>&1; then
        cpus="$(nproc 2>/dev/null || true)"
    fi
    if [[ "$cpus" =~ ^[0-9]+$ && "$cpus" -ge 1 ]]; then
        echo "$cpus"
    else
        echo 1
    fi
}

kokoro_network_cpu_mask() {
    local cpus="${1:-1}" full rem top_bits
    local -a chunks=()
    [[ "$cpus" =~ ^[0-9]+$ && "$cpus" -ge 1 ]] || cpus=1
    full=$(( cpus / 32 ))
    rem=$(( cpus % 32 ))
    if (( rem > 0 )); then
        top_bits=$(( (1 << rem) - 1 ))
        chunks+=("$(printf '%x' "$top_bits")")
    fi
    while (( full > 0 )); do
        chunks+=("ffffffff")
        full=$(( full - 1 ))
    done
    local IFS=,
    printf '%s\n' "${chunks[*]}"
}

kokoro_network_buffer_profile() {
    local ram_mib="${1:-$(kokoro_network_ram_mib)}"
    [[ "$ram_mib" =~ ^[0-9]+$ ]] || ram_mib=1024

    if (( ram_mib < 1536 )); then
        cat <<'EOF'
rmem_max=8388608
wmem_max=8388608
rmem_default=262144
wmem_default=262144
optmem_max=131072
tcp_rmem=4096 131072 8388608
tcp_wmem=4096 131072 8388608
tcp_mem=
udp_mem=
netdev_max_backlog=4096
somaxconn=4096
tcp_max_syn_backlog=4096
tcp_max_tw_buckets=65536
EOF
    elif (( ram_mib < 3584 )); then
        cat <<'EOF'
rmem_max=16777216
wmem_max=16777216
rmem_default=524288
wmem_default=524288
optmem_max=262144
tcp_rmem=4096 262144 16777216
tcp_wmem=4096 262144 16777216
tcp_mem=
udp_mem=
netdev_max_backlog=8192
somaxconn=8192
tcp_max_syn_backlog=8192
tcp_max_tw_buckets=131072
EOF
    elif (( ram_mib < 7168 )); then
        cat <<'EOF'
rmem_max=33554432
wmem_max=33554432
rmem_default=1048576
wmem_default=1048576
optmem_max=262144
tcp_rmem=4096 262144 33554432
tcp_wmem=4096 262144 33554432
tcp_mem=131072 262144 524288
udp_mem=131072 262144 524288
netdev_max_backlog=16384
somaxconn=8192
tcp_max_syn_backlog=8192
tcp_max_tw_buckets=131072
EOF
    else
        cat <<'EOF'
rmem_max=67108864
wmem_max=67108864
rmem_default=1048576
wmem_default=1048576
optmem_max=524288
tcp_rmem=4096 524288 67108864
tcp_wmem=4096 524288 67108864
tcp_mem=262144 524288 1048576
udp_mem=262144 524288 1048576
netdev_max_backlog=32768
somaxconn=16384
tcp_max_syn_backlog=16384
tcp_max_tw_buckets=262144
EOF
    fi
}

# Pure: server-side TFO only (bit 1 = 2); avoids client-side TFO UAF (CVE-2026-98374)
# and outbound middlebox blackholing while keeping inbound listener TFO active.
kokoro_network_tfo_want() { echo 2; }

kokoro_network_qdisc_want() { echo "fq"; }

kokoro_network_dns_list() {
    local servers=""
    if [[ -r "${KOKORO_RESOLV_CONF}" ]]; then
        servers="$(awk '/^[[:space:]]*nameserver[[:space:]]+/ {print $2}' "${KOKORO_RESOLV_CONF}" 2>/dev/null | paste -sd ' ' - || true)"
    fi
    if [[ "$servers" == "127.0.0.53" ]] && command -v resolvectl >/dev/null 2>&1; then
        local rservers
        rservers="$(resolvectl dns 2>/dev/null | awk -F': ' 'NF > 1 && $2 != "" {print $2}' | tr ' ' '\n' | awk 'NF && !seen[$0]++' | paste -sd ' ' - || true)"
        [[ -n "$rservers" ]] && servers="$rservers"
    fi
    printf '%s\n' "${servers:-?}"
}

kokoro_network_status_line() {
    local name current want ok
    name="$1"
    current="$2"
    want="$3"
    if [[ "$current" == "$want" ]]; then
        ok="yes"
    else
        ok="no"
    fi
    printf '  %-16s current=%-12s want=%-10s ok=%s\n' "$name" "${current:-?}" "$want" "$ok"
}

kokoro_network_status_ge_line() {
    local name current want ok
    name="$1"
    current="$2"
    want="$3"
    if [[ "$current" =~ ^[0-9]+$ && "$current" -ge "$want" ]]; then
        ok="yes"
    else
        ok="no"
    fi
    printf '  %-16s current=%-12s want>=%-8s ok=%s\n' "$name" "${current:-?}" "$want" "$ok"
}

kokoro_network_tune_check() {
    local tfo4 tfo6 cc qdisc want_cc
    local rmem_max wmem_max tcp_wmem tcp_wmem_max mtu_probing
    local want_rmem_max="" want_wmem_max="" key val

    while IFS='=' read -r key val; do
        case "$key" in
            rmem_max) want_rmem_max="$val" ;;
            wmem_max) want_wmem_max="$val" ;;
        esac
    done < <(kokoro_network_buffer_profile "$(kokoro_network_ram_mib)")

    tfo4="$(kokoro_network_sysctl net.ipv4.tcp_fastopen)"
    tfo6="$(kokoro_network_sysctl net.ipv6.tcp_fastopen)"
    cc="$(kokoro_network_sysctl net.ipv4.tcp_congestion_control)"
    qdisc="$(kokoro_network_sysctl net.core.default_qdisc)"
    rmem_max="$(kokoro_network_sysctl net.core.rmem_max)"
    wmem_max="$(kokoro_network_sysctl net.core.wmem_max)"
    tcp_wmem="$(kokoro_network_sysctl net.ipv4.tcp_wmem)"
    tcp_wmem_max="$(awk '{print $3}' <<<"$tcp_wmem")"
    mtu_probing="$(kokoro_network_sysctl net.ipv4.tcp_mtu_probing)"
    want_cc="$(kokoro_network_cc_prefer "$(kokoro_network_cc_list)")"
    [[ -n "$want_cc" ]] || want_cc="bbr"

    echo "network tuning:"
    kokoro_network_status_line "tcp_fastopen4" "$tfo4" "$(kokoro_network_tfo_want)"
    if [[ -f /proc/sys/net/ipv6/tcp_fastopen ]]; then
        kokoro_network_status_line "tcp_fastopen6" "$tfo6" "$(kokoro_network_tfo_want)"
    fi
    kokoro_network_status_line "congestion_ctl" "$cc" "$want_cc"
    kokoro_network_status_line "default_qdisc" "$qdisc" "$(kokoro_network_qdisc_want)"
    kokoro_network_status_ge_line "rmem_max" "$rmem_max" "$want_rmem_max"
    kokoro_network_status_ge_line "wmem_max" "$wmem_max" "$want_wmem_max"
    kokoro_network_status_ge_line "tcp_wmem_max" "$tcp_wmem_max" "$want_wmem_max"
    kokoro_network_status_line "tcp_mtu_probing" "$mtu_probing" "1"
    echo "  available_cc     $(kokoro_network_cc_list)"
    echo "  dns_servers      $(kokoro_network_dns_list)"

    if [[ "$tfo4" == "$(kokoro_network_tfo_want)" \
        && ( ! -f /proc/sys/net/ipv6/tcp_fastopen || "$tfo6" == "$(kokoro_network_tfo_want)" ) \
        && "$cc" == "$want_cc" \
        && "$qdisc" == "$(kokoro_network_qdisc_want)" \
        && "$rmem_max" =~ ^[0-9]+$ && "$rmem_max" -ge "$want_rmem_max" \
        && "$wmem_max" =~ ^[0-9]+$ && "$wmem_max" -ge "$want_wmem_max" \
        && "$tcp_wmem_max" =~ ^[0-9]+$ && "$tcp_wmem_max" -ge "$want_wmem_max" \
        && "$mtu_probing" == "1" ]]; then
        return 0
    fi
    return 1
}

kokoro_network_tune_write() {
    local cc="$1" ram_mib="${2:-$(kokoro_network_ram_mib)}"
    local rmem_max="" wmem_max="" rmem_default="" wmem_default="" optmem_max=""
    local tcp_rmem="" tcp_wmem="" tcp_mem="" udp_mem=""
    local netdev_max_backlog="" somaxconn="" tcp_max_syn_backlog="" tcp_max_tw_buckets=""
    local key val

    while IFS='=' read -r key val; do
        case "$key" in
            rmem_max) rmem_max="$val" ;;
            wmem_max) wmem_max="$val" ;;
            rmem_default) rmem_default="$val" ;;
            wmem_default) wmem_default="$val" ;;
            optmem_max) optmem_max="$val" ;;
            tcp_rmem) tcp_rmem="$val" ;;
            tcp_wmem) tcp_wmem="$val" ;;
            tcp_mem) tcp_mem="$val" ;;
            udp_mem) udp_mem="$val" ;;
            netdev_max_backlog) netdev_max_backlog="$val" ;;
            somaxconn) somaxconn="$val" ;;
            tcp_max_syn_backlog) tcp_max_syn_backlog="$val" ;;
            tcp_max_tw_buckets) tcp_max_tw_buckets="$val" ;;
        esac
    done < <(kokoro_network_buffer_profile "$ram_mib")

    install -d -m 755 "$(dirname "${KOKORO_SYSCTL_NET}")" "$(dirname "${KOKORO_MOD_BBR}")"

    cat >"${KOKORO_MOD_BBR}" <<'EOF'
# kokoro-xray — load BBR congestion control (bbr2 if kernel supports it)
tcp_bbr2
tcp_bbr
EOF
    chmod 644 "${KOKORO_MOD_BBR}"

    {
        cat <<EOF
# kokoro-xray — High-BDP proxy throughput tuning (RAM tier: ${ram_mib} MiB)
# https://github.com/google/bbr

net.ipv4.tcp_fastopen = $(kokoro_network_tfo_want)
net.ipv6.tcp_fastopen = $(kokoro_network_tfo_want)
net.core.default_qdisc = $(kokoro_network_qdisc_want)
net.ipv4.tcp_congestion_control = ${cc}
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_timestamps = 1
-net.ipv4.tcp_ecn = 2
-net.ipv4.tcp_notsent_lowat = 131072

# Socket & TCP/UDP buffers
net.core.rmem_max = ${rmem_max}
net.core.wmem_max = ${wmem_max}
net.core.rmem_default = ${rmem_default}
net.core.wmem_default = ${wmem_default}
net.core.optmem_max = ${optmem_max}
net.ipv4.tcp_rmem = ${tcp_rmem}
net.ipv4.tcp_wmem = ${tcp_wmem}
EOF
        [[ -n "$tcp_mem" ]] && printf 'net.ipv4.tcp_mem = %s\n' "$tcp_mem"
        [[ -n "$udp_mem" ]] && printf 'net.ipv4.udp_mem = %s\n' "$udp_mem"
        cat <<EOF
net.ipv4.udp_rmem_min = 65536
net.ipv4.udp_wmem_min = 65536

# NIC & socket backlogs + SoftIRQ budget
net.core.netdev_max_backlog = ${netdev_max_backlog}
net.core.netdev_budget = 600
net.core.netdev_budget_usecs = 16000
net.core.somaxconn = ${somaxconn}
net.ipv4.tcp_max_syn_backlog = ${tcp_max_syn_backlog}
net.ipv4.tcp_max_tw_buckets = ${tcp_max_tw_buckets}

# TCP path resilience & outbound connection reuse
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_no_metrics_save = 1
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 15
net.ipv4.ip_local_port_range = 10240 65535
net.ipv4.tcp_keepalive_time = 600
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 5

# Global RFS flow table & conntrack timeouts
-net.core.rps_sock_flow_entries = 32768
-net.netfilter.nf_conntrack_tcp_timeout_established = 7200
-net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30
-net.netfilter.nf_conntrack_tcp_timeout_fin_wait = 30
-net.netfilter.nf_conntrack_tcp_timeout_close_wait = 30
EOF
    } >"${KOKORO_SYSCTL_NET}"
    chmod 644 "${KOKORO_SYSCTL_NET}"
}

kokoro_network_sysctl_apply_file() {
    local file="$1" line key val optional proc_path
    [[ -r "$file" ]] || return 1

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -n "$line" && "$line" == *=* ]] || continue

        key="${line%%=*}"
        val="${line#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        val="${val#"${val%%[![:space:]]*}"}"

        optional=false
        if [[ "$key" == -* ]]; then
            optional=true
            key="${key#-}"
        fi
        [[ -n "$key" ]] || continue

        proc_path="/proc/sys/${key//./\/}"
        if [[ ! -e "$proc_path" ]]; then
            if [[ "$optional" == "true" ]]; then
                continue
            fi
            continue
        fi

        if [[ "$optional" == "true" ]]; then
            sysctl -w "${key}=${val}" >/dev/null 2>&1 || true
        else
            sysctl -w "${key}=${val}" >/dev/null || return 1
        fi
    done <"$file"
}

kokoro_network_nic_helper_content() {
    cat <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin
export PATH

cpu_mask() {
    local cpus="${1:-1}" full rem top_bits
    local -a chunks=()
    [[ "$cpus" =~ ^[0-9]+$ && "$cpus" -ge 1 ]] || cpus=1
    full=$(( cpus / 32 ))
    rem=$(( cpus % 32 ))
    if (( rem > 0 )); then
        top_bits=$(( (1 << rem) - 1 ))
        chunks+=("$(printf '%x' "$top_bits")")
    fi
    while (( full > 0 )); do
        chunks+=("ffffffff")
        full=$(( full - 1 ))
    done
    local IFS=,
    printf '%s\n' "${chunks[*]}"
}

iface=""
if command -v ip >/dev/null 2>&1; then
    iface="$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}' || true)"
    if [[ -z "$iface" ]]; then
        iface="$(ip -o -6 route show to default 2>/dev/null | awk '{print $5; exit}' || true)"
    fi
fi

[[ -n "$iface" && "$iface" != "lo" && -d "/sys/class/net/${iface}" ]] || exit 0

cpus="$(nproc 2>/dev/null || echo 1)"
[[ "$cpus" =~ ^[0-9]+$ && "$cpus" -ge 1 ]] || cpus=1

shopt -s nullglob
rx_dirs=(/sys/class/net/"$iface"/queues/rx-*)
shopt -u nullglob
rx_queues="${#rx_dirs[@]}"

if (( cpus > 1 && rx_queues > 0 && rx_queues < cpus )); then
    mask="$(cpu_mask "$cpus")"
    flow_cnt=$(( 32768 / rx_queues ))
    for q in "${rx_dirs[@]}"; do
        if [[ -w "${q}/rps_cpus" ]]; then
            printf '%s\n' "$mask" >"${q}/rps_cpus" 2>/dev/null || true
        fi
        if [[ -w "${q}/rps_flow_cnt" ]]; then
            printf '%s\n' "$flow_cnt" >"${q}/rps_flow_cnt" 2>/dev/null || true
        fi
    done
fi

if [[ -r "/sys/class/net/${iface}/tx_queue_len" ]] && command -v ip >/dev/null 2>&1; then
    cur_qlen="$(cat "/sys/class/net/${iface}/tx_queue_len" 2>/dev/null || echo 0)"
    if [[ "$cur_qlen" =~ ^[0-9]+$ && "$cur_qlen" -lt 4096 ]]; then
        ip link set dev "$iface" txqueuelen 4096 2>/dev/null || true
    fi
fi

if command -v tc >/dev/null 2>&1; then
    tc qdisc replace dev "$iface" root fq limit 20000 flow_limit 1024 orphan_mask 1023 2>/dev/null \
        || tc qdisc replace dev "$iface" root fq limit 20000 flow_limit 1024 2>/dev/null \
        || true
fi

if [[ -f /etc/systemd/resolved.conf.d/99-kokoro-dns.conf ]] \
    && command -v resolvectl >/dev/null 2>&1 \
    && command -v systemctl >/dev/null 2>&1 \
    && systemctl is-active --quiet systemd-resolved 2>/dev/null; then
    resolvectl dns "$iface" 1.1.1.1 1.0.0.1 8.8.8.8 2>/dev/null || true
elif [[ -f /etc/resolvconf.conf ]] && grep -q '^# BEGIN kokoro-xray fast-dns$' /etc/resolvconf.conf 2>/dev/null; then
    if ! grep -Eq '^[[:space:]]*nameserver[[:space:]]+1\.1\.1\.1([[:space:]]|$)' /etc/resolv.conf 2>/dev/null; then
        resolvconf_bin="$(command -v resolvconf 2>/dev/null || true)"
        [[ -n "$resolvconf_bin" || ! -x /usr/sbin/resolvconf ]] || resolvconf_bin=/usr/sbin/resolvconf
        [[ -n "$resolvconf_bin" || ! -x /sbin/resolvconf ]] || resolvconf_bin=/sbin/resolvconf
        [[ -n "$resolvconf_bin" ]] && "$resolvconf_bin" -u >/dev/null 2>&1 || true
    fi
elif [[ -f /etc/kokoro-fast-dns.conf && ! -L /etc/resolv.conf ]]; then
    if ! grep -Eq '^[[:space:]]*nameserver[[:space:]]+1\.1\.1\.1([[:space:]]|$)' /etc/resolv.conf 2>/dev/null; then
        tmp_resolv="$(mktemp)"
        {
            printf '%s\n' '# Managed by kokoro-xray (--fast-dns)'
            printf '%s\n' 'nameserver 1.1.1.1' 'nameserver 1.0.0.1' 'nameserver 8.8.8.8'
            if [[ -r /etc/resolv.conf ]]; then
                grep -E '^[[:space:]]*(search|domain|options)[[:space:]]+' /etc/resolv.conf || true
            fi
        } >"$tmp_resolv"
        chmod 644 "$tmp_resolv"
        mv "$tmp_resolv" /etc/resolv.conf
    fi
fi
EOF
}

kokoro_network_tune_unit_content() {
    kokoro_require_safe_path "network tune helper" "${KOKORO_NET_TUNE_HELPER}"
    cat <<EOF
[Unit]
Description=Kokoro Network Interface Tuning (RPS/RFS, fq qdisc)
After=network-online.target systemd-resolved.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${KOKORO_NET_TUNE_HELPER}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
}

kokoro_network_tune_install_nic_service() {
    local tmp unit
    kokoro_require_safe_path "network tune helper" "${KOKORO_NET_TUNE_HELPER}"
    install -d -m 755 "$(dirname "${KOKORO_NET_TUNE_HELPER}")"
    tmp="$(mktemp)"
    kokoro_network_nic_helper_content >"$tmp"
    install -m 0755 "$tmp" "${KOKORO_NET_TUNE_HELPER}" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"

    unit="$(kokoro_network_tune_unit_content)" || return 1
    kokoro_install_systemd_unit kokoro-network-tune.service "$unit"

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || true
        systemctl enable kokoro-network-tune.service >/dev/null 2>&1 || true
        systemctl restart kokoro-network-tune.service >/dev/null 2>&1 || \
            "${KOKORO_NET_TUNE_HELPER}" >/dev/null 2>&1 || true
    else
        "${KOKORO_NET_TUNE_HELPER}" >/dev/null 2>&1 || true
    fi
}

kokoro_network_find_resolvconf() {
    local candidate
    if candidate="$(command -v resolvconf 2>/dev/null)"; then
        printf '%s\n' "$candidate"
        return 0
    fi
    for candidate in /usr/sbin/resolvconf /sbin/resolvconf; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

kokoro_network_set_managed_block() {
    local file="$1" block="$2" tmp
    install -d -m 755 "$(dirname "$file")"
    tmp="$(mktemp)"
    if [[ -f "$file" ]]; then
        awk '
            /^# BEGIN kokoro-xray fast-dns$/ { skip = 1; next }
            /^# END kokoro-xray fast-dns$/ { skip = 0; next }
            !skip { print }
        ' "$file" >"$tmp"
    fi
    if [[ -s "$tmp" ]]; then
        printf '\n' >>"$tmp"
    fi
    {
        printf '%s\n' '# BEGIN kokoro-xray fast-dns'
        printf '%s\n' "$block"
        printf '%s\n' '# END kokoro-xray fast-dns'
    } >>"$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "$file"
}

kokoro_network_fast_dns_write() {
    install -d -m 755 "$(dirname "${KOKORO_RESOLVED_DNS_CONF}")"
    cat >"${KOKORO_RESOLVED_DNS_CONF}" <<'EOF'
[Resolve]
DNS=1.1.1.1 1.0.0.1
FallbackDNS=8.8.8.8 8.8.4.4
Cache=yes
EOF
    chmod 644 "${KOKORO_RESOLVED_DNS_CONF}"
}

kokoro_network_fast_dns_write_openresolv() {
    kokoro_network_set_managed_block "${KOKORO_OPENRESOLV_CONF}" 'name_servers="1.1.1.1 1.0.0.1 8.8.8.8"'
}

kokoro_network_fast_dns_write_resolvconf_head() {
    kokoro_network_set_managed_block "${KOKORO_RESOLVCONF_HEAD}" $'nameserver 1.1.1.1\nnameserver 1.0.0.1\nnameserver 8.8.8.8'
}

kokoro_network_fast_dns_write_resolv_conf() {
    local tmp target
    if [[ -L "${KOKORO_RESOLV_CONF}" ]]; then
        target="$(readlink -f "${KOKORO_RESOLV_CONF}" 2>/dev/null || true)"
        if [[ "$target" == */systemd/resolve/* ]]; then
            kokoro_warn "${KOKORO_RESOLV_CONF} points to systemd-resolved stub; skipping direct write"
            return 1
        fi
    fi
    install -d -m 755 "$(dirname "${KOKORO_RESOLV_CONF}")" "$(dirname "${KOKORO_FAST_DNS_MARKER}")"
    tmp="$(mktemp)"
    {
        printf '%s\n' '# Managed by kokoro-xray (--fast-dns)'
        printf '%s\n' 'nameserver 1.1.1.1' 'nameserver 1.0.0.1' 'nameserver 8.8.8.8'
        if [[ -r "${KOKORO_RESOLV_CONF}" ]]; then
            grep -E '^[[:space:]]*(search|domain|options)[[:space:]]+' "${KOKORO_RESOLV_CONF}" || true
        fi
    } >"$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "${KOKORO_RESOLV_CONF}"
    printf '%s\n' '# Managed by kokoro-xray (--fast-dns)' >"${KOKORO_FAST_DNS_MARKER}"
    chmod 644 "${KOKORO_FAST_DNS_MARKER}"
}

kokoro_network_fast_dns_apply() {
    local resolvconf_bin=""
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet systemd-resolved 2>/dev/null; then
        kokoro_network_fast_dns_write
        systemctl restart systemd-resolved.service || kokoro_warn "failed to restart systemd-resolved"
        if [[ -x "${KOKORO_NET_TUNE_HELPER}" ]]; then
            "${KOKORO_NET_TUNE_HELPER}" >/dev/null 2>&1 || true
        fi
        kokoro_log "fast DNS configured (systemd-resolved): 1.1.1.1 / 1.0.0.1 (fallback 8.8.8.8)"
        return 0
    fi

    if [[ -f "${KOKORO_OPENRESOLV_CONF}" ]] && resolvconf_bin="$(kokoro_network_find_resolvconf)"; then
        kokoro_network_fast_dns_write_openresolv
        "$resolvconf_bin" -u || kokoro_warn "failed to update resolvconf"
        kokoro_log "fast DNS configured (openresolv): 1.1.1.1 / 1.0.0.1 / 8.8.8.8"
        return 0
    fi

    if [[ -d "$(dirname "${KOKORO_RESOLVCONF_HEAD}")" ]] && resolvconf_bin="$(kokoro_network_find_resolvconf)"; then
        kokoro_network_fast_dns_write_resolvconf_head
        "$resolvconf_bin" -u || kokoro_warn "failed to update resolvconf"
        kokoro_log "fast DNS configured (resolvconf): 1.1.1.1 / 1.0.0.1 / 8.8.8.8"
        return 0
    fi

    kokoro_network_fast_dns_write_resolv_conf || return 0
    kokoro_log "fast DNS configured (/etc/resolv.conf): 1.1.1.1 / 1.0.0.1 / 8.8.8.8"
}

kokoro_network_tune_apply() {
    local fast_dns="${1:-false}" no_restart="${2:-false}" cc svc
    kokoro_need_root

    cc="$(kokoro_network_cc_ensure)" || {
        kokoro_warn "BBR not available (kernel module tcp_bbr missing?)"
        return 1
    }

    kokoro_network_tune_write "$cc"
    modprobe tcp_bbr2 2>/dev/null || true
    modprobe tcp_bbr 2>/dev/null || true

    kokoro_network_sysctl_apply_file "${KOKORO_SYSCTL_NET}" || {
        kokoro_warn "failed to apply sysctl settings from ${KOKORO_SYSCTL_NET}"
        return 1
    }

    kokoro_network_tune_install_nic_service || kokoro_warn "NIC tuning service setup had warnings"

    if [[ "$fast_dns" == "true" ]]; then
        kokoro_network_fast_dns_apply
    fi

    if [[ "$no_restart" != "true" ]] && command -v systemctl >/dev/null 2>&1; then
        for svc in xray caddy; do
            if systemctl is-active --quiet "$svc" 2>/dev/null; then
                systemctl restart "$svc" || kokoro_warn "failed to restart ${svc}.service"
            fi
        done
    fi

    kokoro_log "network tuned: TFO=$(kokoro_network_tfo_want) cc=${cc} qdisc=$(kokoro_network_qdisc_want) ram=$(kokoro_network_ram_mib)MiB"
    kokoro_log "persisted: ${KOKORO_SYSCTL_NET}"
}

kokoro_network_tune() {
    local check_only=false fast_dns=false no_restart=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --check) check_only=true; shift ;;
            --fast-dns) fast_dns=true; shift ;;
            --no-restart) no_restart=true; shift ;;
            -h|--help)
                cat <<'EOF'
kokoro-xray tune — high-BDP proxy network, NIC, and DNS tuning

Checks and applies (persisted in /etc/sysctl.d/ and kokoro-network-tune.service):
  - TCP Fast Open (2, server-side only), BBR/BBR2 + fq qdisc (limit 20000, flow_limit 1024)
  - RAM-tiered socket/TCP/UDP buffers (up to 64 MiB), tcp_notsent_lowat, MTU probing, and softirq/listen backlogs
  - Single-queue NIC RPS/RFS distribution and txqueuelen=4096
  - Optional: --fast-dns configures 1.1.1.1 via systemd-resolved, openresolv, resolvconf, or /etc/resolv.conf

Usage:
  kokoro-xray tune [--fast-dns] [--no-restart]
  kokoro-xray tune --check
EOF
                return 0
                ;;
            *) kokoro_die "unknown option: $1 (try --help)" ;;
        esac
    done

    if [[ "$check_only" == "true" ]]; then
        if kokoro_network_tune_check; then
            kokoro_log "network tuning already optimal"
            return 0
        fi
        kokoro_warn "network tuning can be improved — run: kokoro-xray tune"
        return 1
    fi

    if kokoro_network_tune_check && [[ "$fast_dns" != "true" ]]; then
        kokoro_log "network tuning already optimal"
        return 0
    fi

    if ! kokoro_network_tune_apply "$fast_dns" "$no_restart"; then
        return 1
    fi
    kokoro_network_tune_check || true
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    kokoro_network_tune "$@"
fi
