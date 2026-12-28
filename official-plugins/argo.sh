#!/usr/bin/env bash
# official-plugins/argo.sh - Cloudflare Argo 隧道与优选 IP 插件
PLUGIN_API="1"
PLUGIN_ID="argo"
PLUGIN_NAME="Argo 优选"
PLUGIN_DESC="通过 Cloudflare Argo 隧道提供 443 加密节点，支持一键换优选 IP/域名，开启后自动把 VMess 转为仅本机内部使用。"
PLUGIN_KEY="a"

ARGO_BIN="${SBOX_BIN_DIR}/cloudflared"
ARGO_META="${SBOX_DATA_DIR}/argo.json"
ARGO_ENV="${SBOX_DATA_DIR}/argo.env"

_argo_ver() {
  if [[ -x "$ARGO_BIN" ]]; then
    "$ARGO_BIN" --version 2>/dev/null | awk '{print $3; exit}'
  else
    echo "未安装"
  fi
}

_argo_download_bin() {
  local ver="${1:-}"
  local arch url tmp_bin
  arch="$(sb_arch)" || return 1
  if [[ -n "$ver" ]]; then
    url="https://github.com/cloudflare/cloudflared/releases/download/${ver}/cloudflared-linux-${arch}"
  else
    url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}"
  fi
  tmp_bin="$(mktemp /tmp/.cf-dl.XXXXXX)"
  sb_info "下载官方 cloudflared (${ver:-latest} / ${arch})..."
  if ! sb_download "$url" "$tmp_bin"; then
    rm -f "$tmp_bin"
    return 1
  fi
  chmod 755 "$tmp_bin"
  if ! "$tmp_bin" --version >/dev/null 2>&1; then
    sb_err "下载的 cloudflared 校验失败！"
    rm -f "$tmp_bin"
    return 1
  fi
  sb_backup_and_swap "$ARGO_BIN" "$tmp_bin"
  sb_ok "cloudflared 已就绪 ($(_argo_ver))"
}

_argo_write_service() {
  local low_mem unit tmp
  low_mem="$(sb_get '.host.low_mem' 'false')"
  unit="${SBOX_SYSTEMD_DIR}/argo.service"
  tmp="$(mktemp /tmp/.argo-unit.XXXXXX)"
  local mem_env="64MiB" mem_hi="80M" mem_max="128M"
  if [[ "$low_mem" == "true" ]]; then
    mem_env="32MiB"; mem_hi="48M"; mem_max="72M"
  fi
  cat > "$tmp" <<EOF
[Unit]
Description=Cloudflare Argo Tunnel (sbox-kit)
After=network-online.target nftables.service
Wants=network-online.target

[Service]
Type=simple
NoNewPrivileges=yes
TimeoutStartSec=0
Environment="GOMEMLIMIT=${mem_env}"
EnvironmentFile=${ARGO_ENV}
ExecStart=${ARGO_BIN} tunnel --no-autoupdate --edge-ip-version auto --protocol http2 run
Restart=on-failure
RestartSec=5s
MemoryHigh=${mem_hi}
MemoryMax=${mem_max}

[Install]
WantedBy=multi-user.target
EOF
  sb_atomic_write "$tmp" "$unit" 644
  systemctl daemon-reload
  systemctl enable argo.service >/dev/null 2>&1 || true
}

_argo_get() {
  [[ -f "$ARGO_META" ]] || { printf '%s' "${2:-}"; return 0; }
  "$JQ_BIN" -r "($1) // empty" "$ARGO_META" 2>/dev/null || printf '%s' "${2:-}"
}

_argo_set_meta() {
  local domain="$1" prefer="${2:-$1}"
  local tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.argo.XXXXXX")"
  "$JQ_BIN" -n --arg d "$domain" --arg p "$prefer" '{mode:"fixed", domain:$d, prefer_ip:$p}' > "$tmp"
  sb_atomic_write "$tmp" "$ARGO_META" 600
}

plugin_status() {
  local d p
  d="$(_argo_get '.domain')"
  p="$(_argo_get '.prefer_ip')"
  if [[ -n "$d" ]]; then
    printf '%s → %s %s\n' "${p:-$d}" "$d" "$(sb_service_badge argo)"
  else
    printf '尚未配置隧道域名\n'
  fi
}

