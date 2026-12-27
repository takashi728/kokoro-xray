#!/usr/bin/env bash
# kokoro-xray — pure Go runtime GC and systemd sandboxing policy

[[ -n "${KOKORO_RUNTIME_POLICY_LOADED:-}" ]] && return 0
KOKORO_RUNTIME_POLICY_LOADED=1

# Pure: emit RAM-tiered Go GC Environment= lines for xray or caddy.
# Total function: rejects unknown services or non-positive integers.
# Invariant: for any host >= 256 MiB, xray + caddy limits remain <= 75% of total RAM to leave headroom for kernel TCP/QUIC buffers and GC bursts.
kokoro_runtime_go_env() { # service mem_mib
    local service="${1:-}" mem_mib="${2:-}"
    local limit_mib gogc

    [[ "$mem_mib" =~ ^[1-9][0-9]*$ ]] || {
        printf 'kokoro_runtime_go_env: invalid mem_mib: %s\n' "$mem_mib" >&2
        return 2
    }

    case "$service" in
        xray)
            if (( mem_mib <= 512 )); then
                limit_mib=$(( mem_mib * 50 / 100 ))
                gogc=50
            elif (( mem_mib <= 1024 )); then
                limit_mib=$(( mem_mib * 50 / 100 ))
                gogc=60
            elif (( mem_mib <= 2048 )); then
                limit_mib=$(( mem_mib * 50 / 100 ))
                gogc=100
            elif (( mem_mib <= 4096 )); then
                limit_mib=$(( mem_mib * 55 / 100 ))
                (( limit_mib > 2200 )) && limit_mib=2200
                gogc=150
            else
                limit_mib=$(( mem_mib * 60 / 100 ))
                gogc=200
            fi
            ;;
        caddy)
            if (( mem_mib <= 1024 )); then
                limit_mib=$(( mem_mib * 25 / 100 ))
                (( limit_mib > 128 )) && limit_mib=128
                gogc=50
            elif (( mem_mib <= 2048 )); then
                limit_mib=$(( mem_mib * 15 / 100 ))
                (( limit_mib > 256 )) && limit_mib=256
                gogc=100
            else
                limit_mib=$(( mem_mib * 15 / 100 ))
                (( limit_mib > 512 )) && limit_mib=512
                gogc=150
            fi
            ;;
        *)
            printf 'kokoro_runtime_go_env: unknown service: %s\n' "$service" >&2
            return 2
            ;;
    esac
    (( limit_mib < 1 )) && limit_mib=1

    printf 'Environment=GOMEMLIMIT=%dMiB\n' "$limit_mib"
    printf 'Environment=GOGC=%d\n' "$gogc"
}

# Pure: emit zero-overhead systemd sandboxing directives for Go network daemons.
# Total function: rejects unknown services.
# AF_NETLINK is preserved for Go net.Interfaces() and quic-go (Hysteria2/HTTP3).
kokoro_runtime_systemd_sandbox() { # service
    local service="${1:-}"
    case "$service" in
        xray|caddy) ;;
        *)
            printf 'kokoro_runtime_systemd_sandbox: unknown service: %s\n' "$service" >&2
            return 2
            ;;
    esac

    cat <<'EOF'
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectControlGroups=true
ProtectClock=true
ProtectHostname=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
RestrictNamespaces=true
RestrictRealtime=true
RestrictSUIDSGID=true
LockPersonality=true
MemoryDenyWriteExecute=true
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallFilter=~@privileged @resources @mount @swap @reboot @raw-io @debug @obsolete
SystemCallErrorNumber=EPERM
UMask=0027
EOF

    if [[ "$service" == "caddy" ]]; then
        printf 'ReadWritePaths=/var/lib/kokoro-caddy\n'
    fi
}

# Effectful shell boundary: read host RAM in MiB (test seam: KOKORO_RUNTIME_MEM_MIB).
kokoro_runtime_host_mem_mib() {
    if [[ -n "${KOKORO_RUNTIME_MEM_MIB:-}" ]]; then
        if [[ "${KOKORO_RUNTIME_MEM_MIB}" =~ ^[1-9][0-9]*$ ]]; then
            printf '%s\n' "${KOKORO_RUNTIME_MEM_MIB}"
            return 0
        fi
        printf 'kokoro_runtime_host_mem_mib: invalid KOKORO_RUNTIME_MEM_MIB: %s\n' "${KOKORO_RUNTIME_MEM_MIB}" >&2
        return 2
    fi

    local kib=""
    if [[ -r /proc/meminfo ]]; then
        kib="$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || true)"
    fi
    if [[ "$kib" =~ ^[1-9][0-9]*$ ]]; then
        printf '%d\n' $(( kib / 1024 ))
    else
        printf '1024\n'
    fi
}
