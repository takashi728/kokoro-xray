# XHTTP Split Upload and Download

Requires **Xray-core `v26.11.9+`** (`v26.12.22+` flat outbound `settings` supported) on both server and client, and an edge node configured with `transport: "xhttp"`.

Split mode routes upload and download payloads over separate legs. Both legs require two-way reachability (the download leg still performs a handshake). Exported profiles must be imported as **full custom Xray JSON** — ordinary share URLs cannot carry `downloadSettings`.

## Placeholders Used in This Guide

Replace these placeholders with your own values before running commands:

| Placeholder | Meaning |
| --- | --- |
| `<VPS_IPV4>` | Your VPS public IPv4 address. |
| `<VPS_IPV6>` | Your VPS public IPv6 address **without square brackets** (e.g. `2001:db8::42`, never `[2001:db8::42]`). |
| `<CF_EDGE_IPV4>` | A reachable Cloudflare edge IPv4 address (standard Anycast or a measured low-latency Cloudflare IP). Pinning `=<IP>` on `cdn-h2` / `cdn-h3` forces IPv4 while keeping your TLS domain as SNI/Host. |
| `<CF_EDGE_IPV6>` | Same as `<CF_EDGE_IPV4>`, for IPv6 (unbracketed). Omitting `=<IP>` lets DNS resolve the domain; dual-stack clients may pick IPv6 automatically. |
| `<UP_SPEED>` | Client upload rate cap for HTTP/3 `force-brutal` (e.g. `80mbps`, `100mbps`). Set to ~80–100% of your real local upload bandwidth. |
| `<YOUR_ZONE>` | Only for the optional separate subdomain section: your Cloudflare zone apex domain (e.g. the root domain you manage in Cloudflare). |
| `<YOUR_SPLIT_HOST>` | Only for the optional separate subdomain section: any subdomain hostname you choose under `<YOUR_ZONE>` (no specific prefix is required). |

## Server Setup (One-Time)

First choose your leg combination and confirm your edge mode matches:

| Desired upload + download | Required edge mode | Run `xhttp-split on`? |
| --- | --- | --- |
| `cdn-*` + `reality=<IP>` (mixed CDN + REALITY) | `xhttp` + `both` | **Yes** (run `sudo kokoro-xray xhttp-split on && sudo kokoro-xray apply`) |
| `reality=<IP>` + `cdn-*` (mixed REALITY + CDN) | `xhttp` + `both` | **Yes** |
| `cdn-*` + `direct-h2=<IP>` or `cdn-*` + `cdn-*` | `xhttp` + `tls` or `both` | No |
| `reality=<IP>` + `reality=<IP>` | `xhttp` + `reality` or `both` | No |

When `xhttp-split on` is enabled (mixed mode only):

```bash
sudo kokoro-xray xhttp-split on
sudo kokoro-xray apply
```

Both REALITY and TLS entrances share the loopback XHTTP listener (`127.0.0.1:8444`) with forwarded client IPs ignored. Existing TLS JSON stays compatible; **re-export REALITY JSON** afterward to pick up shared padding settings. REALITY share URLs are disabled while split mode is on.

### Cloudflare Checklist (Required for `cdn-h2` / `cdn-h3`)

