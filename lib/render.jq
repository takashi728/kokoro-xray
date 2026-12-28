# kokoro-xray declarative xray config renderer
# Usage: jq -f render.jq --slurpfile cfg config.json --slurpfile sec secrets.json

def cfg: $cfg[0];
def sec: $sec[0];
def mode: cfg.inbound.mode;
def transport: cfg.inbound.transport // "xhttp";
def raw: transport == "raw";
def flow: if raw then "xtls-rprx-vision" else "" end;
def reverse_enabled: cfg.inbound.reverse.enabled == true;
def reverse_port: cfg.inbound.reverse.port;
def vless_clients:
  [{ id: sec.inbound.uuid, flow: flow }]
  + (if reverse_enabled then [{
       id: sec.inbound.reverse_uuid,
       flow: flow,
       reverse: { tag: "REVERSE_OUT" }
     }] else [] end);
def reverse_public_inbound: {
  tag: "REVERSE_PUBLIC_IN",
  listen: "0.0.0.0",
  port: reverse_port,
  protocol: "dokodemo-door",
  settings: {
    address: "127.0.0.1",
    port: reverse_port,
    network: "tcp,udp"
  }
};
def reverse_routing_rules:
  if reverse_enabled then
    [{ type: "field", inboundTag: ["REVERSE_PUBLIC_IN"], outboundTag: "REVERSE_OUT" }]
  else [] end;
