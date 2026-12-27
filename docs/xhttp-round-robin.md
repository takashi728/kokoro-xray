# XHTTP and HY2 Multi-Path Balancer

Combines three outbound paths — **Hysteria2**, standalone **direct XHTTP TLS H2** (`stream-one`), and **split XHTTP** — into a single client Xray JSON with automatic `observatory` health checking and failover.

Requires **Xray-core `v26.11.9+`** (`v26.12.22+` flat outbound `settings` supported) on the client. Import the output as a **full custom Xray JSON** — ordinary share URLs cannot represent balancers.

## Placeholders Used in This Guide

Replace these placeholders with your own values before running commands:

| Placeholder | Meaning |
| --- | --- |
| `<DIRECT_IP>` | Reachable public IPv4 or **unbracketed** IPv6 of your VPS (e.g. `2001:db8::42`, never `[2001:db8::42]`) for the standalone direct XHTTP TLS H2 path (`direct-h2=<DIRECT_IP>`, `stream-one`). |
| `<VPS_IPV4>` | Your VPS public IPv4 address. |
| `<VPS_IPV6>` | Your VPS public IPv6 address **without square brackets**. |
| `<CF_EDGE_IPV4>` | A reachable Cloudflare edge IPv4 address (standard Anycast or a measured low-latency Cloudflare IP). Pinning `=<IP>` on `cdn-h2` / `cdn-h3` locks IPv4 while keeping your TLS domain as SNI/Host. |
| `<CF_EDGE_IPV6>` | Same as `<CF_EDGE_IPV4>`, for IPv6 (unbracketed). Omitting `=<IP>` lets DNS resolve the domain; dual-stack clients may pick IPv6 automatically. |
| `<UP>` / `<DOWN>` | Upload and download legs for the split XHTTP path (`cdn-h2[=IP]`, `cdn-h3[=IP]`, `direct-h2=<IP>`, or `reality=<IP>`; see [Export a Profile](xhttp-split.md#export-a-profile)). |
| `<HY2_UP>` / `<HY2_DOWN>` | Optional Hysteria2 client Brutal upload/download speed caps (e.g. `100mbps`, `500mbps`, or `0` for BBR). |
| `<H3_UP>` | Optional XHTTP HTTP/3 `force-brutal` upload cap (~80–100% of real local upload; used in the manual combine workflow below). |

## Prerequisites

- Edge node configured with `transport: "xhttp"`, TLS enabled (`tls` or `both`), and **Hysteria2 enabled**.
- For any `cdn-h2` / `cdn-h3` leg: Cloudflare DNS record set to **Proxied** (orange cloud), SSL/TLS **Full (strict)**, **HTTP/2 to Origin** on, and **HTTP/3 (with QUIC)** enabled for `cdn-h3`.

| Split leg (`<UP>` + `<DOWN>`) | Required edge mode | Run `xhttp-split on`? |
| --- | --- | --- |
| Mixes `cdn-*` and `reality=<IP>` | `xhttp` + `both` | **Yes** (`sudo kokoro-xray xhttp-split on && sudo kokoro-xray apply`) |
| `cdn-*` + `direct-h2=<IP>` or `cdn-*` + `cdn-*` | `xhttp` + `tls` or `both` | No |

If you want a separate Cloudflare-proxied hostname for `cdn-*` legs instead of your primary TLS domain, see [Optional: Separate CDN Split Subdomain](xhttp-split.md#optional-separate-cdn-split-subdomain).

## Quick Export

```bash
umask 077
sudo kokoro-xray link --json round-robin \
  [--strategy leastPing|roundRobin] \
  [--up <HY2_UP>] [--down <HY2_DOWN>] \
  [--tun|--tun-no-dns] \
  <DIRECT_IP> <UP> <DOWN> > balanced.json
```

Positional arguments (in exact order):

1. `<DIRECT_IP>`: IPv4 or unbracketed IPv6 for the standalone direct XHTTP TLS H2 path (`direct-h2=<DIRECT_IP>`).
2. `<UP>`: Upload leg for the split XHTTP path.
3. `<DOWN>`: Download leg for the split XHTTP path.

Optional flags:

- `--strategy leastPing|roundRobin`: Defaults to `leastPing` (routes new connections to the lowest-latency healthy path). `roundRobin` rotates strictly across healthy paths.
- `--up <HY2_UP>` / `--down <HY2_DOWN>`: Overrides **Hysteria2** Brutal client upload/download speeds only.
- `--tun` / `--tun-no-dns`: Adds native Linux TUN inbound and DNS rules (`--tun-no-dns` skips `systemd-resolved` integration).

Keep `balanced.json` owner-only (`umask 077`); it contains credentials for all three paths.

### Common Recipes

**1. Default `leastPing` — IPv4 direct H2 + IPv4 Cloudflare H3 upload + IPv6 direct H2 download** (no `xhttp-split on` needed):

```bash
umask 077
sudo kokoro-xray link --json round-robin \
  <VPS_IPV4> \
  cdn-h3=<CF_EDGE_IPV4> \
  direct-h2=<VPS_IPV6> > balanced.json
```

**2. Mixed REALITY split** (requires `xhttp` + `both` and `xhttp-split on`):

```bash
umask 077
sudo kokoro-xray link --json round-robin \
  <VPS_IPV6> \
  cdn-h3=<CF_EDGE_IPV4> \
  reality=<VPS_IPV6> > balanced.json
```

**3. Strict `roundRobin` with Hysteria2 Brutal caps and Linux TUN mode**:

```bash
umask 077
sudo kokoro-xray link --json round-robin \
  --strategy roundRobin \
  --up <HY2_UP> \
  --down <HY2_DOWN> \
  --tun \
  <VPS_IPV4> \
  cdn-h2=<CF_EDGE_IPV4> \
  direct-h2=<VPS_IPV6> > balanced.json
```

## Balanced Paths and Failover

| Outbound Tag | Path |
| --- | --- |
| `kokoro-rr-hy2` | Hysteria2 (UDP port hopping + Salamander) |
| `kokoro-rr-direct` | Standalone direct XHTTP TLS H2 (`stream-one`) |
| `kokoro-rr-split` | Split XHTTP (`<UP>` + `<DOWN>`) |

- Xray's concurrent `observatory` probes all three tags every `30s` against `https://www.gstatic.com/generate_204`.
- **`leastPing`** (default) prefers the lowest-latency healthy leg instead of sending a third of traffic to the slowest leg.
- **`roundRobin`** rotates strictly across healthy legs.
- If all three paths fail health checks, routing fails closed to `BLOCK` (`fallbackTag: "BLOCK"`).

## HTTP/3 & `force-brutal` Notes

- **Use `cdn-h3`, not `direct-h3`**: Because Hysteria2 owns origin `443/udp`, Caddy disables origin HTTP/3 whenever HY2 is enabled. Use `cdn-h3` (HTTP/3 terminates at Cloudflare's edge) inside `round-robin` profiles.
- **`--up` / `--down` scope**: On `kokoro-xray link --json round-robin`, `--up` and `--down` configure **Hysteria2** only. To also set XHTTP H3 `force-brutal` upload pacing (`--up <H3_UP>`) on the split `cdn-h3` leg, use the manual combine workflow below.

## Combine Existing Exports Manually

Use this when you want independent flags on each path (for example, `force-brutal` on `cdn-h3` upload plus separate Brutal speeds on Hysteria2):

```bash
umask 077
sudo kokoro-xray link --json xhttp-split direct-h2=<DIRECT_IP> > direct-xhttp.json
sudo kokoro-xray link --json xhttp-split cdn-h3=<CF_EDGE_IPV4> direct-h2=<VPS_IPV6> --up <H3_UP> > split-xhttp.json
sudo kokoro-xray link --json hysteria --up <HY2_UP> --down <HY2_DOWN> > hy2.json

bash tools/xhttp-round-robin.sh [--strategy leastPing|roundRobin] \
  direct-xhttp.json split-xhttp.json hy2.json > balanced.json

xray run -test -config balanced.json
```

`direct-xhttp.json` supplies the local SOCKS/HTTP listeners (with sniffing), DNS, and policy. Keep all exported JSON files owner-only (`umask 077`).

## Importing & Testing

- **Client import**: Transfer `balanced.json` securely to your client device. In v2rayN, import it as a **Custom** Xray config (or run `xray run -c balanced.json`). With `--tun`, keep v2rayN's built-in TUN toggle **off** and run Xray with root or `CAP_NET_ADMIN`.

```bash
bash tests/xhttp-round-robin.sh
KOKORO_TEST_ROUND_ROBIN_RUNTIME=true XRAY_BIN=/path/to/xray bash tests/xhttp-round-robin.sh
```

The runtime test verifies live rotation, skipping an unhealthy leg, and blocking traffic when all legs are down.
