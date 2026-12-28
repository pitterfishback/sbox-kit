#!/usr/bin/env bash
# sbox-kit core/lib/config.sh - 从 profile.json 单向生成 sing-box config.json 与 systemd 服务

sb_cert_paths() {
  local mode cpath kpath
  mode="$(sb_get '.certs.mode' 'self_signed')"
  if [[ "$mode" == "custom" ]]; then
    cpath="$(sb_get '.certs.cert_path')"
    kpath="$(sb_get '.certs.key_path')"
    if [[ -f "$cpath" && -f "$kpath" ]]; then
      printf '%s|%s\n' "$cpath" "$kpath"
      return 0
    fi
  fi
  if [[ ! -f "$SBOX_CERTS_DIR/cert.pem" || ! -f "$SBOX_CERTS_DIR/private.key" ]]; then
    sb_gen_self_signed_cert "$(sb_get '.certs.sni' 'www.bing.com')"
  fi
  printf '%s|%s\n' "$SBOX_CERTS_DIR/cert.pem" "$SBOX_CERTS_DIR/private.key"
}

sb_render_config() {
  [[ -f "$SBOX_PROFILE" ]] || { sb_err "未找到 $SBOX_PROFILE"; return 1; }
  sb_ensure_dirs

  local cert_pair cert_path key_path
  cert_pair="$(sb_cert_paths)"
  cert_path="${cert_pair%%|*}"
  key_path="${cert_pair#*|}"

  local tmp_cfg
  tmp_cfg="$(mktemp "$SBOX_ETC_DIR/.config.XXXXXX")"

  "$JQ_BIN" --arg cert "$cert_path" --arg key "$key_path" '
    . as $p |
    ($p.auth.uuid) as $uuid |
    ($p.auth.password) as $pwd |
    ($p.certs.sni // "www.bing.com") as $csni |
    [
      (if ($p.protocols.vless.enabled // false) then {
        type: "vless",
        tag: "vless-sb",
        listen: "::",
        listen_port: ($p.protocols.vless.port | tonumber),
        users: [{ uuid: $uuid, flow: "xtls-rprx-vision" }],
        tls: {
          enabled: true,
          server_name: ($p.protocols.vless.sni // "www.apple.com"),
          reality: {
            enabled: true,
            handshake: {
              server: ($p.protocols.vless.sni // "www.apple.com"),
              server_port: 443
            },
            private_key: $p.auth.reality_private_key,
            short_id: [($p.auth.reality_short_id // "")]
          }
        }
      } else empty end),

      (if ($p.protocols.vmess.enabled // false) then {
        type: "vmess",
        tag: "vmess-sb",
        listen: "::",
        listen_port: ($p.protocols.vmess.port | tonumber),
        users: [{ uuid: $uuid, alterId: 0 }],
        transport: {
          type: "ws",
          path: ($p.protocols.vmess.ws_path // ("/" + $uuid + "-vm"))
        }
      } else empty end),

      (if ($p.protocols.hy2.enabled // false) then (
        {
          type: "hysteria2",
          tag: "hy2-sb",
          listen: "::",
          listen_port: ($p.protocols.hy2.port | tonumber),
          users: [{ password: $pwd }],
          ignore_client_bandwidth: false,
          tls: {
            enabled: true,
            alpn: ["h3"],
            certificate_path: $cert,
            key_path: $key
          }
        }
        + (if (($p.protocols.hy2.server_up_mbps // 0) | tonumber) > 0 then {
            up_mbps: ($p.protocols.hy2.server_up_mbps | tonumber),
            down_mbps: (($p.protocols.hy2.server_down_mbps // 100) | tonumber)
          } else {} end)
      ) else empty end),

      (if ($p.protocols.tuic5.enabled // false) then {
        type: "tuic",
        tag: "tuic5-sb",
        listen: "::",
        listen_port: ($p.protocols.tuic5.port | tonumber),
        users: [{ uuid: $uuid, password: $pwd }],
        congestion_control: "bbr",
        tls: {
          enabled: true,
          alpn: ["h3"],
          certificate_path: $cert,
          key_path: $key
        }
      } else empty end),

      (if ($p.protocols.anytls.enabled // false) then {
        type: "anytls",
        tag: "anytls-sb",
        listen: "::",
        listen_port: ($p.protocols.anytls.port | tonumber),
        users: [{ password: $pwd }],
        padding_scheme: [],
        tls: {
          enabled: true,
          certificate_path: $cert,
          key_path: $key
        }
      } else empty end)
    ] as $inbounds |
    ($p.host.outbound_strategy // (if ($p.host.ipv4_only // false) then "ipv4_only" else "default" end)) as $ostr |
    {
      log: { disabled: false, level: "warn", timestamp: true },
      inbounds: $inbounds,
      outbounds: [{ type: "direct", tag: "direct" }],
      route: {
        rules: (
          [{ action: "sniff" }]
          + (if ($ostr == "ipv4_only" or $ostr == "ipv6_only" or $ostr == "prefer_ipv4" or $ostr == "prefer_ipv6")
             then [{ action: "resolve", strategy: $ostr }]
             else [] end)
        ),
        final: "direct"
      }
    }
  ' "$SBOX_PROFILE" > "$tmp_cfg"

  # 交由已启用插件（official + custom）依次注入服务端配置（如 Argo 收口回环、分流规则等）
  sb_plugins_patch_config "$tmp_cfg"

  # 必须通过 sing-box check 语法校验才能落盘
  if [[ -x "$SING_BOX_BIN" ]]; then
    if ! "$SING_BOX_BIN" check -c "$tmp_cfg" >/dev/null 2>&1; then
      sb_err "sing-box 配置检查未通过！已保留原配置，错误详情如下："
      "$SING_BOX_BIN" check -c "$tmp_cfg" >&2 || true
      rm -f "$tmp_cfg"
      return 1
    fi
  fi

  sb_atomic_write "$tmp_cfg" "$SBOX_CONFIG" 600
  return 0
}

sb_write_singbox_service() {
  local low_mem
  low_mem="$(sb_get '.host.low_mem' 'false')"
  local unit_file="$SBOX_SYSTEMD_DIR/sing-box.service"
  local tmp
  tmp="$(mktemp /tmp/.sb-unit.XXXXXX)"

  if [[ "$low_mem" == "true" ]]; then
    cat > "$tmp" <<EOF
[Unit]
Description=sing-box service (sbox-kit)
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
User=root
NoNewPrivileges=yes
Environment="GOMEMLIMIT=40MiB"
ExecStart=${SING_BOX_BIN} run -c ${SBOX_CONFIG}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=5
LimitNOFILE=65535
MemoryHigh=56M

[Install]
WantedBy=multi-user.target
EOF
  else
    cat > "$tmp" <<EOF
[Unit]
Description=sing-box service (sbox-kit)
After=network-online.target nss-lookup.target nftables.service
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=/root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStartPre=/bin/sleep 2
ExecStart=${SING_BOX_BIN} run -c ${SBOX_CONFIG}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=5
Nice=-5
LimitNOFILE=infinity
MemoryLow=64M
MemorySwapMax=0

[Install]
WantedBy=multi-user.target
EOF
  fi

  # 清理历史遗留的同名 drop-in 防止重复参数冲突
  rm -rf "${SBOX_SYSTEMD_DIR}/sing-box.service.d"
  sb_atomic_write "$tmp" "$unit_file" 644
  systemctl daemon-reload
  systemctl enable sing-box.service >/dev/null 2>&1 || true
}

sb_apply_config() {
  local old_hash="" new_hash="" prev_bak=""
  if [[ -f "$SBOX_CONFIG" ]]; then
    old_hash="$(sha256sum "$SBOX_CONFIG" | awk '{print $1}')"
    prev_bak="$(mktemp "$SBOX_ETC_DIR/.config.prev.XXXXXX")"
    cp -f "$SBOX_CONFIG" "$prev_bak"
    chmod 600 "$prev_bak"
    trap "rm -f '${prev_bak}'; trap - RETURN" RETURN
  fi

  sb_render_config || return 1
  new_hash="$(sha256sum "$SBOX_CONFIG" | awk '{print $1}')"

  if [[ "$old_hash" != "$new_hash" ]] || ! systemctl is-active --quiet sing-box.service 2>/dev/null; then
    systemctl restart sing-box.service || true
    sleep 1
    if systemctl is-active --quiet sing-box.service 2>/dev/null; then
      sb_ok "sing-box 配置检查通过并已平滑生效"
    else
      sb_err "sing-box 启动失败！最近日志："
      journalctl -u sing-box -n 20 --no-pager >&2 || true
      if [[ -n "$prev_bak" && -f "$prev_bak" && "$old_hash" != "$new_hash" ]]; then
        sb_warn "正在自动回滚至上一次可用的 config.json..."
        sb_atomic_write "$prev_bak" "$SBOX_CONFIG" 600
        prev_bak=""
        systemctl restart sing-box.service || true
        sleep 1
        if systemctl is-active --quiet sing-box.service 2>/dev/null; then
          sb_warn "已回滚并恢复旧配置运行（请检查端口是否与其他程序冲突）。"
        else
          sb_err "回滚后 sing-box 仍未运行，请通过 [6] 服务维护排查日志。"
        fi
      fi
      return 1
    fi
  else
    sb_ok "sing-box 配置无变更，检查通过"
  fi
}
