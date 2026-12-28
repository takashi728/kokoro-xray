#!/usr/bin/env bash
# kokoro-xray — VLESS share links + terminal QR

: "${KOKORO_ROOT:=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
source "${KOKORO_ROOT}/lib/common.sh"

kokoro_link_vless_encryption() {
    if [[ "${1:-}" == tls ]] && kokoro_raw_tls_enabled; then
        printf 'none\n'
        return 0
    fi
    if [[ "$(kokoro_cfg '.inbound.vless_encryption.enabled // false')" == "true" ]]; then
        kokoro_sec '.inbound.vless_encryption.encryption'
    else
        printf 'none\n'
    fi
}

kokoro_link_public_address() {
    if [[ -n "${KOKORO_PUBLIC_ADDRESS:-}" ]]; then
        printf '%s\n' "$KOKORO_PUBLIC_ADDRESS"
        return 0
    fi
    curl -4 -fsS --max-time 5 ifconfig.me 2>/dev/null || printf 'YOUR_VPS_IP\n'
}

kokoro_link_tls_url() {
    kokoro_ensure_state
    local uuid path mode cdn encryption
    mode="$(kokoro_cfg '.inbound.mode')"
    [[ "$mode" == "tls" || "$mode" == "both" ]] || return 0
    uuid="$(kokoro_sec '.inbound.uuid')"
    path="$(kokoro_sec '.inbound.xhttp_path')"
    cdn="$(kokoro_tls_domain)"
    encryption="$(kokoro_link_vless_encryption tls)"
    [[ -n "$cdn" && "$cdn" != "null" ]] || return 0
    if [[ "$(kokoro_cfg '.inbound.transport // "xhttp"')" == raw ]]; then
        printf 'vless://%s@%s:443?encryption=%s&security=tls&type=tcp&flow=xtls-rprx-vision-udp443&sni=%s&fp=chrome&alpn=h2%%2Chttp%%2F1.1#kokoro-raw-tls\n' \
            "$uuid" "$cdn" "$encryption" "$cdn"
        return 0
    fi
    printf 'vless://%s@%s:443?encryption=%s&security=tls&type=xhttp&path=%s&host=%s&sni=%s&fp=chrome&alpn=h2#kokoro-tls\n' \
        "$uuid" "$cdn" "$encryption" "$path" "$cdn" "$cdn"
}

kokoro_link_reality_url() {
    kokoro_ensure_state
    local uuid path sni pub sid mode host encryption transport
    mode="$(kokoro_cfg '.inbound.mode')"
    [[ "$mode" == "reality" || "$mode" == "both" ]] || return 0
    transport="$(kokoro_cfg '.inbound.transport // "xhttp"')"
    if [[ "$transport" == xhttp && "$(kokoro_cfg '.inbound.xhttp_split')" == true ]]; then
        return 0
    fi
    uuid="$(kokoro_sec '.inbound.uuid')"
    path="$(kokoro_sec '.inbound.xhttp_path')"
    sni="$(kokoro_cfg '.inbound.reality.server_names[0]')"
    pub="$(kokoro_sec '.inbound.reality.public_key')"
    sid="$(kokoro_sec '.inbound.reality.short_ids[0]')"
    encryption="$(kokoro_link_vless_encryption)"
    host="$(kokoro_link_public_address)"
    if [[ "$transport" == raw ]]; then
        [[ "$host" == *:* ]] && host="[$host]"
        printf 'vless://%s@%s:443?encryption=%s&security=reality&type=tcp&flow=xtls-rprx-vision-udp443&pbk=%s&fp=chrome&sni=%s&sid=%s#kokoro-raw-reality\n' \
            "$uuid" "$host" "$encryption" "$pub" "$sni" "$sid"
        return 0
    fi
    printf 'vless://%s@%s:443?encryption=%s&security=reality&type=xhttp&path=%s&pbk=%s&fp=chrome&sni=%s&sid=%s#kokoro-reality\n' \
        "$uuid" "$host" "$encryption" "$path" "$pub" "$sni" "$sid"
}

kokoro_link_hysteria_url() {
    kokoro_ensure_state
    [[ "$(kokoro_cfg '.inbound.hysteria.enabled // false')" == "true" ]] || return 0
    local auth obfs domain ports primary_port encoded_ports interval hop_interval up down speed_params=""
    auth="$(kokoro_sec '.inbound.hysteria.auth')"
    obfs="$(kokoro_sec '.inbound.hysteria.obfs_password')"
    domain="$(kokoro_cfg '.inbound.hysteria.domain')"
    ports="$(kokoro_cfg '.inbound.hysteria.ports' | tr -d '[:space:]')"
    primary_port="${ports%%,*}"
    primary_port="${primary_port%%-*}"
    encoded_ports="$(jq -rn --arg value "$ports" '$value | @uri')"
    interval="$(kokoro_cfg '.inbound.hysteria.hop_interval')"
    hop_interval="${interval%%-*}"
    # Invert server caps for client direction: server down = client up, server up = client down.
    up="${1:-}"
    down="${2:-}"
    [[ -n "$up" ]] || up="$(kokoro_cfg '.inbound.hysteria.down_mbps // 0')"
    [[ -n "$down" ]] || down="$(kokoro_cfg '.inbound.hysteria.up_mbps // 0')"
    (( up > 0 )) && speed_params+="&upmbps=${up}"
    (( down > 0 )) && speed_params+="&downmbps=${down}"
    [[ -n "$auth" && -n "$obfs" && -n "$domain" ]] || return 0
    printf 'hysteria2://%s@%s:%s/?obfs=salamander&obfs-password=%s&sni=%s&mport=%s&port=%s&mportHopInt=%s%s#kokoro-hysteria2\n' \
        "$auth" "$domain" "$primary_port" "$obfs" "$domain" \
        "$encoded_ports" "$encoded_ports" "$hop_interval" "$speed_params"
}