plugin_install() {
  [[ -x "$ARGO_BIN" ]] || _argo_download_bin || return 1
  if [[ ! -f "$ARGO_META" ]]; then
    local d="" tok="" pref=""
    read -r -p "请输入 Cloudflare Argo 固定隧道域名（如 argo.example.com，留空稍后配置）: " d || true
    d="$(_sb_trim "$d")"
    if [[ -n "$d" ]] && sb_validate_host "$d"; then
      read -r -p "请输入 Cloudflare Tunnel Token: " tok || true
      tok="$(_sb_trim "$tok")"
      read -r -p "可选优选 IP / 域名（回车默认直接用 ${d}）: " pref || true
      pref="$(_sb_trim "$pref")"
      pref="${pref:-$d}"
      if ! sb_validate_host "$pref"; then
        sb_warn "优选地址格式无效，已回退使用默认隧道域名 ${d}"
        pref="$d"
      fi
      if [[ -n "$tok" ]]; then
        local tenv
        tenv="$(mktemp "$SBOX_DATA_DIR/.argo-env.XXXXXX")"
        printf 'TUNNEL_TOKEN=%s\n' "$tok" > "$tenv"
        sb_atomic_write "$tenv" "$ARGO_ENV" 600
        _argo_set_meta "$d" "$pref"
        _argo_write_service
        systemctl restart argo.service || true
        sb_set '.protocols.vmess.enabled = true'
      fi
    elif [[ -n "$d" ]]; then
      sb_warn "隧道域名格式无效，稍后可在 [a] Argo 优选菜单中配置。"
    fi
  fi
}

plugin_enable() {
  if [[ -f "${SBOX_SYSTEMD_DIR}/argo.service" ]]; then
    systemctl enable --now argo.service 2>/dev/null || true
    sb_info "已恢复启动 argo.service"
  fi
}

plugin_disable() {
  systemctl disable --now argo.service 2>/dev/null || true
  sb_info "已停止 argo.service"
  if [[ "$(sb_get '.protocols.vmess.enabled' 'false')" == "true" ]]; then
    sb_warn "提示：Argo 已停用，但 VMess 协议仍处于开启状态（将退回基础监听模式）；如不需要可在 [2] 协议参数中关闭 VMess。"
  fi
}

plugin_uninstall() {
  local force="${1:-0}"
  systemctl disable --now argo.service 2>/dev/null || true
  rm -f "${SBOX_SYSTEMD_DIR}/argo.service" "$ARGO_META" "$ARGO_ENV" "$SBOX_BAK_DIR/cloudflared.bak"
  systemctl daemon-reload
  if [[ "$force" == "1" ]]; then
    rm -f "$ARGO_BIN"
    return 0
  fi
  if [[ -f "$ARGO_BIN" ]]; then
    local yn=""
    read -r -p "是否一并删除 ${ARGO_BIN} 程序文件? [Y/n]: " yn || true
    [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]] && rm -f "$ARGO_BIN" && sb_ok "已删除 cloudflared"
  fi
  if [[ "$(sb_get '.protocols.vmess.enabled' 'false')" == "true" ]]; then
    local close_vm=""
    read -r -p "Argo 已卸载，是否顺便关闭 VMess 协议（避免其回退为公网明文监听）? [Y/n]: " close_vm || true
    if [[ -z "$close_vm" || "$close_vm" =~ ^[Yy]$ ]]; then
      sb_set '.protocols.vmess.enabled = false'
      sb_ok "已同步关闭 VMess 协议"
    else
      sb_warn "保留了 VMess-WS 基础协议，请注意避免长期裸 IP 明文直连。"
    fi
  fi
  sb_info "提示：如不再需要该隧道，可自行到 Cloudflare Zero Trust 后台删除隧道记录。"
}

# 启用 Argo 后自动将 vmess-sb 监听收口至 127.0.0.1，杜绝公网明文暴露
plugin_patch_config() {
  local cfg="$1"
  local d
  d="$(_argo_get '.domain')"
  [[ -n "$d" ]] || return 0
  local tmp="${cfg}.argo.$$"
  "$JQ_BIN" '
    .inbounds |= map(if .tag == "vmess-sb" then .listen = "127.0.0.1" else . end)
  ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}

