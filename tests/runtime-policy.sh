#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -P -- "$(dirname -- "$0")/.." && pwd -P)"
source "${ROOT}/lib/runtime-policy.sh"

assert_eq() {
    local got="$1" want="$2" label="$3"
    [[ "$got" == "$want" ]] || {
        printf 'FAIL [%s]: got=%q want=%q\n' "$label" "$got" "$want" >&2
        exit 1
    }
}

# 1. Exact RAM tier values
assert_eq "$(kokoro_runtime_go_env xray 512)"   $'Environment=GOMEMLIMIT=256MiB\nEnvironment=GOGC=50'   "xray-512m"
assert_eq "$(kokoro_runtime_go_env caddy 512)"  $'Environment=GOMEMLIMIT=128MiB\nEnvironment=GOGC=50'   "caddy-512m"
assert_eq "$(kokoro_runtime_go_env xray 1024)"  $'Environment=GOMEMLIMIT=512MiB\nEnvironment=GOGC=60'   "xray-1g"
assert_eq "$(kokoro_runtime_go_env caddy 1024)" $'Environment=GOMEMLIMIT=128MiB\nEnvironment=GOGC=50'   "caddy-1g"
assert_eq "$(kokoro_runtime_go_env xray 2048)"  $'Environment=GOMEMLIMIT=1024MiB\nEnvironment=GOGC=100' "xray-2g"
assert_eq "$(kokoro_runtime_go_env caddy 2048)" $'Environment=GOMEMLIMIT=256MiB\nEnvironment=GOGC=100'  "caddy-2g"
assert_eq "$(kokoro_runtime_go_env xray 4096)"  $'Environment=GOMEMLIMIT=2200MiB\nEnvironment=GOGC=150' "xray-4g"
assert_eq "$(kokoro_runtime_go_env caddy 4096)" $'Environment=GOMEMLIMIT=512MiB\nEnvironment=GOGC=150'  "caddy-4g"
assert_eq "$(kokoro_runtime_go_env xray 8192)"  $'Environment=GOMEMLIMIT=4915MiB\nEnvironment=GOGC=200' "xray-8g"

# 2. Property invariant: combined xray + caddy GOMEMLIMIT <= 75% of host RAM and monotonic
extract_mib() { awk -F= '/^Environment=GOMEMLIMIT=/ { sub(/MiB$/, "", $3); print $3 }'; }
prev_x=0; prev_c=0
for ram in 256 384 460 512 513 640 768 1024 1025 1280 1536 2048 2049 2500 2712 3880 4096 4097 8192 16384; do
    x_mib="$(kokoro_runtime_go_env xray "$ram" | extract_mib)"
    c_mib="$(kokoro_runtime_go_env caddy "$ram" | extract_mib)"
    (( x_mib > 0 && c_mib > 0 && x_mib + c_mib <= ram * 75 / 100 )) || {
        printf 'FAIL [budget-%d]: xray=%s caddy=%s\n' "$ram" "$x_mib" "$c_mib" >&2
        exit 1
    }
    (( x_mib >= prev_x && c_mib >= prev_c )) || {
        printf 'FAIL [monotonic-%d]: xray=%s(prev=%s) caddy=%s(prev=%s)\n' "$ram" "$x_mib" "$prev_x" "$c_mib" "$prev_c" >&2
        exit 1
    }
    prev_x="$x_mib"
    prev_c="$c_mib"
done

# 3. Totality: reject invalid inputs explicitly
for bad in "" "0" "-128" "abc" "1024MiB"; do
    if kokoro_runtime_go_env xray "$bad" >/dev/null 2>&1; then
        printf 'FAIL: accepted invalid mem_mib=%q\n' "$bad" >&2
        exit 1
    fi
done
if kokoro_runtime_go_env bogus 1024 >/dev/null 2>&1; then
    echo "FAIL: accepted unknown service for go_env" >&2
    exit 1
fi
if kokoro_runtime_systemd_sandbox bogus >/dev/null 2>&1; then
    echo "FAIL: accepted unknown service for sandbox" >&2
    exit 1
fi

# 4. Sandbox directives: AF_NETLINK present, ReadWritePaths scoped to caddy only
xray_sb="$(kokoro_runtime_systemd_sandbox xray)"
caddy_sb="$(kokoro_runtime_systemd_sandbox caddy)"
grep -Fxq 'ProtectSystem=strict' <<<"$xray_sb"
grep -Fxq 'RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK' <<<"$xray_sb"
grep -Fxq 'MemoryDenyWriteExecute=true' <<<"$xray_sb"
grep -Fxq 'SystemCallErrorNumber=EPERM' <<<"$xray_sb"
grep -Fxq 'SystemCallErrorNumber=EPERM' <<<"$caddy_sb"
! grep -q '^ReadWritePaths=' <<<"$xray_sb"
grep -Fxq 'ReadWritePaths=/var/lib/kokoro-caddy' <<<"$caddy_sb"

# 5. Effect boundary test seam
assert_eq "$(KOKORO_RUNTIME_MEM_MIB=2048 kokoro_runtime_host_mem_mib)" "2048" "mem-seam"
if KOKORO_RUNTIME_MEM_MIB=invalid kokoro_runtime_host_mem_mib >/dev/null 2>&1; then
    echo "FAIL: accepted invalid KOKORO_RUNTIME_MEM_MIB" >&2
    exit 1
fi

echo "runtime-policy-test OK"
