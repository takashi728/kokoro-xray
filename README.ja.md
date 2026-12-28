# kokoro-xray

<p align="center">
  <img src="docs/img/kokoro-neko.jpg" alt="kokoro-xray" width="360">
</p>

Debian / Ubuntu 向けの軽量 Xray エッジ・エグジット管理ツールだにゃ〜。状態を JSON で保持し、`jq` で設定をレンダリング、検証後にリロードするにゃ。

[English](README.md) | [日本語 (猫娘)](README.ja.md)

## 機能

- **エッジ単一ノード**: VLESS `raw` (Vision) または `xhttp`（`reality` / `tls` / `both`）
- **XHTTP split & ラウンドロビン**: 上り・下り分離と複数経路バランシング（[docs/xhttp-split.md](docs/xhttp-split.md)、[docs/xhttp-round-robin.md](docs/xhttp-round-robin.md)）
- **VLESS Reverse**: CGNAT / 多段 NAT 下で qBittorrent などの TCP+UDP 着信ポート転送に対応（[docs/vless-reverse.md](docs/vless-reverse.md)）
- **XDrive**: S3/R2・Google Drive・HTTP/WebDAV テンプレート経由で受信ポート不要のゼロポートリレー（VLESS 暗号化必須、[docs/xdrive.md](docs/xdrive.md)）
- **Hysteria2**: UDP ポートホッピング＋Salamander 難読化の並列稼働（任意）
- **エッジ + エグジット**: WireGuard トンネル連携、エグジット側 Tor ルーティング（任意）
- **カスタム送信プロキシ**: ドメイン / `geosite:` / `geoip:` / プリセットで SOCKS5・HTTP CONNECT を振り分け（任意）

## 要件

- Debian または Ubuntu（root 権限）
- エッジノードで `443/tcp` を開放（TLS ACME 利用時は `80/tcp` も開放）
- Hysteria2 利用時は UDP ポート（デフォルト `443,20000-20020/udp`）と DNS-only ドメインを用意
- エッジ + エグジット利用時はエグジットの UDP ポート（デフォルト `51820/udp`）を開放
- Xray-core `v26.12.22`（サーバー固定版。クライアントは `v26.11.9` 以降対応）

## インストール・更新

`main` の最新コミット SHA を取得し、その不変リビジョンからブートストラップをダウンロードして同じ SHA を渡すにゃ:

```bash
commit="$(curl -fsSL -H 'Accept: application/vnd.github.sha' \
    https://api.github.com/repos/takashi728/kokoro-xray/commits/main)"
curl -fsSL "https://raw.githubusercontent.com/takashi728/kokoro-xray/${commit}/install.sh" \
    -o /tmp/kokoro-install.sh
sudo env KOKORO_REPO_COMMIT="$commit" bash /tmp/kokoro-install.sh
```

インストーラーは `/opt/kokoro-xray` を置き換える前にステージ済みリポジトリが `$commit` と一致するか検証するにゃ。特定のレビュー済みコミットに固定したい場合は、手動で `commit=<40文字のSHA>` を指定してねにゃ。

既存インストールを最新の `main` コミットへ更新するにゃ（`~/.kokoro-xray` は保持）:

```bash
sudo kokoro-xray update
sudo kokoro-xray apply
```

設定を反映してサービスをリロードするにゃ:

```bash
sudo kokoro-xray apply
```

クリーン再インストール（`/opt/kokoro-xray` を置き換え、`~/.kokoro-xray` は保持）:

```bash
sudo kokoro-xray reinstall
sudo kokoro-xray apply
```

## クイックスタート

### 単一エッジ

```bash
sudo kokoro-xray edge
sudo kokoro-xray apply
kokoro-xray link
kokoro-xray status
```

### エッジ + エグジット

```bash
# エグジット上で
sudo kokoro-xray exit

# エッジ上で
sudo kokoro-xray edge
sudo kokoro-xray pair
sudo kokoro-xray apply

# エグジットに戻り、エッジのピア情報を貼り付け
sudo kokoro-xray pair
sudo kokoro-xray apply
```

## トランスポートとプロトコル