# 用加密的 ☁️ Argo TLS 443 节点替换明文 VMess 节点并置顶
plugin_patch_sub() {
  local work="$1"
  local d pref uuid ws_path
  d="$(_argo_get '.domain')"
  [[ -n "$d" && -f "$work/nodes.json" ]] || return 0
  pref="$(_argo_get '.prefer_ip' "$d")"
  uuid="$(sb_get '.auth.uuid')"
  ws_path="$(sb_get '.protocols.vmess.ws_path' "/${uuid}-vm")"

  local tmp="$work/nodes.argo.json"
  "$JQ_BIN" --arg srv "${pref:-$d}" --arg host "$d" --arg uuid "$uuid" --arg wsp "$ws_path" '
    [{
      name: "☁️ Argo",
      type: "vmess",
      server: $srv,
      port: 443,
      uuid: $uuid,
      alterId: 0,
      cipher: "auto",
      tls: true,
      servername: $host,
      "client-fingerprint": "chrome",
      network: "ws",
      "ws-opts": {
        path: $wsp,
        headers: { Host: $host }
      },
      _proto: "argo",
      _stack: "v6"
    }] + [.[] | select((._proto // "") != "vmess_plain")]
  ' "$work/nodes.json" > "$tmp" && mv "$tmp" "$work/nodes.json"
}

plugin_upgrade() {
  local cur lat
  cur="$(_argo_ver)"
  lat="$(sb_github_latest_tag 'cloudflare/cloudflared')"
  printf '  cloudflared 当前: %s  |  最新: %s\n' "$cur" "${lat:-查询失败}"
  [[ -n "$lat" ]] || return 1
  if [[ "$cur" == "$lat" ]]; then
    sb_ok "cloudflared 已是最新 (${cur})"
    return 0
  fi
  read -r -p "升级 cloudflared 至 ${lat}? [Y/n]: " yn || return 0
  [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]] || return 0
  _argo_download_bin "$lat" || return 1
  if systemctl list-unit-files argo.service 2>/dev/null | grep -q '^argo\.service'; then
    systemctl restart argo.service || true
    sleep 2
    if systemctl is-active --quiet argo.service 2>/dev/null; then
      sb_ok "cloudflared 升级并重启成功 (${lat})"
    else
      sb_err "新版 cloudflared 启动失败，正在秒回滚..."
      sb_rollback_bin "$ARGO_BIN" && systemctl restart argo.service || true
      return 1
    fi
  fi
}

plugin_menu() {
  # 支持命令行一行直换：sb --argo-ip <IP|域名>
  if [[ "${1:-}" == "--set-ip" ]]; then
    local nv="${2:-}"
    local d
    d="$(_argo_get '.domain')"
    [[ -n "$d" ]] || { sb_err "请先配置 Argo 隧道域名"; return 1; }
    sb_validate_host "$nv" || { sb_err "无效的 IP 或域名: $nv"; return 1; }
    _argo_set_meta "$d" "$nv"
    sb_render_subscriptions
    sb_ok "本机 Argo 优选地址已更新为: $nv（订阅已自动刷新）"
    return 0
  fi

  while true; do
    local d pref
    d="$(_argo_get '.domain')"
    pref="$(_argo_get '.prefer_ip')"
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                 ☁️  Argo 隧道与优选管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  服务状态 : %s  (cloudflared %s)\n' "$(sb_service_badge argo)" "$(_argo_ver)"
    printf '  隧道域名 : %s\n' "${d:-未配置}"
    printf '  优选地址 : %s\n' "${pref:-未配置}"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  [1] 更换本机 Argo 优选地址 (IP / 域名，自动刷订阅)\n'
    printf '  [2] 恢复默认隧道域名 (%s)\n' "${d:-?}"
    printf '  [3] 配置 / 更换固定隧道域名与 Token\n'
    printf '  [4] 重启 argo 服务 / 查看最近日志\n'
    printf '  [0] 返回\n'
    local sel=""
    read -r -p "请选择 [0-4, 回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        [[ -n "$d" ]] || { sb_warn "请先选择 [3] 配置隧道域名与 Token"; continue; }
        local nv=""
        read -r -p "输入新的优选 IP 或域名（留空取消）: " nv || continue
        nv="$(_sb_trim "$nv")"
        if [[ -n "$nv" ]]; then
          if sb_validate_host "$nv"; then
            _argo_set_meta "$d" "$nv"
            sb_render_subscriptions || true
            sb_ok "已更新优选地址为 ${nv} 并刷新订阅"
          else
            sb_err "格式无效"
          fi
        fi
        ;;
      2)
        [[ -n "$d" ]] || continue
        _argo_set_meta "$d" "$d"
        sb_render_subscriptions || true
        sb_ok "已恢复默认域名 ${d} 并刷新订阅"
        ;;
      3)
        local nd="" ntok="" new_pref=""
        read -r -p "输入 Argo 隧道域名（如 argo.example.com）: " nd || continue
        nd="$(_sb_trim "$nd")"
        sb_validate_host "$nd" || { sb_err "域名无效"; continue; }
        read -r -p "输入 Cloudflare Tunnel Token（留空保持原 Token）: " ntok || continue
        ntok="$(_sb_trim "$ntok")"
        if [[ -n "$ntok" ]]; then
          local tenv
          tenv="$(mktemp "$SBOX_DATA_DIR/.argo-env.XXXXXX")"
          printf 'TUNNEL_TOKEN=%s\n' "$ntok" > "$tenv"
          sb_atomic_write "$tenv" "$ARGO_ENV" 600
        fi
        [[ -x "$ARGO_BIN" ]] || _argo_download_bin || continue
        if [[ -z "$pref" || "$pref" == "$d" ]]; then
          new_pref="$nd"
        else
          new_pref="$pref"
        fi
        _argo_set_meta "$nd" "$new_pref"
        _argo_write_service
        systemctl restart argo.service || true
        sb_set '.protocols.vmess.enabled = true'
        sb_sync_all || true
        ;;
      4)
        printf '  [1] 重启 argo 服务   [2] 查看最近 30 行日志\n'
        local sub=""
        read -r -p "选择 [1-2]: " sub || continue
        sub="$(_sb_trim "$sub")"
        if [[ "$sub" == "1" ]]; then
          systemctl restart argo.service || true
          sleep 1
          sb_ok "状态: $(sb_service_badge argo)"
        elif [[ "$sub" == "2" ]]; then
          journalctl -u argo -n 30 --no-pager || true
          _sb_pause
        fi
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
