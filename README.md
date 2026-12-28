# kokoro-xray

Lightweight shell manager for Xray edge/exit deployments on Debian and Ubuntu. Stores state in JSON, renders configs with `jq`, and validates before reloading services.

[English](README.md) | [日本語 (猫娘)](README.ja.md)

## Features

- **Edge single-node**: VLESS `raw` (Vision) or `xhttp`, over `reality`, `tls`, or `both`
- **XHTTP split & round-robin**: Separate upload/download legs and multi-path client balancing ([docs/xhttp-split.md](docs/xhttp-split.md), [docs/xhttp-round-robin.md](docs/xhttp-round-robin.md))
- **VLESS Reverse**: Inbound TCP+UDP port forwarding behind CGNAT/multi-NAT for qBittorrent and P2P ([docs/vless-reverse.md](docs/vless-reverse.md))
- **XDrive**: Zero-open-port transport relayed via S3/R2, Google Drive, or HTTP/WebDAV templates with VLESS Encryption ([docs/xdrive.md](docs/xdrive.md))
- **Hysteria2**: Optional parallel UDP inbound with port hopping and Salamander obfuscation
- **Edge + exit**: WireGuard tunnel between edge and exit, with optional Tor routing on the exit
- **Custom outbound proxy**: Optional authenticated SOCKS5 or HTTP CONNECT routing by domain, `geosite:`, `geoip:`, or preset

## Requirements

- Debian or Ubuntu with root access
- Open `443/tcp` on edge nodes (`80/tcp` as well when TLS ACME is enabled)
- Open Hysteria2 UDP ports when enabled (default `443,20000-20020/udp`) with a DNS-only domain
- Open exit UDP port for edge + exit (default `51820/udp`)
- Xray-core `v26.12.22` (pinned on server; `v26.11.9+` clients supported)

## Install & Update

Resolve the latest `main` commit SHA, download the bootstrap from that immutable
revision, and pass the same SHA to it:

```bash
commit="$(curl -fsSL -H 'Accept: application/vnd.github.sha' \
    https://api.github.com/repos/takashi728/kokoro-xray/commits/main)"
curl -fsSL "https://raw.githubusercontent.com/takashi728/kokoro-xray/${commit}/install.sh" \
    -o /tmp/kokoro-install.sh
sudo env KOKORO_REPO_COMMIT="$commit" bash /tmp/kokoro-install.sh
```

The installer verifies the staged repository matches `$commit` before activating `/opt/kokoro-xray`. To pin a specific reviewed revision instead, set `commit=<40-char-SHA>` manually.

Update an existing installation to the latest `main` commit (preserves `~/.kokoro-xray`):

```bash
sudo kokoro-xray update
sudo kokoro-xray apply
```

Apply config changes and reload services:

```bash
sudo kokoro-xray apply
```

Clean reinstall (replaces `/opt/kokoro-xray`, keeps `~/.kokoro-xray`):

```bash
sudo kokoro-xray reinstall
sudo kokoro-xray apply
```

## Quick Start

### Single edge

```bash
sudo kokoro-xray edge
sudo kokoro-xray apply
kokoro-xray link
kokoro-xray status
```

### Edge + exit

```bash
# On exit
sudo kokoro-xray exit

# On edge
sudo kokoro-xray edge
sudo kokoro-xray pair
sudo kokoro-xray apply

# Back on exit, paste edge peer info
sudo kokoro-xray pair
sudo kokoro-xray apply
```

## Transports & Protocols

### RAW / Vision (`raw`)

Default transport for new edge installs (`raw` + `reality`). Server uses `xtls-rprx-vision`; exported clients use `xtls-rprx-vision-udp443` to carry UDP/443 (QUIC).

- **`raw` + `reality`**: Xray listens directly on `:443` (or `:8443` behind Caddy L4 when combined with TLS or Hysteria2).
- **`raw` + `tls`**: Requires a DNS-only domain (A, AAAA, or both) pointing directly to the VPS. Uses `decryption: "none"` because Xray disallows VLESS payload encryption with protocol fallbacks.
- **`raw` + `both`**: Caddy L4 routes the REALITY SNI to `127.0.0.1:8443` and the direct TLS SNI to `127.0.0.1:8444`.

For `raw` + `tls`, unauthenticated HTTPS requests fall back through Caddy (`127.0.0.1:8080`) to a sandboxed, ephemeral PrivateBin container (`127.0.0.1:8081`, Podman, loopback-only). Caddy manages the Let's Encrypt HTTP-01 certificate and a systemd watcher restarts Xray on renewal.

### XHTTP (`xhttp`)

Choose `xhttp` during setup to support CDN proxying and split upload/download legs.

**Cloudflare setup:**

1. Create a **DNS-only** record pointing to your VPS.
2. Run `sudo kokoro-xray edge`, select `xhttp` and `tls`, enter the hostname, and verify HTTPS works.
3. Enable **Proxied** (orange cloud) with **Full (strict)** SSL/TLS. Add a **Bypass cache** rule for the hostname or XHTTP path only if another rule forces caching.