### RAW / Vision (`raw`)

新規エッジ構築のデフォルト（`raw` + `reality`）だにゃ。サーバーは `xtls-rprx-vision`、クライアント出力は QUIC (UDP/443) 対応の `xtls-rprx-vision-udp443` を使うにゃ。

- **`raw` + `reality`**: Xray が `:443` を直接リッスン（TLS や Hysteria2 と併用時は Caddy L4 経由で `:8443`）。
- **`raw` + `tls`**: VPS を直接指す DNS-only ドメイン（A / AAAA）が必要にゃ。Xray の制限によりフォールバック併用時は `decryption: "none"` になるにゃ。
- **`raw` + `both`**: Caddy L4 が REALITY SNI を `127.0.0.1:8443`、TLS SNI を `127.0.0.1:8444` へ振り分けるにゃ。

`raw` + `tls` の通常 HTTPS アクセスは Caddy（`127.0.0.1:8080`）経由で Podman 上の軽量 PrivateBin コンテナ（`127.0.0.1:8081`、ループバック限定）へフォールバックするにゃ。

### XHTTP (`xhttp`)

CDN プロキシや上り・下り分離（split）を使う場合は `xhttp` を選ぶにゃ。

**Cloudflare セットアップ:**

1. VPS を指す **DNS-only** レコードを作成するにゃ。
2. `sudo kokoro-xray edge` で `xhttp` と `tls` を選び、HTTPS が通ることを確認するにゃ。
3. **Proxied**（オレンジ雲）と **Full (strict)** SSL/TLS を有効にするにゃ。他ルールがキャッシュを強制する場合のみ **Bypass cache** を追加するにゃ。

**上り・下り分離 (split) とマルチパスバランシング:**

上り・下りを別経路（`cdn-h2[=IP]`、`cdn-h3[=IP]`、`direct-h2=IP`、`direct-h3=IP`、`reality=IP`）に分けられるにゃ:

```bash
# REALITY + CDN 混在バックエンド（`both` モード + Caddy L4 が必要）
sudo kokoro-xray xhttp-split on
sudo kokoro-xray apply

# 任意の専用 split サブドメイン
sudo kokoro-xray xhttp-split domain split.example.net
sudo kokoro-xray apply

# split プロファイル出力（1 つ目が上り、2 つ目が下り）
sudo kokoro-xray link --json xhttp-split cdn-h2 reality=2001:db8::42 > split.json

# HY2 + direct XHTTP + split XHTTP の統合バランサ出力（デフォルト: leastPing）
sudo kokoro-xray link --json round-robin 192.0.2.42 cdn-h2 direct-h2=2001:db8::42 > balanced.json
```

経路マトリクスや Cloudflare DNS ヘルパー（`tools/cf-xhttp-dns.sh`）の詳細は [docs/xhttp-split.md](docs/xhttp-split.md)、バランシングの詳細は [docs/xhttp-round-robin.md](docs/xhttp-round-robin.md) を見てねにゃ。

### Hysteria2

`sudo kokoro-xray edge` の途中で有効化できるにゃ。Caddy が管理する Let's Encrypt 証明書、`443,20000-20020` の UDP ポートホッピング（`kokoro-hysteria-hop.service` で NAT リダイレクト）、Salamander 難読化、BBR (aggressive)、HTTP/3 マスカレードを使って VLESS と並列稼働するにゃ。Hysteria2 稼働中は Caddy 側の HTTP/3 を止めて Xray が UDP `443` を専有するにゃ。

Brutal 輻輳制御の帯域上限は任意で設定できるにゃ（デフォルト `0` = auto/BBR。サーバー `up` = クライアント最大下り、サーバー `down` = クライアント最大上り）:

```bash
sudo kokoro-xray hysteria speed --up 1gbps --down 200mbps
sudo kokoro-xray apply
sudo kokoro-xray hysteria speed reset
```

### VLESS 暗号化

新規エッジでは Xray-core の VLESS 暗号化（`xray vlessenc`、X25519 認証＋耐量子一時鍵交換）がデフォルト有効にゃ。既存ノードで切り替えた後はクライアントプロファイルを再出力してねにゃ:

```bash
sudo kokoro-xray vless-encryption on
kokoro-xray link
```

## クライアント出力

| プロファイル | コマンド |
| --- | --- |
| 共有リンク（メニューでは `--qr`） | `kokoro-xray link` |
| REALITY Xray JSON | `kokoro-xray link --json reality` |
| TLS Xray JSON | `kokoro-xray link --json tls` |
| Hysteria2 Xray JSON（全ホップ範囲） | `kokoro-xray link --json hysteria` |
| XHTTP split Xray JSON | `kokoro-xray link --json xhttp-split <UP> [DOWN]` |
| VLESS Reverse（TCP+UDP 着信ポート転送） | `reality` / `tls` / `xhttp-split` / `xdrive` の JSON 出力に `--reverse`（または `--reverse-port PORT`）を追加 |
| XDrive Xray JSON（受信ポート不要リレー） | `kokoro-xray link --json xdrive` |
| マルチパスバランサ JSON（HY2 + direct + split） | `kokoro-xray link --json round-robin <DIRECT_IP> <UP> <DOWN>` |
| Linux TUN モード付き JSON | 任意の `--json` に `--tun`（`systemd-resolved` なしは `--tun-no-dns`）を追加 |

- `raw` は共有 URL では `type=tcp`、ネイティブ JSON では `network: "raw"` として出力されるにゃ。
- `hysteria2://` URI には `mport`（v2rayN）、`port`/`mportHopInt`（Happ）、非ゼロ時は `upmbps`/`downmbps` が付くにゃ。
- 出力時に `--down <SPEED> --up <SPEED>` でクライアント側の Hysteria2 Brutal 速度を上書きできるにゃ（例: `kokoro-xray link --json hysteria --down 500 --up 100`。`link` や `round-robin` でも使えるにゃ）。
- `KOKORO_PUBLIC_ADDRESS` を指定すると REALITY 出力の公開 IPv4 検出を上書きできるにゃ。
- **v2rayN デスクトップ (Linux) での TUN モード**: `--tun` 付き JSON を **Custom** Xray 設定としてインポートし、v2rayN 側の TUN スイッチは **OFF** のまま、Xray に TUN 権限（root/sudo または `CAP_NET_ADMIN`）を与えて起動するにゃ。`systemd-resolved` がない環境では `--tun-no-dns` を使ってねにゃ。

## カスタム送信プロキシ

セットアップ中、または以下のコマンドで認証付き SOCKS5 / HTTP CONNECT プロキシを設定できるにゃ:

```bash
sudo kokoro-xray outbound-proxy
sudo kokoro-xray apply
```

カンマ区切りでドメイン、`geosite:`、`geoip:`、またはプリセットを指定できるにゃ:

- `preset:ecommerce`: TikTok (TikTok Shop 含む)、YouTube、Instagram、Shopify
- `preset:ai`: OpenAI/ChatGPT、Anthropic/Claude、DeepSeek、Google Gemini、Perplexity

一致した TCP はプロキシ経由、一致した UDP はブロックされるにゃ。認証情報は `secrets.json` のみに保存され、クライアント出力には含まれないにゃ。

## REALITY ターゲットスキャン

```bash
kokoro-xray reality scan
kokoro-xray reality scan --domains github.com,www.wikipedia.org
kokoro-xray reality scan --apply
sudo kokoro-xray apply
```

候補はシードリスト（`data/reality-seeds.txt`）、VPS の PTR サフィックス、現在の SNI、`--domains` / `--file` から収集するにゃ。

1. **同一 ASN 優先**: RIPEstat で BGP origin ASN を調べ、同一 ASN の検証済み候補があればその中から遅延・スコア順に選ぶにゃ。
2. **最寄りの非 CDN フォールバック**: VPS の ASN が取得できないか同一 ASN 候補が見つからない場合、自動で検証済みの非 CDN 候補へフォールバックし、低遅延の上位候補からランダムに選ぶにゃ。
3. **検証と除外**: TLS 1.3・ALPN `h2`・証明書 SAN・リダイレクトを確認し、Apple/iCloud/Microsoft、`.cn`/`.ru`/`.ir`、既知 CDN の ASN・レスポンスヘッダ、そして VPS 自身の IP を指すドメイン（`self-ip`）は除外するにゃ。