1. Issue the origin certificate while the TLS hostname is **DNS-only** first.
2. Switch the record to **Proxied** (orange cloud), set SSL/TLS to **Full (strict)**, and keep **HTTP/2 to Origin** enabled.
3. For `cdn-h3`, enable [Cloudflare HTTP/3 (with QUIC)](https://developers.cloudflare.com/speed/optimization/protocol/http3/). HTTP/3 terminates at Cloudflare's edge — do **not** open UDP `443` on your VPS for `cdn-h3`. Keep a `cdn-h2` profile as fallback for networks that block UDP.

## Export a Profile

```bash
umask 077
sudo kokoro-xray link --json xhttp-split <UP> [DOWN] [--up <UP_SPEED>] [--tun|--tun-no-dns] > split.json
```

- The **first** positional argument (`<UP>`) is the **upload** leg.
- The **second** positional argument (`[DOWN]`) is the **download** leg (omit it for an unsplit single-leg baseline).
- `--up <UP_SPEED>` enables `force-brutal` upload pacing on the upload (or single) HTTP/3 leg.
- `--tun` adds native Linux TUN inbound and DNS rules (`--tun-no-dns` on hosts without `systemd-resolved`).
- Keep `split.json` owner-only (`umask 077`); it contains credentials.

### Common Recipes

**1. IPv4 Cloudflare H3 (`force-brutal`) upload + direct IPv6 REALITY download** (mixed backend; requires `xhttp` + `both` and `xhttp-split on`):

```bash
umask 077
sudo kokoro-xray link --json xhttp-split \
  cdn-h3=<CF_EDGE_IPV4> \
  reality=<VPS_IPV6> \
  --up <UP_SPEED> > split.json
```

**2. IPv4 Cloudflare H3 (`force-brutal`) upload + direct IPv6 TLS H2 download** (works on `xhttp` + `tls` or `both`; no `xhttp-split on` needed):

```bash
umask 077
sudo kokoro-xray link --json xhttp-split \
  cdn-h3=<CF_EDGE_IPV4> \
  direct-h2=<VPS_IPV6> \
  --up <UP_SPEED> > split.json
```

**3. IPv4 Cloudflare H2 upload + direct IPv6 REALITY download** (no UDP required; mixed backend):

```bash
umask 077
sudo kokoro-xray link --json xhttp-split \
  cdn-h2=<CF_EDGE_IPV4> \
  reality=<VPS_IPV6> > split.json
```

**4. Direct REALITY IPv4 upload + direct REALITY IPv6 download** (no CDN required):

```bash
umask 077
sudo kokoro-xray link --json xhttp-split \
  reality=<VPS_IPV4> \
  reality=<VPS_IPV6> > split.json
```

**5. CDN-only split** (both legs through Cloudflare, no direct IP exposure):

```bash
umask 077
sudo kokoro-xray link --json xhttp-split cdn-h3 cdn-h2 --up <UP_SPEED> > split.json
```

### Leg Types

| Leg | Address / SNI / Host | XHTTP Mode |
| --- | --- | --- |
| `cdn-h2[=IP]` | Uses optional split domain if configured, otherwise your TLS domain. Pin `=IP` to lock IPv4/IPv6 while keeping SNI/Host. | `auto` (`packet-up`, `scMinPostsIntervalMs: 1`) |
| `cdn-h3[=IP]` | Same as `cdn-h2`, over HTTP/3 (`alpn: ["h3"]`). | `auto` (`packet-up`, `scMinPostsIntervalMs: 1`) |
| `direct-h2=<IP>` | Connects directly to `<IP>` over TLS using your primary TLS domain as SNI/Host. | `stream-one` (unsplit) / `stream-up` (split upload) |
| `direct-h3=<IP>` | Connects directly to `<IP>` over HTTP/3 (`alpn: ["h3"]`). See caveat below. | `stream-one` (unsplit) / `stream-up` (split upload) |
| `reality=<IP>` | Connects directly to `<IP>` (IPv4 or unbracketed IPv6 literal) using your REALITY SNI/keys. | `auto` (`downloadSettings` strips uplink-only fields) |

All XHTTP exports use high-BDP XMUX defaults (`maxConcurrency: "8-16"`, `hKeepAlivePeriod: 30`). Caddy sets `flush_interval -1` and 64 KiB `h2c` buffers on both primary and optional split sites.

## HTTP/3 (QUIC) & `force-brutal` Notes

- **ALPN**: Xray activates HTTP/3 only when `tlsSettings.alpn` is exactly `["h3"]`.
- **Default QUIC tuning**: Every `cdn-h3` and `direct-h3` leg (including `downloadSettings`) sets `finalmask.quicParams` with `bbr` (`bbrProfile: "aggressive"`), 16 MiB stream / 40 MiB connection receive windows, and `keepAlivePeriod: 15`, omitting TCP-only `sockopt`.
- **Upload pacing (`--up <UP_SPEED>`)**: Sets `congestion: "force-brutal"` and `brutalUp` **only on the upload (or single) H3 leg**. Download legs stay on `bbr` because XHTTP has no CC-RX negotiation (never set `"brutal"` manually — Xray accepts only `bbr`, `reno`, or `force-brutal`). Avoid setting `<UP_SPEED>` above your real local upload speed, or forced pacing will cause packet loss and stalls.
- **Origin `direct-h3=<IP>` caveat**: Caddy serves origin HTTP/3 only in `xhttp` + `tls` mode with Hysteria2 **off** (and `443/udp` allowed in `firewall.extra_allow` if UFW is on). When Hysteria2 or `both` mode (Caddy L4) is active, use `cdn-h3` or `direct-h2` instead.

## Optional: Separate CDN Split Subdomain

**Skip this section** if your existing TLS domain is already proxied on Cloudflare.

Use a dedicated hostname only when your primary TLS domain must stay DNS-only (for example, while also serving direct origin connections) and you want a separate Cloudflare-proxied hostname strictly for `cdn-h2` / `cdn-h3` legs. `<YOUR_SPLIT_HOST>` can be any subdomain you choose under `<YOUR_ZONE>`.

```bash
# 1. Create a DNS-only record for the extra hostname (run on your operator machine)
bash tools/cf-xhttp-dns.sh prepare <YOUR_ZONE> <YOUR_SPLIT_HOST> <VPS_IPV4>

# 2. Register the hostname on the VPS without replacing primary TLS/HY2 domains
sudo kokoro-xray xhttp-split domain <YOUR_SPLIT_HOST>
sudo kokoro-xray apply

# 3. After Caddy serves a valid origin certificate, enable Cloudflare proxying (operator machine)
bash tools/cf-xhttp-dns.sh proxy <YOUR_ZONE> <YOUR_SPLIT_HOST> <VPS_IPV4>
```

`tools/cf-xhttp-dns.sh` manages a single A/AAAA record, verifies origin HTTPS before turning on proxying, and refuses to overwrite unrelated records. To clear the alias on the VPS:

```bash
sudo kokoro-xray xhttp-split domain ""
sudo kokoro-xray apply
```

## Importing & Reverting

- **Client import**: Transfer `split.json` securely to your client device. In v2rayN, import it as a **Custom** Xray config (or run `xray run -c split.json` directly). For Linux native TUN mode with `--tun`, keep v2rayN's built-in TUN toggle **off** and run Xray with `CAP_NET_ADMIN` or root.
- **Multi-path balancing**: To balance across Hysteria2, direct XHTTP, and split XHTTP, see [xhttp-round-robin.md](xhttp-round-robin.md).
- **Revert mixed backend**: Run `sudo kokoro-xray xhttp-split off && sudo kokoro-xray apply`, then re-export REALITY JSON. Turn split off before switching the edge to `raw` or a single-inbound mode.

## Testing

```bash
XRAY_BIN=/path/to/xray bash tests/xhttp-split.sh
CADDY_BIN=/path/to/caddy bash tests/xhttp-split-integration.sh
```

`tests/xhttp-split.sh` validates rendered server configs and exported profile matrices. `tests/xhttp-split-integration.sh` runs a loopback payload test with Caddy L4, Node.js, and `curl` (HTTP/2 and HTTP/3).