kokoro_link_hysteria_json() {
    kokoro_ensure_state
    [[ "$(kokoro_cfg '.inbound.hysteria.enabled // false')" == "true" ]] || return 1
    local auth obfs domain ports primary_port interval congestion profile up down
    auth="$(kokoro_sec '.inbound.hysteria.auth')"
    obfs="$(kokoro_sec '.inbound.hysteria.obfs_password')"
    domain="$(kokoro_cfg '.inbound.hysteria.domain')"
    ports="$(kokoro_cfg '.inbound.hysteria.ports' | tr -d '[:space:]')"
    primary_port="${ports%%,*}"
    primary_port="${primary_port%%-*}"
    interval="$(kokoro_cfg '.inbound.hysteria.hop_interval')"
    congestion="$(kokoro_cfg '.inbound.hysteria.congestion // "bbr"')"
    profile="$(kokoro_cfg '.inbound.hysteria.bbr_profile')"
    # Invert server caps for client direction: server down = client up, server up = client down.
    up="${1:-}"
    down="${2:-}"
    [[ -n "$up" ]] || up="$(kokoro_cfg '.inbound.hysteria.down_mbps // 0')"
    [[ -n "$down" ]] || down="$(kokoro_cfg '.inbound.hysteria.up_mbps // 0')"
    if (( up > 0 || down > 0 )) && [[ "$congestion" == "bbr" ]]; then
        congestion="brutal"
    fi
    [[ -n "$auth" && -n "$obfs" && -n "$domain" ]] || return 1

    jq -n \
        --arg auth "$auth" \
        --arg obfs "$obfs" \
        --arg domain "$domain" \
        --arg port "$primary_port" \
        --arg ports "$ports" \
        --arg interval "$interval" \
        --arg congestion "$congestion" \
        --arg profile "$profile" \
        --argjson up "$up" \
        --argjson down "$down" \
        '{
          log: { loglevel: "warning" },
          policy: {
            levels: {
              "0": {
                handshake: 4,
                connIdle: 300,
                bufferSize: 512
              }
            }
          },
          inbounds: [
            {
              tag: "socks-in",
              listen: "127.0.0.1",
              port: 10808,
              protocol: "socks",
              settings: { udp: true },
              sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }
            },
            {
              tag: "http-in",
              listen: "127.0.0.1",
              port: 10809,
              protocol: "http",
              sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }
            }
          ],
          outbounds: [
            {
              tag: "kokoro-hysteria2",
              protocol: "hysteria",
              settings: {
                version: 2,
                address: $domain,
                port: ($port | tonumber)
              },
              streamSettings: {
                method: "hysteria",
                network: "hysteria",
                security: "tls",
                tlsSettings: {
                  serverName: $domain,
                  minVersion: "1.3",
                  alpn: ["h3"],
                  fingerprint: "chrome"
                },
                hysteriaSettings: {
                  version: 2,
                  auth: $auth,
                  udpIdleTimeout: 60
                },
                finalmask: {
                  udp: [
                    {
                      type: "salamander",
                      settings: {
                        password: $obfs
                      }
                    },
                    {
                      type: "udphop",
                      settings: {
                        mode: "intervalremote",
                        interval: $interval,
                        remotePorts: $ports
                      }
                    }
                  ],
                  quicParams: ({
                    congestion: $congestion,
                    bbrProfile: $profile,
                    initStreamReceiveWindow: 16777216,
                    maxStreamReceiveWindow: 16777216,
                    initConnectionReceiveWindow: 41943040,
                    maxConnectionReceiveWindow: 41943040,
                    keepAlivePeriod: 15
                  } + (if $up > 0 then { brutalUp: "\($up) mbps" } else {} end)
                    + (if $down > 0 then { brutalDown: "\($down) mbps" } else {} end))
                }
              }
            }
          ],
          routing: {
            domainStrategy: "IPIfNonMatch",
            rules: [{ type: "field", network: "tcp,udp", outboundTag: "kokoro-hysteria2" }]
          }
        }'
}

