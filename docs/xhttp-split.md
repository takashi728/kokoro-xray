# XHTTP Split Upload and Download

Requires **Xray-core `v26.11.9+`** (`v26.12.22+` flat outbound `settings` supported) on both ends. Import the full custom Xray JSON in v2rayN or standalone Xray; ordinary share URLs cannot carry `downloadSettings`.

Split mode routes upload and download payloads over separate legs. Both legs require two-way reachability; if either fails, the session fails.

## Edge Setup

On a fresh edge, run `sudo kokoro-xray edge` and choose `xhttp`:

- **`tls`**: CDN legs only
- **`reality`**: direct REALITY legs only
- **`both`**: mixed CDN + REALITY legs

### Cloudflare Prerequisites

1. Issue the origin certificate with the TLS domain **DNS-only** first.
2. Enable **Proxied** (orange cloud) with **Full (strict)** SSL/TLS and keep **HTTP/2 to Origin** on.
3. For `cdn-h3`, enable [Cloudflare HTTP/3](https://developers.cloudflare.com/speed/optimization/protocol/http3/). HTTP/3 terminates at Cloudflare's edge — do not open UDP `443` at the origin for it. Keep a `cdn-h2` profile for networks that block UDP.

### Dedicated Split Subdomain (Optional)

Run the DNS helper from an operator machine against an active zone already using **Full (strict)**:

```bash
# 1. Create DNS-only A/AAAA record (operator machine)
bash tools/cf-xhttp-dns.sh prepare example.net split.example.net 192.0.2.42

# 2. Register the alias on the VPS without replacing TLS/HY2 domains
sudo kokoro-xray xhttp-split domain split.example.net
sudo kokoro-xray apply

# 3. Once Caddy serves a valid origin cert, enable proxying (operator machine)
bash tools/cf-xhttp-dns.sh proxy example.net split.example.net 192.0.2.42
```

`cf-xhttp-dns.sh` manages one A/AAAA record, verifies origin HTTPS before proxying, and refuses to overwrite unrelated records. To remove the alias on the VPS, run `sudo kokoro-xray xhttp-split domain ""` and `sudo kokoro-xray apply`.

### Mixed REALITY + TLS Backend

To combine `reality` and CDN legs, enable the shared XHTTP backend (requires `both` mode with Caddy L4 and distinct REALITY SNI, TLS, and HY2 domains):

```bash
sudo kokoro-xray xhttp-split on
sudo kokoro-xray apply
```

Both entrances route to the same loopback XHTTP listener (`127.0.0.1:8444`) with forwarded client IPs ignored. Existing TLS JSON remains compatible; **re-export REALITY JSON** afterward to pick up the shared padding settings. REALITY share URLs are disabled while split mode is on.

To revert, run `sudo kokoro-xray xhttp-split off && sudo kokoro-xray apply`, then re-export REALITY JSON. Turn split off before switching the edge to `raw` or a single-inbound mode.

## Export a Profile

```bash
umask 077
sudo kokoro-xray link --json xhttp-split cdn-h2 reality=2001:db8::42 > split.json
```

The first argument is **upload**, the second is **download** (omit the second for an unsplit baseline). Append `--tun` (or `--tun-no-dns` without `systemd-resolved`) to enable native Linux TUN mode in the exported JSON. Replace example IPs with reachable addresses and keep the output owner-only (it contains credentials).

### Leg Types

| Leg | Target & SNI/Host | XHTTP Mode |
| --- | --- | --- |
| `cdn-h2[=IP]` | Split domain if set, else TLS domain (`=IP` pins edge IP, keeps SNI/Host) | `auto` (`packet-up`, `scMinPostsIntervalMs: 1`) |
| `cdn-h3[=IP]` | Same as `cdn-h2` over HTTP/3 (ALPN `h3`) | `auto` (`packet-up`, `scMinPostsIntervalMs: 1`) |
| `direct-h2=IP` | Origin IP directly over TLS using the original TLS domain as SNI/Host | `stream-one` (unsplit) / `stream-up` (split upload) |
| `direct-h3=IP` | Origin IP directly over HTTP/3 (ALPN `h3`; requires origin `443/udp` open and HY2/`both` off) | `stream-one` (unsplit) / `stream-up` (split upload) |
| `reality=IP` | Origin IP directly (IPv4 or unbracketed IPv6 literal) | `auto` (`downloadSettings` strips uplink-only fields) |

All XHTTP exports use high-BDP XMUX defaults (`maxConcurrency: "8-16"`, `hKeepAlivePeriod: 30`), and Caddy enables `flush_interval -1` with 64 KiB `h2c` buffers on both primary and split sites.

### HTTP/3 (QUIC) Tuning

- **ALPN**: Xray activates HTTP/3 only when `tlsSettings.alpn` is exactly `["h3"]`.
- **High-BDP `quicParams`**: Every `cdn-h3` and `direct-h3` leg (including `downloadSettings`) sets `finalmask.quicParams` with `bbr` (`bbrProfile: "aggressive"`), 16 MiB stream / 40 MiB connection receive windows, and `keepAlivePeriod: 15`, omitting TCP-only `sockopt`.
- **Optional upload pacing (`--up`)**: Pass `--up <SPEED>` (e.g. `--up 100mbps`) to set `congestion: "force-brutal"` and `brutalUp` on the upload/single H3 leg. Download legs stay on `bbr` because XHTTP has no CC-RX negotiation (never use `"brutal"` on XHTTP H3 — Xray only accepts `bbr`, `reno`, or `force-brutal`).
- **Mode pairing**: `cdn-h3` stays on `packet-up` (`mode: "auto"`) for Cloudflare compatibility; `direct-h3=IP` uses `stream-one` (unsplit) or `stream-up` (split upload).
- **Origin UDP `443`**: Caddy serves origin HTTP/3 in `xhttp` + `tls` mode only when Hysteria2 is off; open `443/udp` via `firewall.extra_allow` if UFW is enabled. When Hysteria2 or Caddy L4 (`both` mode) is enabled, use `cdn-h3` instead of `direct-h3`.

### Route Selection Matrix

| Network condition | Arguments after `--json xhttp-split` |
| --- | --- |
| Direct v4 and v6 both poor | `cdn-h2`, compare `cdn-h3`, then `cdn-h2 cdn-h3` or `cdn-h3 cdn-h2` |
| Weak v4, strong v6 both ways | `reality=2001:db8::42` (keep `cdn-h2` / `cdn-h3` as fallback) |
| Usable v4 upload, strong v6 download | `reality=192.0.2.42 reality=2001:db8::42`, `cdn-h2 reality=2001:db8::42`, or `cdn-h3 reality=2001:db8::42` |
| Strong v6 upload, usable v4 download | `reality=2001:db8::42 reality=192.0.2.42`, `reality=2001:db8::42 cdn-h2`, or `reality=2001:db8::42 cdn-h3` |

For multi-path balancing across Hysteria2, direct XHTTP, and split XHTTP, see [xhttp-round-robin.md](xhttp-round-robin.md).

## Testing

```bash
XRAY_BIN=/path/to/xray bash tests/xhttp-split.sh
CADDY_BIN=/path/to/caddy bash tests/xhttp-split-integration.sh
```

`tests/xhttp-split.sh` validates rendered server configs and exported profile matrices. `tests/xhttp-split-integration.sh` runs a loopback payload test with Caddy L4, Node.js, and `curl` (HTTP/2 and HTTP/3).