## コマンド

| コマンド | 説明 |
| --- | --- |
| `edge [--keep-secrets]` | エッジノードをインストールまたは更新 |
| `exit [--keep-secrets]` | エグジットノードをインストールまたは更新 |
| `apply` | 設定をレンダリング、検証し、サービスをリロード |
| `pair` | エッジ/エグジット間の WireGuard ピア情報を交換 |
| `link [--json tls\|reality\|hysteria\|xhttp-split\|round-robin\|xdrive] [--up SPEED] [--down SPEED] [--tun]` | 共有リンクまたは Xray JSON を出力 |
| `hysteria speed [--up SPEED] [--down SPEED] \| reset` | Hysteria2 の Brutal 帯域上限を設定・リセット |
| `xhttp-split on\|off\|domain NAME` | XHTTP split の切替・split ドメイン設定 |
| `reverse on [PORT]\|off\|port PORT\|rotate\|status` | VLESS Reverse（TCP+UDP 着信ポート転送）の管理 |
| `xdrive s3\|google-drive\|template\|on\|off\|status` | XDrive クラウドストレージ中継トランスポートの管理 |
| `outbound-proxy` | カスタム送信プロキシの追加・編集・削除 |
| `status` | サービス・設定・カーネル CVE の状態を表示 |
| `validate` | レンダリングされた設定を検証 |
| `geodata` | ジオデータファイルを更新 |
| `firewall status\|apply` | UFW の状態表示・ルール再適用 |
| `tune [--fast-dns] [--check]` | サーバー専用 TFO (`2`)・BBR+fq・高 BDP バッファ・NIC・任意 `1.1.1.1` DNS チューニング |
| `reality scan [--apply\|--select]` | REALITY ターゲットをプロブ・選択 |
| `vless-encryption on\|off\|status` | VLESS ペイロード暗号化の管理 |
| `tor on\|off` | エグジットノードの Tor ルーティング切替 |
| `update [--commit COMMIT] [--force]` | `/opt/kokoro-xray` を最新 `main` コミット（または指定 SHA）へ更新 |
| `reinstall [--commit COMMIT]` | 状態保持でピン留めコミットをクリーン再インストール |

## ファイル

- インストール先: `/opt/kokoro-xray`
- シンボリックリンク: `/usr/local/bin/kokoro-xray`
- 設定: `~/.kokoro-xray/config.json`
- シークレット: `~/.kokoro-xray/secrets.json`
- Xray 設定: `/usr/local/etc/xray/config.json`
- Caddyfile: `/etc/caddy/Caddyfile`
- Hysteria2 / RAW TLS 証明書: `/var/lib/kokoro-caddy/certificates/`

## 備考

- Xray-core（`v26.12.22`）とデフォルトの Caddy バイナリはピン留め SHA-256 ダイジェストで検証されるにゃ（カスタム Caddy 版のみソースからビルドし、ディストロの Go が古い場合は `/usr/local/kokoro-go` の管理版 Go `1.26.12` を使うにゃ）。
- `xray.service` と `caddy.service` は systemd サンドボックス（`ProtectSystem=strict`・`PrivateTmp`・`PrivateDevices`・`MemoryDenyWriteExecute`・`SystemCallFilter=@system-service` + `EPERM`）と RAM 階層別 Go GC 制限（`GOMEMLIMIT` / `GOGC`、合計でホスト RAM の 75% 以下）で稼働するにゃ。
- `kokoro-xray status` はエッジ・エグジット両ノードで Linux カーネルの CVE 修正下限をチェックし、`kokoro-xray tune` は TCP Fast Open をサーバー側のみ（`tcp_fastopen = 2`）に制限するにゃ。
- 2 CPU / 4 GiB RAM 以下の VPS では必要に応じて RAM 相当までスワップを自動確保するにゃ。
- UFW を有効化すると受信拒否・送信許可がデフォルトになるにゃ。

## ライセンス

MIT
