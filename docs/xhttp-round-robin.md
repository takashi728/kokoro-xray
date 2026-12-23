# XHTTP and HY2 multi-path balancer

On an already configured XHTTP TLS edge with HY2 enabled, export a combined
client profile without restarting Xray or Caddy:

```bash
umask 077
sudo kokoro-xray link --json round-robin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 > balanced.json
```

Replace the example addresses with reachable VPS IPs. The first argument
selects the standalone direct H2 route in `stream-one` mode. The next two
arguments are the [split upload and download legs](xhttp-split.md#export-a-profile).
Use `cdn-h2=IP` to pin a measured Cloudflare address while preserving TLS SNI.
Append `--tun` (or `--tun-no-dns` without `systemd-resolved`) to enable native Linux TUN mode in the exported JSON.

By default the balancer uses **`leastPing`** so Xray's concurrent observatory
routes new connections to the fastest healthy path instead of sending a third
of all traffic to the slowest leg. Pass `--strategy roundRobin` when you want
strict rotation across healthy paths for comparison:

```bash
sudo kokoro-xray link --json round-robin --strategy roundRobin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 > round-robin.json
```

You can also combine three existing client exports directly:

```bash
umask 077
bash tools/xhttp-round-robin.sh direct-xhttp.json split-xhttp.json hy2.json > balanced.json
xray run -test -config balanced.json
```

The direct profile supplies the local SOCKS/HTTP listeners (with sniffing),
DNS, and policy. If all paths fail health checks, routing falls back to `BLOCK`.
The combined JSON contains credentials from all three inputs; keep it owner-only.

Run `bash tests/xhttp-round-robin.sh` for the export regression test, or
`KOKORO_TEST_ROUND_ROBIN_RUNTIME=true bash tests/xhttp-round-robin.sh` to
exercise live rotation and failover in a local Xray process.
