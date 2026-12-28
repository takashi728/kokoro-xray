# XDrive Transport (Zero-Open-Port Cloud Relay)

Requires **Xray-core `v26.12.22`** on the server (and `v26.12.22+` on clients), an `edge` node, and **VLESS Encryption** enabled (`sudo kokoro-xray vless-encryption on`).

XDrive carries multiplexed VLESS traffic over cloud object storage or WebDAV APIs instead of direct inbound TCP/UDP connections to your VPS. Both client and server make only **outbound HTTPS requests** to the storage provider — the server inbound (`XDRIVE_IN`) uses `"port": 1` as a placeholder and binds **zero listening sockets**.

## Placeholders Used in This Guide

Replace these placeholders with your own values before running commands:

| Placeholder | Meaning |
| --- | --- |
| `<S3_ENDPOINT>` | HTTPS S3-compatible API endpoint without credentials, query, or fragment (e.g. `https://<ACCOUNT_ID>.r2.cloudflarestorage.com`). |
| `<S3_BUCKET>` | Bucket name (letters, digits, `.`, `_`, `-`; no `/`). |
| `<S3_REGION>` | Bucket region (e.g. `auto` for R2, `us-west-000` for Backblaze B2, `us-east-1` for AWS S3). |
| `<REMOTE_FOLDER>` | Folder/key prefix inside the bucket or drive (no leading `/`, no `..`, default `kokoro-xdrive`). |
| `<TEMPLATE_FILE>` | Path to a JSON file defining `put`, `get`, `delete`, and `list` HTTP templates. |

## Architecture & Trade-Offs

- **Zero inbound ports**: Your VPS does not need an open XDrive port or inbound route from the client. Both ends poll and flush encrypted segments to the shared `<REMOTE_FOLDER>`.
- **Mandatory VLESS Encryption**: XDrive requires Xray-core VLESS Encryption (post-quantum ephemeral key exchange) so the storage provider only sees authenticated ciphertext blobs.
- **Latency trade-off**: Because traffic flows through HTTP PUT/GET/LIST polling, XDrive has noticeably higher latency and lower burst responsiveness than direct `raw`, `xhttp`, or `hysteria2`. Use it as a resilient fallback or when direct inbound reachability is blocked.
- **Multiplexing**: Normal forward profiles enable VLESS Multiplex (`maxInnerConns: 128`, `xudpMaxInnerConns: 128`, `xudpProxyUDP443: "allow"`). Xray rejects non-Mux/non-Reverse requests on XDrive inbounds.
- **Coexistence**: XDrive runs alongside `raw` or `xhttp` inbounds. `XDRIVE_IN` always sets client `flow: ""` even when the edge's primary transport is `raw` Vision.
- **Optional tuning** (in `~/.kokoro-xray/config.json` under `.inbound.xdrive`): `poll_interval_ms`, `max_poll_interval_ms`, `flush_interval_ms`, `segment_bytes`, and `concurrency`. Values `0` or `null` are omitted so Xray uses its defaults.

## Setup Recipes

### 1. S3-Compatible Storage (`s3`)

Works with **Cloudflare R2**, **Backblaze B2**, **AWS S3**, and **MinIO**.

```bash
export KOKORO_XDRIVE_ACCESS_KEY="<ACCESS_KEY_ID>"
export KOKORO_XDRIVE_SECRET_KEY="<SECRET_ACCESS_KEY>"
# Optional for temporary credentials:
# export KOKORO_XDRIVE_SESSION_TOKEN="<SESSION_TOKEN>"

sudo -E kokoro-xray xdrive s3 \
  --endpoint <S3_ENDPOINT> \
  --bucket <S3_BUCKET> \
  --region <S3_REGION> \
  --folder <REMOTE_FOLDER> \
  --path-style true \
  --alpn auto

sudo kokoro-xray apply
kokoro-xray xdrive status
```

If you omit the environment variables in an interactive terminal, `kokoro-xray` prompts with hidden input (`read -rs`).

Provider notes:
- **Cloudflare R2**: Endpoint `https://<ACCOUNT_ID>.r2.cloudflarestorage.com`, region `auto`, `--path-style true`. Check that your client network can reach `*.r2.cloudflarestorage.com`. Polling generates **Class A** (`LIST`/`PUT`) and **Class B** (`GET`) operations; raise `max_poll_interval_ms` for idle backoff to control billing/free-tier usage.
- **Backblaze B2**: Endpoint `https://s3.<REGION>.backblazeb2.com`, region `<REGION>`, `--path-style false` (or `true`).
- **AWS S3**: Endpoint `https://s3.<REGION>.amazonaws.com`, region `<REGION>`, `--path-style false`.
- **MinIO**: Use your MinIO HTTPS endpoint, `--path-style true`.

