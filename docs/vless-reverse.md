# VLESS Reverse (Inbound Port Forwarding)

Requires **Xray-core `v26.12.22`** on the server (and `v26.12.22+` recommended on clients) and an `edge` node using `xhttp` or `raw` (Vision) over `reality`, `tls`, or `both`.

VLESS Reverse lets your client accept **inbound TCP and UDP connections** on a public port opened on the VPS — even behind CGNAT, ISP NAT, or double/multi-NAT routers. It is built for peer-to-peer workloads such as **qBittorrent** that need both outbound proxying and a reachable incoming listening port.

## Placeholders Used in This Guide

Replace these placeholders with your own values before running commands:

| Placeholder | Meaning |
| --- | --- |
| `<VPS_PUBLIC_IP>` | Public IPv4 (or IPv6) address of your edge VPS. |
| `<REVERSE_PORT>` | Public TCP+UDP port opened on the edge VPS (`1024..65535`, default `51413`). |
| `<LOCAL_PORT>` | Local TCP+UDP port your app (e.g. qBittorrent) listens on (`1..65535`, defaults to `<REVERSE_PORT>`). |

## How It Works

- A dedicated **`reverse_uuid`** (separate from your forward `inbound.uuid`) authenticates a reverse-only bridge client outbound (`kokoro-reverse-bridge`). Xray forbids reusing a reverse user for forward proxying.
- Your primary forward outbound (`kokoro-reality`, `kokoro-tls`, etc.) continues serving `socks-in` (`127.0.0.1:10808`, UDP enabled) and `http-in` (`127.0.0.1:10809`).
- On the VPS, a `dokodemo-door` inbound (`REVERSE_PUBLIC_IN`) listens on `0.0.0.0:<REVERSE_PORT>` (TCP+UDP) and routes incoming packets into the dynamically registered `REVERSE_OUT` reverse endpoint before `geoip:private` block rules.
- On the client, `REVERSE_IN` routes at rule `0` (before `geoip:private` and `--tun` rules) into `REVERSE_LOCAL` (`freedom` with `redirect: "127.0.0.1:<LOCAL_PORT>"` and an explicit loopback firewall allowlist for `127.0.0.1:<LOCAL_PORT>`).
- In `both` mode, both VLESS inbounds share the `REVERSE_OUT` endpoint tag safely.

## Server Setup

Enable VLESS Reverse on the edge node (default port `51413/tcp+udp`, or pass a custom port):

```bash
sudo kokoro-xray reverse on
# Or choose a custom port:
sudo kokoro-xray reverse on <REVERSE_PORT>

sudo kokoro-xray apply
kokoro-xray reverse status
```

Manage or rotate the reverse endpoint later:

```bash
sudo kokoro-xray reverse port <REVERSE_PORT>
sudo kokoro-xray reverse rotate   # invalidates old --reverse client JSON; re-export after apply
sudo kokoro-xray reverse off
sudo kokoro-xray apply
```

When UFW is enabled, `sudo kokoro-xray apply` automatically allows `<REVERSE_PORT>` (TCP+UDP) with comment `kokoro-reverse`. If you manage firewall rules externally (cloud security group, etc.), open `<REVERSE_PORT>/tcp` and `<REVERSE_PORT>/udp` manually.

Reserved ports (`80`, `443`, `8080`, `8081`, `8443`, `8444`, `8445`, `9050`), your SSH port, an active `multinode.exit_port`, and active Hysteria2 UDP port ranges are rejected automatically.

## Export a Client Profile

Export a full native Xray JSON profile with `--reverse` (keep permissions owner-only with `umask 077`):

```bash
umask 077

# RAW / Vision over REALITY or TLS
sudo kokoro-xray link --json reality --reverse > reverse-reality.json
sudo kokoro-xray link --json tls --reverse > reverse-tls.json

# XHTTP over REALITY, TLS, or split upload/download
sudo kokoro-xray link --json xhttp-split cdn-h2 reality=2001:db8::42 --reverse > reverse-split.json

# Forward VPS:<REVERSE_PORT> to a different local port <LOCAL_PORT>
sudo kokoro-xray link --json reality --reverse-port <LOCAL_PORT> > reverse-custom-port.json

# Combine with Linux TUN mode (REVERSE_IN -> REVERSE_LOCAL stays at routing rule 0)
sudo kokoro-xray link --json reality --reverse --tun > reverse-tun.json
```

Notes:
- `--reverse` is supported for `reality`, `tls`, and `xhttp-split` JSON profiles (not share URLs, `hysteria`, or `round-robin`).
- On `raw` (Vision), the cloned `kokoro-reverse-bridge` outbound automatically strips `-udp443` from `flow` (using `xtls-rprx-vision`), while the primary forward outbound keeps `xtls-rprx-vision-udp443`.
- After connecting, Xray waits ~2 seconds (`StartIntranet`) before establishing the first reverse carrier.

## qBittorrent Setup

1. Import the exported `--reverse` JSON into **v2rayN** (or another Xray-core `v26.12.22+` client) as a **Custom** Xray config and start it.
2. Open **qBittorrent → Tools → Options → Connection**:
   - **Port used for incoming connections**: set to `<LOCAL_PORT>` (matches `<REVERSE_PORT>` unless you used `--reverse-port`).
   - **Use UPnP / NAT-PMP port forwarding from my router**: **disable** (unchecked).
3. Under **Proxy Server**:
   - **Type**: `SOCKS5`
   - **Host**: `127.0.0.1`
   - **Port**: `10808`
   - Enable **Use proxy for peer connections** and **Use proxy for hostname lookups** (disable Authentication unless you added one).
4. Optional verification: check that incoming connections on `<VPS_PUBLIC_IP>:<REVERSE_PORT>` (TCP and UDP) reach qBittorrent, and qBittorrent's connection indicator turns green (connectable) after a few seconds.

## Security & Multinode Notes

- **Least privilege on loopback**: `REVERSE_LOCAL` includes an explicit `firewall` allowlist restricting reverse redirects strictly to `127.0.0.1:<LOCAL_PORT>`.
- **Separate credentials**: `inbound.reverse_uuid` is stored in `~/.kokoro-xray/secrets.json` and is never printed by `kokoro-xray reverse status`. Running `kokoro-xray reverse rotate` revokes previously exported reverse bridge configs without affecting forward UUIDs.
- **Public port exposure**: Anyone on the internet can send TCP/UDP packets to `<VPS_PUBLIC_IP>:<REVERSE_PORT>`, which are forwarded directly to `127.0.0.1:<LOCAL_PORT>`. Only run this for services intended to accept public peer connections (like BitTorrent), and pick an unprivileged port (`>= 1024`).
- **Multinode (`edge` + `exit`)**: VLESS Reverse listens on the **edge** VPS public IP, while normal outbound proxy traffic exits from the **exit** node IP. If you need trackers/peers to see the same IP for both inbound and outbound traffic, use a single-node `edge` deployment (or disable reverse on multinode edges).