**Split upload/download & multi-path balancing:**

Split mode routes upload and download payloads over separate legs (`cdn-h2[=IP]`, `cdn-h3[=IP]`, `direct-h2=IP`, `direct-h3=IP`, `reality=IP`):

```bash
# Mixed REALITY + CDN backend (requires `both` mode with Caddy L4)
sudo kokoro-xray xhttp-split on
sudo kokoro-xray apply

# Optional dedicated CDN split subdomain
sudo kokoro-xray xhttp-split domain split.example.net
sudo kokoro-xray apply

# Export split profile (upload first, optional download second)
sudo kokoro-xray link --json xhttp-split cdn-h2 reality=2001:db8::42 > split.json

# Export combined HY2 + direct XHTTP + split XHTTP balancer (default: leastPing)
sudo kokoro-xray link --json round-robin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 > balanced.json
```

See [docs/xhttp-split.md](docs/xhttp-split.md) for the full leg matrix and Cloudflare DNS helper (`tools/cf-xhttp-dns.sh`), and [docs/xhttp-round-robin.md](docs/xhttp-round-robin.md) for balancing options.

### Hysteria2

Enable during `sudo kokoro-xray edge`. Runs alongside VLESS using:

- Let's Encrypt certificate managed by Caddy (with automatic Xray restart on renewal)
- UDP port hopping across `443,20000-20020` (single listener on the first port; `kokoro-hysteria-hop.service` redirects the remaining ports via NAT)
- Salamander obfuscation, aggressive BBR, and HTTP/3 masquerade proxying
- DNS-only domain (ordinary HTTP CDN proxies do not carry Hysteria2 UDP)

While Hysteria2 is enabled, Caddy disables its own HTTP/3 listener so Xray owns UDP `443`.

Optional Brutal congestion control bandwidth caps (defaults to `0` = auto/BBR; server `up` = max client download, server `down` = max client upload):

```bash
sudo kokoro-xray hysteria speed --up 1gbps --down 200mbps
sudo kokoro-xray apply
sudo kokoro-xray hysteria speed reset
```

### VLESS Encryption

New edge installs enable Xray-core VLESS Encryption (`xray vlessenc`, X25519-authenticated with post-quantum ephemeral key exchange). Existing nodes can toggle it at any time:

```bash
sudo kokoro-xray vless-encryption on
kokoro-xray link
```

Toggling encryption invalidates old client profiles; re-export links/JSON afterward.

## Client Export

| Profile | Command |
| --- | --- |
| Share URLs (QR with `--qr` in menu) | `kokoro-xray link` |
| REALITY Xray JSON | `kokoro-xray link --json reality` |
| TLS Xray JSON | `kokoro-xray link --json tls` |
| Hysteria2 Xray JSON (full hop range) | `kokoro-xray link --json hysteria` |
| XHTTP split Xray JSON | `kokoro-xray link --json xhttp-split <UP> [DOWN]` |
| VLESS Reverse (inbound TCP+UDP port forward) | Add `--reverse` (or `--reverse-port PORT`) to `reality`, `tls`, `xhttp-split`, or `xdrive` JSON |
| XDrive Xray JSON (zero-open-port cloud relay) | `kokoro-xray link --json xdrive` |
| Multi-path balancer JSON (HY2 + direct + split) | `kokoro-xray link --json round-robin <DIRECT_IP> <UP> <DOWN>` |
| Any JSON profile with Linux TUN mode | Add `--tun` (or `--tun-no-dns` without `systemd-resolved`) |

- `raw` exports as `type=tcp` in share URLs and `network: "raw"` in native Xray JSON.
- `hysteria2://` share URIs include `mport` (v2rayN), `port`/`mportHopInt` (Happ), and `upmbps`/`downmbps` when non-zero.
- Override Hysteria2 client Brutal speeds on export with `--down <SPEED> --up <SPEED>` (e.g. `kokoro-xray link --json hysteria --down 500 --up 100`, or with `link` / `round-robin`).
- Set `KOKORO_PUBLIC_ADDRESS` to override public IPv4 detection in exported REALITY profiles.
- **v2rayN desktop (Linux) TUN mode**: Import the `--tun` JSON as a **Custom** Xray config, keep v2rayN's built-in TUN toggle **off**, and run Xray with Linux TUN privileges (root/sudo or `CAP_NET_ADMIN`). Use `--tun-no-dns` on hosts without `systemd-resolved`.

## Custom Outbound Proxy

Configure an optional authenticated SOCKS5 or HTTP CONNECT proxy during setup or anytime via:

```bash
sudo kokoro-xray outbound-proxy
sudo kokoro-xray apply
```

Accepts comma-separated hostnames, `geosite:` lists, `geoip:` lists, or built-in presets:

