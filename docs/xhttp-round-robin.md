# XHTTP and HY2 Multi-Path Balancer

Combines Hysteria2, standalone direct XHTTP (`stream-one`), and split XHTTP into a single client Xray JSON with automatic health checking and failover.

## Prerequisites

- **Xray-core `v26.11.9+`** (`v26.12.22+` flat outbound `settings` supported) on the client
- An existing **XHTTP TLS** edge with **Hysteria2** enabled
- Import the full JSON as a custom Xray config (share URLs cannot represent balancers)

## Quick Export

```bash
umask 077
# Default strategy: leastPing (routes new connections to the fastest healthy path)
sudo kokoro-xray link --json round-robin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 > balanced.json

# Strict rotation across healthy paths
sudo kokoro-xray link --json round-robin --strategy roundRobin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 > round-robin.json
```

Replace the example addresses with reachable VPS IPs. The positional arguments are:

1. `DIRECT_IP`: IPv4 or unbracketed IPv6 for the standalone direct H2 path (`stream-one`)
2. `UP`: upload leg for the split XHTTP path
3. `DOWN`: download leg for the split XHTTP path

Use `cdn-h2=IP` or `cdn-h3=IP` to pin a measured Cloudflare address while keeping TLS SNI/Host. See [Export a Profile](xhttp-split.md#export-a-profile) for all leg types.

### Optional Flags

- **`--tun` / `--tun-no-dns`**: Enable native Linux TUN mode in the exported JSON (`--tun-no-dns` skips `systemd-resolved` integration).
- **`--up SPEED` / `--down SPEED`**: Override Hysteria2 Brutal client upload/download speeds (e.g. `--down 500mbps --up 100mbps`).

## Balanced Paths and Failover

| Outbound Tag | Path |
| --- | --- |
| `kokoro-rr-hy2` | Hysteria2 (UDP port hopping + Salamander) |
| `kokoro-rr-direct` | Direct XHTTP TLS H2 (`stream-one`) |
| `kokoro-rr-split` | Split XHTTP (`UP` + `DOWN`) |

- Xray's concurrent `observatory` probes all three tags every `30s` against `https://www.gstatic.com/generate_204`.
- **`leastPing`** (default) prefers the lowest-latency healthy leg instead of sending a third of traffic to the slowest leg.
- **`roundRobin`** rotates strictly across healthy legs.
- If all three paths fail health checks, routing fails closed to `BLOCK` (`fallbackTag: "BLOCK"`).

## HTTP/3 Note

Because Hysteria2 owns origin `443/udp` (Caddy disables origin HTTP/3 when HY2 is active), use **`cdn-h3`** (where HTTP/3 terminates at Cloudflare's edge) rather than `direct-h3` inside `round-robin` profiles.

## Combine Existing Exports Manually

```bash
umask 077
bash tools/xhttp-round-robin.sh [--strategy leastPing|roundRobin] direct-xhttp.json split-xhttp.json hy2.json > balanced.json
xray run -test -config balanced.json
```

The direct profile supplies local SOCKS/HTTP listeners (with sniffing), DNS, and policy. Keep the output owner-only (it contains credentials from all three inputs).

## Testing

```bash
bash tests/xhttp-round-robin.sh
KOKORO_TEST_ROUND_ROBIN_RUNTIME=true XRAY_BIN=/path/to/xray bash tests/xhttp-round-robin.sh
```

The runtime test verifies live rotation, skipping an unhealthy leg, and blocking traffic when all legs are down.