### 2. Google Drive (`google-drive`)

```bash
export KOKORO_XDRIVE_CLIENT_ID="<OAUTH_CLIENT_ID>"
export KOKORO_XDRIVE_CLIENT_SECRET="<OAUTH_CLIENT_SECRET>"
export KOKORO_XDRIVE_REFRESH_TOKEN="<OAUTH_REFRESH_TOKEN>"

sudo -E kokoro-xray xdrive google-drive \
  --folder <REMOTE_FOLDER> \
  --alpn h3

sudo kokoro-xray apply
kokoro-xray xdrive status
```

Use `--alpn auto` if HTTP/3 (QUIC/UDP 443) is blocked on your client network.

### 3. Custom HTTP Template (`template`, e.g. Nextcloud WebDAV)

Create `<TEMPLATE_FILE>` containing a JSON object with `put`, `get`, `delete`, and `list` request definitions:

```json
{
  "put": {
    "method": "PUT",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/{{name}}",
    "headers": { "Authorization": "Basic {{secret0}}" }
  },
  "get": {
    "method": "GET",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/{{name}}",
    "headers": { "Authorization": "Basic {{secret0}}" }
  },
  "delete": {
    "method": "DELETE",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/{{name}}",
    "headers": { "Authorization": "Basic {{secret0}}" }
  },
  "list": {
    "method": "PROPFIND",
    "url": "https://dav.example.org/remote.php/dav/files/user/{{folder}}/",
    "headers": { "Authorization": "Basic {{secret0}}", "Depth": "1" }
  }
}
```

Configure and apply:

```bash
export KOKORO_XDRIVE_SECRETS_JSON='["<BASE64_USER_PASS>"]'

sudo -E kokoro-xray xdrive template \
  --file <TEMPLATE_FILE> \
  --folder <REMOTE_FOLDER> \
  --alpn auto

sudo kokoro-xray apply
kokoro-xray xdrive status
```

### Enable, Disable, and Status

```bash
sudo kokoro-xray xdrive on
sudo kokoro-xray xdrive off
sudo kokoro-xray apply
kokoro-xray xdrive status
```

`kokoro-xray xdrive status` never prints secret values — it reports only `secrets: configured (N)` or `secrets: missing`.

## Client Export

Export a full native Xray client JSON profile (keep permissions owner-only with `umask 077`):

```bash
umask 077

# Standard XDrive client JSON (SOCKS5 on 127.0.0.1:10808, HTTP on 127.0.0.1:10809)
sudo kokoro-xray link --json xdrive > xdrive.json

# With Linux TUN mode (automatically resolves storage API domains directly)
sudo kokoro-xray link --json xdrive --tun > xdrive-tun.json

# With VLESS Reverse (strips multiplex on kokoro-reverse-bridge automatically)
sudo kokoro-xray link --json xdrive --reverse > xdrive-reverse.json
```

When `--tun` is enabled, `kokoro-xray` automatically adds the storage hostnames to the direct DNS bypass list:
- `s3`: hostname extracted from `.s3.endpoint`
- `google-drive`: `www.googleapis.com` and `oauth2.googleapis.com`
- `template`: hostnames extracted from `put.url`, `get.url`, `delete.url`, and `list.url`

### Importing into v2rayN

1. Open **v2rayN** (with Xray-core `v26.12.22+`).
2. Add a **Custom** configuration pointing to `xdrive.json` (or `xdrive-tun.json` / `xdrive-reverse.json`).
3. For `--tun` profiles on Linux, keep v2rayN's built-in TUN toggle **off** and run Xray with `CAP_NET_ADMIN` or root privileges. Use `--tun-no-dns` on hosts without `systemd-resolved`.

## Security Notes

- **Secret storage**: Storage API credentials live only in `~/.kokoro-xray/secrets.json` (mode `0600`). Exported client JSON profiles necessarily embed these credentials so the client can access the shared storage folder — protect exported JSON files accordingly (`umask 077` / `chmod 600`) and use a dedicated bucket/folder and scoped token.
- **No TLS certificates on `XDRIVE_IN`**: Because `XDRIVE_IN` acts as a polling client to the storage provider, it has no server TLS certificate block.
- **Offline test mode**: `service: "local"` is rejected unless `KOKORO_XDRIVE_ALLOW_LOCAL=1` is explicitly set (used only by automated offline CI tests).