- `preset:ecommerce`: TikTok (incl. TikTok Shop), YouTube, Instagram, Shopify
- `preset:ai`: OpenAI/ChatGPT, Anthropic/Claude, DeepSeek, Google Gemini, Perplexity

Matching TCP traffic routes through the custom proxy; matching UDP traffic is blocked. Credentials stay in `secrets.json` and are excluded from client exports. After enabling a preset on an edge node, re-export client JSON so client rules route those domains into the tunnel.

## REALITY Target Scan

```bash
kokoro-xray reality scan
kokoro-xray reality scan --domains github.com,www.wikipedia.org
kokoro-xray reality scan --apply
sudo kokoro-xray apply
```

The scanner resolves candidates from curated seeds (`data/reality-seeds.txt`), VPS PTR suffixes, the current SNI, and `--domains` / `--file`.

1. **Same-ASN preferred**: Queries RIPEstat for BGP origin ASNs. If one or more verified candidates share the VPS's announcing ASN, selection uses only the same-ASN pool (ranked by TLS handshake latency, then score).
2. **Closest non-CDN fallback**: If the VPS's ASN cannot be determined or no candidate shares it, selection automatically falls back to verified non-CDN candidates, picking randomly among the lowest-latency targets.
3. **Validation & rejections**: Every target must pass TLS 1.3, ALPN `h2`, certificate SAN verification, and redirect checks. The scanner rejects Apple/iCloud/Microsoft names, `.cn`/`.ru`/`.ir` TLDs, known CDN ASNs and CDN response headers, and any domain resolving to the VPS's own IP (`self-ip`).

Use `KOKORO_PUBLIC_ADDRESS` to override public IPv4 detection.

## Commands

| Command | Description |
| --- | --- |
| `edge [--keep-secrets]` | Install or update edge node |
| `exit [--keep-secrets]` | Install or update exit node |
| `apply` | Render, validate, and reload services |
| `pair` | Exchange edge/exit WireGuard peer info |
| `link [--json tls\|reality\|hysteria\|xhttp-split\|round-robin\|xdrive] [--up SPEED] [--down SPEED] [--tun]` | Print share links or Xray JSON profile |
| `hysteria speed [--up SPEED] [--down SPEED] \| reset` | Set or reset Hysteria2 Brutal speed caps |
| `xhttp-split on\|off\|domain NAME` | Toggle XHTTP split mode or set split domain |
| `reverse on [PORT]\|off\|port PORT\|rotate\|status` | Manage VLESS Reverse inbound TCP+UDP port forwarding |
| `xdrive s3\|google-drive\|template\|on\|off\|status` | Manage XDrive cloud-storage relay transport |
| `outbound-proxy` | Add, edit, or remove custom outbound proxy |
| `status` | Show service, config, and kernel CVE status |
| `validate` | Validate rendered configs |
| `geodata` | Update geo data files |
| `firewall status\|apply` | Show or re-apply UFW rules |
| `tune [--fast-dns] [--check]` | Apply or verify server-only TFO (`2`), BBR+fq, high-BDP buffers, NIC, and optional `1.1.1.1` DNS tuning |
| `reality scan [--apply\|--select]` | Probe and select REALITY target |
| `vless-encryption on\|off\|status` | Manage VLESS payload encryption |
| `tor on\|off` | Toggle exit-node Tor routing |
| `update [--commit COMMIT] [--force]` | Update `/opt/kokoro-xray` to the latest `main` commit (or specified SHA) |
| `reinstall [--commit COMMIT]` | Clean reinstall pinned commit, keeping state |

## Files

- Install dir: `/opt/kokoro-xray`
- Symlink: `/usr/local/bin/kokoro-xray`
- Config: `~/.kokoro-xray/config.json`
- Secrets: `~/.kokoro-xray/secrets.json`
- Xray config: `/usr/local/etc/xray/config.json`
- Caddyfile: `/etc/caddy/Caddyfile`
- Hysteria2 / RAW TLS certs: `/var/lib/kokoro-caddy/certificates/`

## Notes

- Xray-core (`v26.12.22`) and default Caddy binaries are verified against pinned SHA-256 digests (custom Caddy builds use a managed Go `1.26.12` toolchain under `/usr/local/kokoro-go` if distro Go is older).
- `xray.service` and `caddy.service` run with systemd sandboxing (`ProtectSystem=strict`, `PrivateTmp`, `PrivateDevices`, `MemoryDenyWriteExecute`, `SystemCallFilter=@system-service` with `EPERM`) and RAM-tiered Go GC limits (`GOMEMLIMIT` / `GOGC`, combined budget `<= 75%` of host RAM).
- `kokoro-xray status` checks Linux kernel CVE patch floors on both edge and exit nodes; `kokoro-xray tune` restricts TCP Fast Open to server-side only (`tcp_fastopen = 2`).
- Hosts with at most 2 CPUs and 4 GiB RAM automatically top up swap to match RAM size when needed.
- UFW defaults to deny incoming and allow outgoing when enabled.

## License

MIT