def role: cfg.role;
def hysteria_enabled: cfg.inbound.hysteria.enabled;
def outbound_proxy: sec.outbound_proxy;
def tls_domain_lower: (if raw then cfg.inbound.tls.domain else cfg.inbound.tls.cdn_domain end) // "" | ascii_downcase;
def hy_domain_lower: (cfg.inbound.hysteria.domain // "") | ascii_downcase;
def raw_tls_direct:
  raw and mode == "tls" and ((hysteria_enabled | not) or (tls_domain_lower != "" and tls_domain_lower == hy_domain_lower));
def vless_decryption:
  if cfg.inbound.vless_encryption.enabled
  then sec.inbound.vless_encryption.decryption
  else "none"
  end;

def xdrive_enabled: cfg.inbound.xdrive.enabled == true;
def xdrive_service: cfg.inbound.xdrive.service;
def xdrive_alpn: cfg.inbound.xdrive.alpn // "";
def xdrive_clients:
  [{ id: sec.inbound.uuid, flow: "" }]
  + (if reverse_enabled then [{
       id: sec.inbound.reverse_uuid,
       flow: "",
       reverse: { tag: "REVERSE_OUT" }
     }] else [] end);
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
def xdrive_stream_settings:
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
def xdrive_inbound: {
  tag: "XDRIVE_IN",
  port: 1,
  protocol: "vless",
  settings: {
    clients: xdrive_clients,
    decryption: vless_decryption
  },
  streamSettings: xdrive_stream_settings,
  sniffing: { enabled: true, destOverride: ["http", "tls", "quic"] }
};

def log_block: { log: { loglevel: "warning" } };

def policy_block: {
  policy: { levels: { "0": { handshake: 4, connIdle: 300, bufferSize: 512 } } }
};

def raw_public_sockopt: {
  tcpFastOpen: true,
  tcpKeepAliveIdle: 300,
  tcpKeepAliveInterval: 30
};
def direct_outbound_sockopt: {
  tcpKeepAliveIdle: 300,
  tcpKeepAliveInterval: 30
};

def reality_listen: if mode == "reality" and (hysteria_enabled | not) then "0.0.0.0" else "127.0.0.1" end;
def reality_port: if mode == "reality" and (hysteria_enabled | not) then 443 else 8443 end;
def tls_listen: if raw_tls_direct then "0.0.0.0" else "127.0.0.1" end;
def tls_port: if raw_tls_direct then 443 else 8444 end;
def reality_sockopt: if reality_listen == "127.0.0.1" then { trustedXForwardedFor: ["Kokoro-Trusted-XFF"] } else raw_public_sockopt end;
def tls_sockopt: { trustedXForwardedFor: ["Kokoro-Trusted-XFF"] };
def xhttp_split: cfg.inbound.xhttp_split == true;
def xhttp_base_settings: { path: sec.inbound.xhttp_path };
def xhttp_tls_settings: xhttp_base_settings + {
  mode: "auto",
  xPaddingKey: "v",
  xPaddingBytes: "16-96",
  xPaddingHeader: "Referer",
  xPaddingMethod: "tokenish",
  uplinkHTTPMethod: "POST",
  xPaddingObfsMode: true,
  xPaddingPlacement: "queryInHeader",
  scMaxEachPostBytes: 2000000,
  uplinkDataPlacement: "body",
  scMinPostsIntervalMs: 1,
  scMaxBufferedPosts: 128
};

def reality_inbound: {
  tag: (if raw then "REALITY_RAW_IN" else "REALITY_XHTTP_IN" end),
  listen: reality_listen,
  port: reality_port,
  protocol: "vless",
  settings: {
    clients: vless_clients,
    decryption: vless_decryption
  },
  streamSettings: ({
    network: transport,
    security: "reality",
    realitySettings: {
      show: false,
      dest: cfg.inbound.reality.dest,
      xver: 0,
      serverNames: cfg.inbound.reality.server_names,
      privateKey: sec.inbound.reality.private_key,
      shortIds: sec.inbound.reality.short_ids
    }
  } + (if raw then (if reality_listen == "0.0.0.0" then { sockopt: raw_public_sockopt } else {} end)
       else {xhttpSettings: xhttp_base_settings, sockopt: reality_sockopt} end)),
  sniffing: ({ enabled: true, destOverride: ["http", "tls", "quic"] }
    + if raw then {routeOnly: true} else {} end)
};

def reality_xhttp_bridge: reality_inbound
  | .tag = "REALITY_XHTTP_BRIDGE"
  | .streamSettings |= (del(.xhttpSettings, .sockopt) | .network = "raw")
  | .settings = {
      clients: [],
      decryption: "none",
      # The REALITY wrapper can report an empty ALPN even for XHTTP H2.
      fallbacks: [{dest: "127.0.0.1:8444", xver: 0}]
    }
  | del(.sniffing);

def tls_inbound: {
  tag: (if raw then "TLS_RAW_IN" else "TLS_XHTTP_IN" end),
  listen: tls_listen,
  port: tls_port,
  protocol: "vless",
  settings: ({
    clients: vless_clients,
    decryption: (if raw then "none" else vless_decryption end)
  } + (if raw then {fallbacks: [{dest: "127.0.0.1:8080", xver: 0}]} else {} end)),
  streamSettings: (if raw then ({
    network: "raw",
    security: "tls",
    tlsSettings: {
      minVersion: "1.3",
      alpn: ["h2", "http/1.1"],
      certificates: [{certificateFile: cfg.paths.tls_cert, keyFile: cfg.paths.tls_key}]
    }
  } + (if raw_tls_direct then { sockopt: raw_public_sockopt } else {} end)) else {
    network: transport,
    security: "none",
    xhttpSettings: xhttp_tls_settings,
    # The direct REALITY leg bypasses Caddy and must not be able to spoof XFF.
    sockopt: (if xhttp_split then {trustedXForwardedFor: []} else tls_sockopt end)
  } end),
  sniffing: ({ enabled: true, destOverride: ["http", "tls", "quic"] }
    + if raw then {routeOnly: true} else {} end)
};

def hysteria_inbound:
  (cfg.inbound.hysteria.up_mbps // 0) as $hy_up
  | (cfg.inbound.hysteria.down_mbps // 0) as $hy_down
  | (cfg.inbound.hysteria.congestion // "bbr") as $hy_congestion
  | (if ($hy_up > 0 or $hy_down > 0) and $hy_congestion == "bbr" then "brutal" else $hy_congestion end) as $eff_congestion
  | {
    tag: "HYSTERIA2_IN",
    listen: "0.0.0.0",
    port: (cfg.inbound.hysteria.ports | split(",")[0] | split("-")[0] | tonumber),
    protocol: "hysteria",
    settings: {
      version: 2,
      users: [{ auth: sec.inbound.hysteria.auth, level: 0 }]
    },
    streamSettings: {
      method: "hysteria",
      security: "tls",
      tlsSettings: {
        minVersion: "1.3",
        alpn: ["h3"],
        certificates: [{
          certificateFile: cfg.paths.hysteria_cert,
          keyFile: cfg.paths.hysteria_key
        }]
      },
      hysteriaSettings: {
        version: 2,
        udpIdleTimeout: 60,
        masquerade: {
          type: "proxy",
          url: "https://\(cfg.inbound.hysteria.masquerade)/",
          rewriteHost: true
        }
      },
      finalmask: {
        udp: [{
          type: "salamander",
          settings: {
            password: sec.inbound.hysteria.obfs_password
          }
        }],
        quicParams: ({
          congestion: $eff_congestion,
          bbrProfile: cfg.inbound.hysteria.bbr_profile,
          initStreamReceiveWindow: 16777216,
          maxStreamReceiveWindow: 16777216,
          initConnectionReceiveWindow: 41943040,
          maxConnectionReceiveWindow: 41943040
        }
        + (if $hy_up > 0 then { brutalUp: "\($hy_up) mbps" } else {} end)
        + (if $hy_down > 0 then { brutalDown: "\($hy_down) mbps" } else {} end))
      }
    },
    sniffing: { enabled: true, destOverride: ["http", "tls", "quic"] }
  };

def base_outbounds: [
  { tag: "DIRECT", protocol: "freedom", streamSettings: { sockopt: direct_outbound_sockopt } },
  { tag: "BLOCK", protocol: "blackhole" }
];

def custom_proxy_outbounds:
  if outbound_proxy == null then []
  else outbound_proxy as $p
    | if (["socks", "http"] | index($p.protocol)) == null
         or ($p.address | type != "string" or length == 0)
         or ($p.port | type != "number" or . < 1 or . > 65535 or floor != .)
         or ($p.user | type != "string" or length == 0)
         or ($p.pass | type != "string" or length == 0)
         or ($p.domains | type != "array" or length == 0 or any(type != "string" or length == 0))
      then error("invalid custom outbound proxy settings")
      else [{
        tag: "CUSTOM_PROXY", protocol: $p.protocol,
        settings: ($p | {address, port, user, pass})
      }] end
  end;

def custom_proxy_rules:
  (outbound_proxy.domains // []) as $selectors |
  [$selectors[] | select(startswith("geoip:") | not)
    | if startswith("geosite:") then . else "domain:" + . end] as $domains |
  [$selectors[] | select(startswith("geoip:"))] as $ips |
  [ (if $domains != [] then {domain: $domains} else empty end),
    (if $ips != [] then {ip: $ips} else empty end)
    | . + {type: "field", network: "tcp", outboundTag: "CUSTOM_PROXY"},
      . + {type: "field", network: "udp", outboundTag: "BLOCK"} ];

# The fallback network rule would match a hostname before IPIfNonMatch resolves it.
def proxy_domain_strategy:
  if any(outbound_proxy.domains[]?; startswith("geoip:")) then "IPOnDemand" else "IPIfNonMatch" end;

def exit_tor_outbound: if cfg.tor.enabled then
  [{ tag: "TOR", protocol: "socks", settings: { address: "127.0.0.1", port: cfg.tor.socks_port } }]
else [] end;

def wg_outbound: if cfg.multinode.enabled then
  [{
    tag: "WG_TO_EXIT",
    protocol: "wireguard",
    settings: {
      secretKey: sec.multinode.edge_wg_privkey,
      address: ["\((cfg.multinode.local_wg_ip))/32"],
      peers: [{
        publicKey: cfg.multinode.peer_exit_pubkey,
        endpoint: "\(cfg.multinode.exit_ip):\(cfg.multinode.exit_port)",
        allowedIPs: ["0.0.0.0/0", "::/0"]
      }]
    }
  } + if cfg.multinode.finalmask then
    { streamSettings: { finalmask: { udp: [{ type: "mkcp-legacy", settings: { header: "wireguard" } }] } } }
  else {} end]
else [] end;

# Single-node: allow Google (incl. .cn) before CN/RU blocks
def google_direct_rules: [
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
    outboundTag: "DIRECT"
  }
];

def single_node_block_rules: [
  { type: "field", ip: ["geoip:private"], outboundTag: "BLOCK" },
  { type: "field", domain: ["geosite:private"], outboundTag: "BLOCK" },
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
  { type: "field", ip: ["geoip:cn"], outboundTag: "BLOCK" },
  { type: "field", ip: ["geoip:ru"], outboundTag: "BLOCK" }
];

def exit_tor_rules: if cfg.tor.enabled then
  [{ type: "field", domain: ["regexp:\\.onion$"], outboundTag: "TOR" }]
else [] end;

def edge_single_routing: {
  domainStrategy: proxy_domain_strategy,
  rules: (reverse_routing_rules + custom_proxy_rules + google_direct_rules + single_node_block_rules + [
    { type: "field", network: "tcp,udp", outboundTag: "DIRECT" }
  ])
};

def edge_multinode_routing: {
  domainStrategy: proxy_domain_strategy,
  rules: (reverse_routing_rules + custom_proxy_rules + [
    { type: "field", network: "tcp,udp", outboundTag: "WG_TO_EXIT" }
  ])
};

def edge_routing: if cfg.multinode.enabled then edge_multinode_routing else edge_single_routing end;

def edge_inbounds:
  (if xhttp_split then [reality_xhttp_bridge]
   elif mode == "reality" or mode == "both" then [reality_inbound] else [] end)
  + (if mode == "tls" or mode == "both" then [tls_inbound] else [] end)
  + (if hysteria_enabled then [hysteria_inbound] else [] end)
  + (if reverse_enabled then [reverse_public_inbound] else [] end)
  + (if xdrive_enabled then [xdrive_inbound] else [] end);

def edge_config: log_block + {
  inbounds: edge_inbounds,
  outbounds: (base_outbounds + wg_outbound + custom_proxy_outbounds),
  routing: edge_routing,
  policy: policy_block.policy
};

def exit_inbound: {
  tag: "WG_EXIT_IN",
  listen: "0.0.0.0",
  port: cfg.multinode.exit_port,
  protocol: "wireguard",
  settings: {
    secretKey: sec.multinode.exit_wg_privkey,
    mtu: 1420,
    peers: [{
      publicKey: cfg.multinode.peer_edge_pubkey,
      allowedIPs: ["\((cfg.multinode.peer_wg_ip))/32"]
    }]
  }
} + if cfg.multinode.finalmask then
  { streamSettings: { finalmask: { udp: [{ type: "mkcp-legacy", settings: { header: "wireguard" } }] } } }
else {} end;

def exit_config: log_block + {
  inbounds: [exit_inbound + (if outbound_proxy == null then {} else {
    sniffing: {enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true}
  } end)],
  outbounds: (base_outbounds + exit_tor_outbound + custom_proxy_outbounds),
  routing: {
    domainStrategy: proxy_domain_strategy,
    rules: (exit_tor_rules + custom_proxy_rules + [
      { type: "field", ip: ["geoip:private"], outboundTag: "BLOCK" },
      { type: "field", network: "tcp,udp", outboundTag: "DIRECT" }
    ])
  },
  policy: policy_block.policy
};

if role == "edge" then edge_config
elif role == "exit" then exit_config
else error("unknown role: \(role)")
end