kokoro_link_vless_json() {
    local address="$1" tag="$2" security="$3" server_name="$4"
    local public_key="$5" short_id="$6" path="$7" uuid="$8" encryption="$9"
    local alpn="${10:-h2}" xhttp_mode="${11:-auto}" h3_up_mbps="${12:-0}"
    [[ "$h3_up_mbps" =~ ^[0-9]+$ ]] || kokoro_die "invalid h3_up_mbps: $h3_up_mbps"

    jq -n \
        --slurpfile presets "${KOKORO_ROOT}/data/outbound-proxy-presets.json" \
        --argjson proxy_domains "$(kokoro_sec '.outbound_proxy.domains // []')" \
        --arg address "$address" \
        --arg tag "$tag" \
        --arg security "$security" \
        --arg server_name "$server_name" \
        --arg public_key "$public_key" \
        --arg short_id "$short_id" \
        --arg path "$path" \
        --arg uuid "$uuid" \
        --arg encryption "$encryption" \
        --arg alpn "$alpn" \
        --arg xhttp_mode "$xhttp_mode" \
        --argjson h3_up "$h3_up_mbps" \
        --argjson split "$(kokoro_cfg '.inbound.xhttp_split == true')" \
        --arg transport "$(kokoro_cfg '.inbound.transport // "xhttp"')" \
        '
          def xhttp_base_settings:
            {
              path: $path,
              xmux: {
                maxConcurrency: "8-16",
                hMaxRequestTimes: "600-900",
                hMaxReusableSecs: "1800-3000",
                hKeepAlivePeriod: 30
              }
            };

          def xhttp_settings:
            if $security == "tls" or $split then
              xhttp_base_settings + {
                host: $server_name,
                mode: $xhttp_mode,
                sessionIDTable: "Base62",
                sessionIDLength: "22-26",
                xPaddingKey: "v",
                xPaddingBytes: "16-96",
                xPaddingHeader: "Referer",
                xPaddingMethod: "tokenish",
                uplinkHTTPMethod: "POST",
                xPaddingObfsMode: true,
                xPaddingPlacement: "queryInHeader",
                scMaxEachPostBytes: 2000000,
                uplinkDataPlacement: "body",
                scMinPostsIntervalMs: 1
              }
            elif $security == "reality" then
              xhttp_base_settings
            else
              error("unsupported XHTTP client security: \($security)")
            end;

          def client_sockopt:
            {
              tcpKeepAliveIdle: 300,
              tcpKeepAliveInterval: 30
            };

          def h3_quic_params:
            {
              congestion: (if $h3_up > 0 then "force-brutal" else "bbr" end),
              bbrProfile: "aggressive",
              initStreamReceiveWindow: 16777216,
              maxStreamReceiveWindow: 16777216,
              initConnectionReceiveWindow: 41943040,
              maxConnectionReceiveWindow: 41943040,
              keepAlivePeriod: 15
            } + (if $h3_up > 0 then { brutalUp: "\($h3_up) mbps" } else {} end);

          def stream_settings:
            if $security == "tls" then
              {
                network: $transport,
                security: "tls",
                tlsSettings: {
                  serverName: $server_name,
                  minVersion: "1.3",
                  fingerprint: "chrome",
                  alpn: (if $transport == "raw" then ["h2", "http/1.1"] else [$alpn] end)
                }
              }
              + (if $transport == "xhttp" and $alpn == "h3" then
                   { finalmask: { quicParams: h3_quic_params } }
                 else
                   { sockopt: client_sockopt }
                 end)
              + (if $transport == "xhttp" then {xhttpSettings: xhttp_settings} else {} end)
            elif $security == "reality" then
              {
                network: $transport,
                security: "reality",
                realitySettings: {
                  serverName: $server_name,
                  fingerprint: "chrome",
                  publicKey: $public_key,
                  shortId: $short_id,
                  spiderX: "/"
                },
                sockopt: client_sockopt
              } + (if $transport == "xhttp" then {xhttpSettings: xhttp_settings} else {} end)
            else
              error("unsupported XHTTP client security: \($security)")
            end;

          def routing_rules: [
            {
              type: "field",
              domain: ["geosite:category-ads-all"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              domain: [
                "domain:dns.google",
                "domain:dns.google.com",
                "domain:doh.google",
                "domain:google-public-dns-a.google.com",
                "domain:google-public-dns-b.google.com"
              ],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              ip: [
                "8.8.8.8",
                "8.8.4.4",
                "2001:4860:4860::8888",
                "2001:4860:4860::8844"
              ],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              domain: [
                "geosite:google",
                "geosite:youtube",
                "domain:gmail.com",
                "domain:gemini.google.com",
                "domain:gemini.google",
                "domain:googleapis.cn",
                "domain:googleapis-cn.com",
                "domain:gstatic.cn",
                "domain:gstatic-cn.com"
              ],
              outboundTag: $tag
            },
            {
              type: "field",
              ip: ["geoip:private"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              domain: ["geosite:private"],
              outboundTag: "BLOCK"
            },
            (
              [$presets[0][][] | select(. as $domain | $proxy_domains | index($domain))] | unique |
              if length > 0 then {type: "field", domain: ., outboundTag: $tag} else empty end
            ),
            {
              type: "field",
              domain: [
                "geosite:cn",
                "geosite:geolocation-cn",
                "regexp:.*\\.ru$",
                "regexp:.*\\.su$",
                "regexp:.*\\.xn--p1ai$"
              ],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              ip: ["geoip:cn"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              ip: ["geoip:ru"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              network: "tcp,udp",
              outboundTag: $tag
            }
          ];

          {
            log: { loglevel: "warning" },
            policy: {
              levels: {
                "0": {
                  handshake: 4,
                  connIdle: 300,
                  bufferSize: 512
                }
              }
            },
            dns: {
              servers: ["https://cloudflare-dns.com/dns-query"],
              queryStrategy: "UseIP"
            },
            inbounds: [
              {
                tag: "socks-in",
                listen: "127.0.0.1",
                port: 10808,
                protocol: "socks",
                settings: { udp: true },
                sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }
              },
              {
                tag: "http-in",
                listen: "127.0.0.1",
                port: 10809,
                protocol: "http",
                sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }
              }
            ],
            outbounds: [
              {
                tag: $tag,
                protocol: "vless",
                settings: {
                  address: $address,
                  port: 443,
                  id: $uuid,
                  encryption: $encryption,
                  flow: (if $transport == "raw" then "xtls-rprx-vision-udp443" else "" end)
                },
                streamSettings: stream_settings
              },
              { tag: "DIRECT", protocol: "freedom" },
              { tag: "BLOCK", protocol: "blackhole" }
            ],
            routing: {
              domainStrategy: "IPIfNonMatch",
              rules: routing_rules
            }
          }
        '
}

kokoro_link_tls_json() {
    kokoro_ensure_state
    local uuid path mode cdn encryption address="${1:-}" alpn="${2:-h2}" xhttp_mode="${4:-auto}" h3_up_mbps="${5:-0}"
    mode="$(kokoro_cfg '.inbound.mode')"
    [[ "$mode" == "tls" || "$mode" == "both" ]] || return 1
    uuid="$(kokoro_sec '.inbound.uuid')"
    path="$(kokoro_sec '.inbound.xhttp_path')"
    cdn="${3:-$(kokoro_tls_domain)}"
    cdn="${cdn,,}"
    encryption="$(kokoro_link_vless_encryption tls)"
    [[ -n "$cdn" && "$cdn" != "null" ]] || return 1

    kokoro_link_vless_json "${address:-$cdn}" "kokoro-tls" "tls" "$cdn" "" "" \
        "$path" "$uuid" "$encryption" "$alpn" "$xhttp_mode" "$h3_up_mbps"
}

kokoro_link_reality_json() {
    kokoro_ensure_state
    local uuid path mode sni public_key short_id encryption address
    mode="$(kokoro_cfg '.inbound.mode')"
    [[ "$mode" == "reality" || "$mode" == "both" ]] || return 1
    uuid="$(kokoro_sec '.inbound.uuid')"
    path="$(kokoro_sec '.inbound.xhttp_path')"
    sni="$(kokoro_cfg '.inbound.reality.server_names[0]')"
    public_key="$(kokoro_sec '.inbound.reality.public_key')"
    short_id="$(kokoro_sec '.inbound.reality.short_ids[0]')"
    encryption="$(kokoro_link_vless_encryption)"
    address="${1:-}"
    [[ -n "$address" ]] || address="$(kokoro_link_public_address)"
    [[ -n "$uuid" && -n "$sni" && -n "$public_key" && -n "$short_id" ]] ||
        return 1
    [[ "$(kokoro_cfg '.inbound.transport // "xhttp"')" == raw || -n "$path" ]] || return 1

    kokoro_link_vless_json "$address" "kokoro-reality" "reality" "$sni" \
        "$public_key" "$short_id" "$path" "$uuid" "$encryption"
}

kokoro_link_xdrive_json() {
    kokoro_ensure_state
    [[ "$(kokoro_cfg '.role')" == "edge" ]] || return 1
    [[ "$(kokoro_cfg '.inbound.xdrive.enabled // false')" == "true" ]] || return 1
    [[ "$(kokoro_cfg '.inbound.vless_encryption.enabled // false')" == "true" ]] || return 1
    source "${KOKORO_ROOT}/lib/xdrive.sh"
    kokoro_xdrive_validate_config
    local uuid encryption
    uuid="$(kokoro_sec '.inbound.uuid')"
    encryption="$(kokoro_sec '.inbound.vless_encryption.encryption')"
    [[ -n "$uuid" && "$uuid" != "null" && -n "$encryption" && "$encryption" != "null" ]] || return 1

    jq -n \
        --slurpfile cfg "$KOKORO_CONFIG" \
        --slurpfile sec "$KOKORO_SECRETS" \
        --slurpfile presets "${KOKORO_ROOT}/data/outbound-proxy-presets.json" \
        --argjson proxy_domains "$(kokoro_sec '.outbound_proxy.domains // []')" \
        '
          def cfg: $cfg[0];
          def sec: $sec[0];
          def xdrive_service: cfg.inbound.xdrive.service;
          def xdrive_alpn: cfg.inbound.xdrive.alpn // "";
          def xdrive_settings:
            ({
              service: xdrive_service,
              remoteFolder: cfg.inbound.xdrive.remote_folder
            }
            + (if xdrive_service == "local" then {} else { secrets: (sec.inbound.xdrive.secrets // []) } end)
            + (if xdrive_service == "s3" then {
                 s3: {
                   endpoint: cfg.inbound.xdrive.s3.endpoint,
                   region: cfg.inbound.xdrive.s3.region,
                   bucket: cfg.inbound.xdrive.s3.bucket,
                   pathStyle: (if cfg.inbound.xdrive.s3.path_style == null then true else cfg.inbound.xdrive.s3.path_style end)
                 }
               } else {} end)
            + (if xdrive_service == "template" then { template: cfg.inbound.xdrive.template } else {} end)
            + (if (cfg.inbound.xdrive.poll_interval_ms // 0) > 0 then { pollIntervalMs: cfg.inbound.xdrive.poll_interval_ms } else {} end)
            + (if (cfg.inbound.xdrive.max_poll_interval_ms // 0) > 0 then { maxPollIntervalMs: cfg.inbound.xdrive.max_poll_interval_ms } else {} end)
            + (if (cfg.inbound.xdrive.flush_interval_ms // 0) > 0 then { flushIntervalMs: cfg.inbound.xdrive.flush_interval_ms } else {} end)
            + (if (cfg.inbound.xdrive.segment_bytes // 0) > 0 then { segmentBytes: cfg.inbound.xdrive.segment_bytes } else {} end)
            + (if (cfg.inbound.xdrive.concurrency // 0) > 0 then { concurrency: cfg.inbound.xdrive.concurrency } else {} end));

          def stream_settings:
            if xdrive_service == "local" then
              { network: "xdrive", security: "none", xdriveSettings: xdrive_settings }
            else
              {
                network: "xdrive",
                security: "tls",
                tlsSettings: ({ fingerprint: "chrome" } + (if xdrive_alpn == "h3" then { alpn: ["h3"] } else {} end)),
                xdriveSettings: xdrive_settings
              }
            end;

          def routing_rules: [
            {
              type: "field",
              domain: ["geosite:category-ads-all"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              domain: [
                "domain:dns.google",
                "domain:dns.google.com",
                "domain:doh.google",
                "domain:google-public-dns-a.google.com",
                "domain:google-public-dns-b.google.com"
              ],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              ip: [
                "8.8.8.8",
                "8.8.4.4",
                "2001:4860:4860::8888",
                "2001:4860:4860::8844"
              ],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              domain: [
                "geosite:google",
                "geosite:youtube",
                "domain:gmail.com",
                "domain:gemini.google.com",
                "domain:gemini.google",
                "domain:googleapis.cn",
                "domain:googleapis-cn.com",
                "domain:gstatic.cn",
                "domain:gstatic-cn.com"
              ],
              outboundTag: "kokoro-xdrive"
            },
            {
              type: "field",
              ip: ["geoip:private"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              domain: ["geosite:private"],
              outboundTag: "BLOCK"
            },
            (
              [$presets[0][][] | select(. as $domain | $proxy_domains | index($domain))] | unique |
              if length > 0 then {type: "field", domain: ., outboundTag: "kokoro-xdrive"} else empty end
            ),
            {
              type: "field",
              domain: [
                "geosite:cn",
                "geosite:geolocation-cn",
                "regexp:.*\\.ru$",
                "regexp:.*\\.su$",
                "regexp:.*\\.xn--p1ai$"
              ],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              ip: ["geoip:cn"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              ip: ["geoip:ru"],
              outboundTag: "BLOCK"
            },
            {
              type: "field",
              network: "tcp,udp",
              outboundTag: "kokoro-xdrive"
            }
          ];

          {
            log: { loglevel: "warning" },
            policy: {
              levels: {
                "0": {
                  handshake: 4,
                  connIdle: 300,
                  bufferSize: 512
                }
              }
            },
            dns: {
              servers: ["https://cloudflare-dns.com/dns-query"],
              queryStrategy: "UseIP"
            },
            inbounds: [
              {
                tag: "socks-in",
                listen: "127.0.0.1",
                port: 10808,
                protocol: "socks",
                settings: { udp: true },
                sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }
              },
              {
                tag: "http-in",
                listen: "127.0.0.1",
                port: 10809,
                protocol: "http",
                sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }
              }
            ],
            outbounds: [
              {
                tag: "kokoro-xdrive",
                protocol: "vless",
                settings: {
                  address: "127.0.0.1",
                  port: 443,
                  id: sec.inbound.uuid,
                  encryption: sec.inbound.vless_encryption.encryption,
                  flow: "",
                  multiplex: {
                    maxInnerConns: 128,
                    xudpMaxInnerConns: 128,
                    xudpProxyUDP443: "allow"
                  }
                },
                streamSettings: stream_settings
              },
              { tag: "DIRECT", protocol: "freedom" },
              { tag: "BLOCK", protocol: "blackhole" }
            ],
            routing: {
              domainStrategy: "IPIfNonMatch",
              rules: routing_rules
            }
          }
        '
}

kokoro_link_xhttp_leg() {
    local spec="$1" role="${2:-single}" h3_up_mbps="${3:-0}" kind="${1%%=*}" address="" xhttp_mode="auto" leg_h3_up=0
    case "$kind" in
        reality|direct-h2|direct-h3|cdn-h2|cdn-h3) ;;
        *) kokoro_die "unknown leg: $kind (use reality=IP, direct-h2=IP, direct-h3=IP, cdn-h2[=IP], or cdn-h3[=IP])" ;;
    esac
    [[ "$spec" != *=* ]] || address="${spec#*=}"
    if [[ "$kind" == reality || "$kind" == direct-h2 || "$kind" == direct-h3 || "$spec" == *=* ]]; then
        source "${KOKORO_ROOT}/lib/reality-asn.sh"
        kokoro_reality_ip_literal "$address" ||
            kokoro_die "use a literal IPv4 or unbracketed IPv6 address for $kind"
    fi
    [[ "$role" == "down" ]] || leg_h3_up="$h3_up_mbps"
    case "$kind" in
        reality) kokoro_link_reality_json "$address" || kokoro_die "REALITY profile is unavailable" ;;
        direct-h2|direct-h3)
            if [[ "$kind" == "direct-h3" ]]; then
                if [[ "$(kokoro_cfg '.inbound.hysteria.enabled // false')" == "true" || "$(kokoro_cfg '.inbound.mode')" == "both" ]]; then
                    kokoro_warn "Caddy disables origin HTTP/3 on :443 when Hysteria2 or both mode (Caddy L4) is active; use cdn-h3 or direct-h2 instead"
                fi
            fi
            # Direct origin TLS skips CDN buffering; use streaming instead of packet-up.
            case "$role" in
                single) xhttp_mode="stream-one" ;;
                up)     xhttp_mode="stream-up" ;;
                *)      xhttp_mode="auto" ;;
            esac
            kokoro_link_tls_json "$address" "${kind#direct-}" "" "$xhttp_mode" "$leg_h3_up" || kokoro_die "TLS profile is unavailable"
            ;;
        cdn-h2|cdn-h3)
            kokoro_link_tls_json "$address" "${kind#cdn-}" "$(kokoro_cfg '.inbound.tls.split_domain // ""')" "auto" "$leg_h3_up" ||
                kokoro_die "TLS profile is unavailable"
            ;;
    esac
}

kokoro_link_xhttp_split_json() {
    local h3_up=0
    if [[ "${1:-}" == "--up" ]]; then
        [[ $# -ge 2 ]] || kokoro_die "missing value for --up"
        h3_up="$(kokoro_hysteria_parse_mbps "$2")" ||
            kokoro_die "invalid --up speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
        shift 2
    fi
    [[ $# -ge 1 && $# -le 2 ]] ||
        kokoro_die "usage: kokoro-xray link --json xhttp-split [--up SPEED] UP [DOWN]"
    kokoro_ensure_state
    [[ "$(kokoro_cfg '.role == "edge" and .inbound.transport == "xhttp"')" == true ]] ||
        kokoro_die "XHTTP profiles require an XHTTP edge"
    [[ -n "$(kokoro_sec '.inbound.uuid')" && -n "$(kokoro_sec '.inbound.xhttp_path')" ]] ||
        kokoro_die "XHTTP credentials missing; finish edge setup first"
    local up down
    if [[ $# == 2 && ( "${1%%=*}" == reality || "${2%%=*}" == reality ) &&
          "${1%%=*}" != "${2%%=*}" ]]; then
        [[ "$(kokoro_cfg '.inbound.xhttp_split')" == true ]] ||
            kokoro_die "mixed legs require xhttp-split on, then apply"
        kokoro_xhttp_split_check
    fi
    if [[ $# == 1 ]]; then
        up="$(kokoro_link_xhttp_leg "$1" single "$h3_up")" || return 1
        printf '%s\n' "$up"
        return
    fi
    up="$(kokoro_link_xhttp_leg "$1" up "$h3_up")" || return 1
    down="$(kokoro_link_xhttp_leg "$2" down 0)" || return 1
    jq --slurpfile down <(printf '%s\n' "$down") '
        $down[0].outbounds[0] as $leg
        | .outbounds[0].streamSettings.xhttpSettings.downloadSettings = (
                ($leg.streamSettings | .xhttpSettings |= del(
                    .mode,
                    .uplinkHTTPMethod,
                    .scMaxEachPostBytes,
                    .scMinPostsIntervalMs,
                    .uplinkDataPlacement
                )) + ($leg.settings | {address, port})
            )
    ' <<<"$up"
}

kokoro_link_round_robin_json() {
    local strategy="leastPing" hy_up="" hy_down=""
    local -a pos=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --strategy)
                [[ $# -ge 2 ]] || kokoro_die "usage: kokoro-xray link --json round-robin [--strategy leastPing|roundRobin] [--up SPEED] [--down SPEED] DIRECT_IP UP DOWN"
                strategy="$2"
                shift 2
                ;;
            --up)
                [[ $# -ge 2 ]] || kokoro_die "missing value for --up"
                hy_up="$(kokoro_hysteria_parse_mbps "$2")" ||
                    kokoro_die "invalid --up speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                shift 2
                ;;
            --down)
                [[ $# -ge 2 ]] || kokoro_die "missing value for --down"
                hy_down="$(kokoro_hysteria_parse_mbps "$2")" ||
                    kokoro_die "invalid --down speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                shift 2
                ;;
            *) pos+=("$1"); shift ;;
        esac
    done
    [[ "${#pos[@]}" == 3 ]] ||
        kokoro_die "usage: kokoro-xray link --json round-robin [--strategy leastPing|roundRobin] [--up SPEED] [--down SPEED] DIRECT_IP UP DOWN"
    local direct split hy2
    hy2="$(kokoro_link_hysteria_json "$hy_up" "$hy_down")" ||
        kokoro_die "round robin requires an enabled Hysteria2 profile"
    direct="$(kokoro_link_xhttp_split_json "direct-h2=${pos[0]}")" || return 1
    split="$(kokoro_link_xhttp_split_json "${pos[1]}" "${pos[2]}")" || return 1
    bash "${KOKORO_ROOT}/tools/xhttp-round-robin.sh" --strategy "$strategy" \
        <(printf '%s\n' "$direct") <(printf '%s\n' "$split") <(printf '%s\n' "$hy2")
}

kokoro_link_qr_ensure() {
    command -v qrencode >/dev/null 2>&1 && return 0
    if [[ "${EUID}" -eq 0 ]]; then
        # shellcheck source=lib/os.sh
        source "${KOKORO_ROOT}/lib/os.sh"
        kokoro_pkg_install qrencode
        return 0
    fi
    kokoro_die "qrencode not found — install qrencode or run as root"
}

kokoro_link_qr() {
    local url="$1" label="$2"
    [[ -n "$url" ]] || return 0
    kokoro_link_qr_ensure
    echo "--- ${label} (scan with client app) ---"
    printf '%s' "$url" | qrencode -t ANSIUTF8 -m 2
    echo ""
}

kokoro_link_apply_tun() {
    local auto_dns="${1:-true}"
    [[ "$auto_dns" == "true" || "$auto_dns" == "false" ]] ||
        kokoro_die "invalid auto_dns flag: $auto_dns"
    jq --argjson auto_dns "$auto_dns" '
      def is_ip:
        test("^[0-9]+(\\.[0-9]+){3}$") or contains(":");
      def extract_host:
        select(type == "string" and length > 0)
        | try (capture("^https?://(?<h>[^/:?#]+)").h) catch empty;
      ([
        (.outbounds[]? | .settings.address),
        (.outbounds[]? | .streamSettings.xdriveSettings.s3.endpoint? | extract_host),
        (if any(.outbounds[]?; .streamSettings.xdriveSettings.service? == "google-drive") then
          "www.googleapis.com", "oauth2.googleapis.com"
         else empty end),
        (.outbounds[]? | .streamSettings.xdriveSettings.template? | objects | (.put?.url?, .get?.url?, .delete?.url?, .list?.url?) | extract_host),
        (.outbounds[]? | .streamSettings.xhttpSettings.downloadSettings.address)
      ] | map(select(type == "string" and length > 0 and (is_ip | not)) | ascii_downcase) | unique) as $server_domains
      | ($server_domains | map("full:" + .)) as $full_domains
      | .inbounds = [
          {
            tag: "tun-in",
            port: 0,
            protocol: "tun",
            settings: {
              name: "xray_tun",
              mtu: 1500,
              gateway: ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
              autoSystemRoutingTable: ["0.0.0.0/0", "::/0"],
              autoOutboundsInterface: "auto",
              autoSystemDnsToGateway: $auto_dns
            },
            sniffing: {
              enabled: true,
              destOverride: ["http", "tls", "quic"],
              routeOnly: true
            }
          }
        ] + (.inbounds // [])
      | .outbounds = (.outbounds // [])
        + (if any(.outbounds[]?; .tag == "DIRECT") then [] else [{tag: "DIRECT", protocol: "freedom"}] end)
        + (if any(.outbounds[]?; .tag == "BLOCK") then [] else [{tag: "BLOCK", protocol: "blackhole"}] end)
        + (if any(.outbounds[]?; .tag == "dns-out") then [] else [{tag: "dns-out", protocol: "dns"}] end)
      | .dns = {
          servers: (
            (if ($full_domains | length) > 0 then [
              {address: "https+local://1.1.1.1/dns-query", domains: $full_domains, skipFallback: true},
              {address: "223.5.5.5", domains: $full_domains, skipFallback: true}
            ] else [] end)
            + ["https://1.1.1.1/dns-query"]
          ),
          queryStrategy: "UseIP"
        }
      | .routing.rules = [
          {type: "field", inboundTag: ["tun-in"], port: 53, outboundTag: "dns-out"},
          {type: "field", inboundTag: ["tun-in"], ip: ["geoip:private"], outboundTag: "DIRECT"},
          {type: "field", inboundTag: ["tun-in"], domain: ["geosite:private"], outboundTag: "DIRECT"}
        ] + (.routing.rules // [])
    '
}

kokoro_link_apply_reverse() {
    local local_port="${1:-}" reverse_uuid="${2:-}"
    [[ "$local_port" =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$local_port >= 1 && 10#$local_port <= 65535 )) ||
        kokoro_die "invalid reverse local port: $local_port"
    [[ -n "$reverse_uuid" && "$reverse_uuid" != "null" ]] ||
        kokoro_die "missing inbound.reverse_uuid"
    jq --argjson port "$((10#$local_port))" --arg rev_uuid "$reverse_uuid" '
        if .outbounds[0].protocol != "vless" then
            error("VLESS reverse requires a VLESS outbound")
        else
            .
        end
        | (.outbounds[0]
            | .tag = "kokoro-reverse-bridge"
            | .settings.id = $rev_uuid
            | .settings.flow = (
                if ((.settings.flow // "") | startswith("xtls-rprx-vision")) then
                    "xtls-rprx-vision"
                else
                    ""
                end
              )
            | .settings |= del(.multiplex)
            | .settings.reverse = { tag: "REVERSE_IN" }
          ) as $bridge
        | .outbounds += [
            $bridge,
            {
              tag: "REVERSE_LOCAL",
              protocol: "freedom",
              settings: {
                redirect: "127.0.0.1:\($port)",
                firewall: [
                  {
                    action: "allow",
                    ip: ["127.0.0.1"],
                    port: $port
                  }
                ]
              }
            }
          ]
        | .routing.rules = [
            {
              type: "field",
              inboundTag: ["REVERSE_IN"],
              outboundTag: "REVERSE_LOCAL"
            }
          ] + (.routing.rules // [])
    '
}

kokoro_link_show() {
    local show_qr=false json_profile="" tun_mode=false tun_auto_dns=true profile_json=""
    local reverse_mode=false reverse_local_port="" rev_uuid="" main_uuid=""
    local hy_up="" hy_down=""
    local -a json_args=()
    local reality_url tls_url hysteria_url

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --qr) show_qr=true; shift ;;
            --tun) tun_mode=true; tun_auto_dns=true; shift ;;
            --tun-no-dns) tun_mode=true; tun_auto_dns=false; shift ;;
            --reverse) reverse_mode=true; shift ;;
            --reverse-port)
                [[ "${2:-}" =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#${2} >= 1 && 10#${2} <= 65535 )) ||
                    kokoro_die "invalid --reverse-port: ${2:-}"
                reverse_mode=true
                reverse_local_port="$((10#$2))"
                shift 2
                ;;
            --up)
                [[ $# -ge 2 ]] || kokoro_die "missing value for --up"
                hy_up="$(kokoro_hysteria_parse_mbps "$2")" ||
                    kokoro_die "invalid --up speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                shift 2
                ;;
            --down)
                [[ $# -ge 2 ]] || kokoro_die "missing value for --down"
                hy_down="$(kokoro_hysteria_parse_mbps "$2")" ||
                    kokoro_die "invalid --down speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                shift 2
                ;;
            --json)
                case "${2:-}" in
                    xhttp-split|round-robin)
                        json_profile="$2"
                        shift 2
                        while [[ $# -gt 0 ]]; do
                            case "$1" in
                                --tun) tun_mode=true; tun_auto_dns=true; shift ;;
                                --tun-no-dns) tun_mode=true; tun_auto_dns=false; shift ;;
                                --reverse) reverse_mode=true; shift ;;
                                --reverse-port)
                                    [[ "${2:-}" =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#${2} >= 1 && 10#${2} <= 65535 )) ||
                                        kokoro_die "invalid --reverse-port: ${2:-}"
                                    reverse_mode=true
                                    reverse_local_port="$((10#$2))"
                                    shift 2
                                    ;;
                                --up)
                                    [[ $# -ge 2 ]] || kokoro_die "missing value for --up"
                                    hy_up="$(kokoro_hysteria_parse_mbps "$2")" ||
                                        kokoro_die "invalid --up speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                                    shift 2
                                    ;;
                                --down)
                                    [[ $# -ge 2 ]] || kokoro_die "missing value for --down"
                                    hy_down="$(kokoro_hysteria_parse_mbps "$2")" ||
                                        kokoro_die "invalid --down speed: $2 (use 0, 100, 100mbps, 1gbps, ...)"
                                    shift 2
                                    ;;
                                *) json_args+=("$1"); shift ;;
                            esac
                        done
                        ;;
                    *)
                        if [[ $# -ge 2 && "${2:-}" != -* ]]; then
                            [[ "$2" == "tls" || "$2" == "reality" || "$2" == "hysteria" || "$2" == "xdrive" ]] ||
                                kokoro_die "unknown JSON profile: $2 (expected tls, reality, hysteria, or xdrive)"
                            json_profile="$2"
                            shift 2
                        else
                            json_profile="tls"
                            shift
                        fi
                        ;;
                esac
                ;;
            -h|--help)
                cat <<'EOF'
kokoro-xray link — proxy share URLs

Usage:
  kokoro-xray link [--up SPEED] [--down SPEED]
  kokoro-xray link --qr [--up SPEED] [--down SPEED]
  kokoro-xray link --json [tls|reality|hysteria|xdrive] [--up SPEED] [--down SPEED] [--tun|--tun-no-dns] [--reverse] [--reverse-port PORT]
  kokoro-xray link --json xhttp-split UP [DOWN] [--up SPEED] [--tun|--tun-no-dns] [--reverse] [--reverse-port PORT]
  kokoro-xray link --json round-robin [--strategy leastPing|roundRobin] [--up SPEED] [--down SPEED] DIRECT_IP UP DOWN [--tun|--tun-no-dns]

Options:
  --qr                    Print terminal QR codes (requires qrencode)
  --json [tls|reality|hysteria|xdrive]
                          Print a full Xray client JSON profile
  --up SPEED              Override HY2 client upload speed (or XHTTP H3 force-brutal upload)
  --down SPEED            Override Hysteria2 client download speed (Mbps, or 100m/1gbps/0)
  --tun                   Add native Linux TUN inbound + DNS rules to JSON export
  --tun-no-dns            Same as --tun with autoSystemDnsToGateway=false
  --reverse               Add VLESS Reverse bridge + loopback redirect (reality, tls, xhttp-split, xdrive)
  --reverse-port PORT     Local TCP+UDP port for --reverse (defaults to server reverse port)
  UP / DOWN               reality=IP, direct-h2=IP, direct-h3=IP, cdn-h2[=IP], or cdn-h3[=IP]
  DIRECT_IP               IPv4 or unbracketed IPv6 for the standalone direct H2 path
EOF
                return 0
                ;;
            *) kokoro_die "unknown option: $1 (try --help)" ;;
        esac
    done

    if [[ "$tun_mode" == "true" && -z "$json_profile" ]]; then
        kokoro_die "--tun requires --json"
    fi

    if [[ "$reverse_mode" == "true" ]]; then
        [[ -n "$json_profile" ]] || kokoro_die "--reverse requires --json"
        case "$json_profile" in
            reality|tls|xhttp-split|xdrive) ;;
            *) kokoro_die "--reverse supports reality, tls, xhttp-split, or xdrive JSON profiles" ;;
        esac
        kokoro_ensure_state
        rev_uuid="$(kokoro_sec '.inbound.reverse_uuid')"
        main_uuid="$(kokoro_sec '.inbound.uuid')"
        if [[ "$(kokoro_cfg '.inbound.reverse.enabled // false')" != "true" || -z "$rev_uuid" || "$rev_uuid" == "null" ]]; then
            kokoro_die "VLESS reverse is disabled; run: sudo kokoro-xray reverse on && sudo kokoro-xray apply"
        fi
        [[ "$rev_uuid" != "$main_uuid" ]] ||
            kokoro_die "inbound.reverse_uuid must differ from inbound.uuid"
        if [[ -z "$reverse_local_port" ]]; then
            reverse_local_port="$(kokoro_cfg '.inbound.reverse.port')"
        fi
        [[ "$reverse_local_port" =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$reverse_local_port >= 1 && 10#$reverse_local_port <= 65535 )) ||
            kokoro_die "invalid reverse local port: $reverse_local_port"
    fi

    case "$json_profile" in
        xhttp-split)
            local -a split_args=()
            [[ -n "$hy_up" ]] && split_args+=(--up "$hy_up")
            split_args+=("${json_args[@]}")
            profile_json="$(kokoro_link_xhttp_split_json "${split_args[@]}")" || return $?
            ;;
        round-robin)
            local -a rr_args=()
            [[ -n "$hy_up" ]] && rr_args+=(--up "$hy_up")
            [[ -n "$hy_down" ]] && rr_args+=(--down "$hy_down")
            rr_args+=("${json_args[@]}")
            profile_json="$(kokoro_link_round_robin_json "${rr_args[@]}")" || return $?
            ;;
        tls)
            profile_json="$(kokoro_link_tls_json)" ||
                kokoro_die "tls profile is unavailable for current mode"
            ;;
        reality)
            profile_json="$(kokoro_link_reality_json)" ||
                kokoro_die "reality profile is unavailable for current mode"
            ;;
        hysteria)
            profile_json="$(kokoro_link_hysteria_json "$hy_up" "$hy_down")" ||
                kokoro_die "hysteria profile is unavailable"
            ;;
        xdrive)
            profile_json="$(kokoro_link_xdrive_json)" ||
                kokoro_die "xdrive profile is unavailable"
            ;;
    esac

    if [[ -n "$json_profile" ]]; then
        if [[ "$tun_mode" == "true" ]]; then
            profile_json="$(printf '%s\n' "$profile_json" | kokoro_link_apply_tun "$tun_auto_dns")" || return $?
        fi
        if [[ "$reverse_mode" == "true" ]]; then
            profile_json="$(printf '%s\n' "$profile_json" | kokoro_link_apply_reverse "$reverse_local_port" "$rev_uuid")" || return $?
        fi
        printf '%s\n' "$profile_json"
        return 0
    fi

    reality_url="$(kokoro_link_reality_url)"
    tls_url="$(kokoro_link_tls_url)"
    hysteria_url="$(kokoro_link_hysteria_url "$hy_up" "$hy_down")"
    if [[ "$(kokoro_cfg '.inbound.xhttp_split')" == true ]]; then
        kokoro_warn "REALITY share URL unavailable in split mode; use link --json reality"
    fi

    [[ -n "$reality_url" || -n "$tls_url" || -n "$hysteria_url" ]] ||
        kokoro_die "no links for role/mode (edge required)"

    if [[ -n "$reality_url" ]]; then
        printf '%s\n' "$reality_url"
        [[ "$show_qr" == "true" ]] && kokoro_link_qr "$reality_url" "REALITY"
    fi

    if [[ -n "$tls_url" ]]; then
        printf '%s\n' "$tls_url"
        [[ "$show_qr" == "true" ]] && kokoro_link_qr "$tls_url" "TLS"
    fi

    if [[ -n "$hysteria_url" ]]; then
        printf '%s\n' "$hysteria_url"
        [[ "$show_qr" == "true" ]] && kokoro_link_qr "$hysteria_url" "HYSTERIA2"
    fi
}
