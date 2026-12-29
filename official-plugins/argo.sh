#!/usr/bin/env bash
# official-plugins/argo.sh - Cloudflare Argo 固定隧道与优选 IP 插件
PLUGIN_API="1"
PLUGIN_ID="argo"
PLUGIN_NAME="Argo 隧道"
PLUGIN_DESC="通过 Cloudflare 固定隧道提供 443 加密节点与优选 IP，开启后自动把 VMess 收口仅本机使用。"
PLUGIN_KEY="a"

ARGO_BIN="${SBOX_BIN_DIR}/cloudflared"
ARGO_META="${SBOX_DATA_DIR}/argo.json"
ARGO_ENV="${SBOX_DATA_DIR}/argo.env"

_argo_ver() {
  [[ -x "$ARGO_BIN" ]] && "$ARGO_BIN" --version 2>/dev/null | awk '{print $3; exit}' || echo "未安装"
}

_argo_download_bin() {
  local ver="${1:-}" arch url tmp_bin
  arch="$(sb_arch)" || return 1
  if [[ -n "$ver" ]]; then
    url="https://github.com/cloudflare/cloudflared/releases/download/${ver}/cloudflared-linux-${arch}"
  else
    url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}"
  fi
  tmp_bin="$(mktemp /tmp/.cf-dl.XXXXXX)"
  sb_info "下载官方 cloudflared (${ver:-latest} / ${arch})..."
  if ! sb_download "$url" "$tmp_bin"; then rm -f "$tmp_bin"; return 1; fi
  chmod 755 "$tmp_bin"
  if ! "$tmp_bin" --version >/dev/null 2>&1; then
    sb_err "下载的 cloudflared 校验失败"; rm -f "$tmp_bin"; return 1
  fi
  sb_backup_and_swap "$ARGO_BIN" "$tmp_bin"
  sb_ok "cloudflared 已就绪 ($(_argo_ver))"
}

_argo_write_service() {
  local low_mem unit tmp mem_env="64MiB" mem_hi="80M" mem_max="128M"
  low_mem="$(sb_get '.host.low_mem' 'false')"
  [[ "$low_mem" == "true" ]] && { mem_env="32MiB"; mem_hi="48M"; mem_max="72M"; }
  unit="${SBOX_SYSTEMD_DIR}/argo.service"
  tmp="$(mktemp /tmp/.argo-unit.XXXXXX)"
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

_argo_get() { sb_json_get "$ARGO_META" "$1" "${2:-}"; }

_argo_set_meta() {
  local domain="$1" prefer="${2:-$1}" tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.argo.XXXXXX")"
  "$JQ_BIN" -n --arg d "$domain" --arg p "$prefer" '{mode:"fixed", domain:$d, prefer_ip:$p}' > "$tmp"
  sb_atomic_write "$tmp" "$ARGO_META" 600
}

plugin_status() {
  local d p
  d="$(_argo_get '.domain')"; p="$(_argo_get '.prefer_ip')"
  [[ -n "$d" ]] && printf '%s → %s %s\n' "${p:-$d}" "$d" "$(sb_service_badge argo)" || printf '尚未配置隧道域名\n'
}

plugin_health() {
  [[ -s "$ARGO_META" ]] || return 0
  local ap
  ap="$(_argo_vmess_port)"
  if journalctl -u argo.service -n 20 --no-pager 2>/dev/null | grep -qi 'connection refused'; then
    printf '      └─ 隧道回源检查: %s✗ 检测到 connection refused，请核对 Cloudflare 后台是否指向 http://127.0.0.1:%s%s\n' "$RED" "$ap" "$R"
  elif systemctl is-active --quiet argo.service 2>/dev/null; then
    printf '      └─ 隧道回源检查: %s● 服务运行中（本地目标 127.0.0.1:%s）%s\n' "$GREEN" "$ap" "$R"
  fi
}

_argo_vmess_port() { sb_get '.protocols.vmess.port' ''; }

_argo_extract_token() {
  local raw="$1"
  if [[ "$raw" == *" "* && "$raw" =~ (eyJ[A-Za-z0-9._-]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "$raw"
  fi
}

_argo_print_setup_guide() {
  local vp
  vp="$(_argo_vmess_port)"
  echo ""
  printf '  %s【Cloudflare 固定隧道配置要点】%s\n' "$BOLD" "$R"
  printf '  1. 登录 Cloudflare → Networking / Zero Trust → Tunnels → 创建隧道\n'
  printf '  2. 复制安装命令里的 Token（直接粘整条命令也可，脚本会自动提取）\n'
  printf '  3. 在 Published application routes（公共主机名）新增路由：\n'
  printf '     • 子域名/域名：填你要用的域名（如 argo.example.com），Path 留空\n'
  printf '     • Service 类型：%sHTTP（不要选 HTTPS）%s\n' "$YELLOW" "$R"
  printf '     • Service 地址：%s127.0.0.1:%s%s  %s← 必须与本机 VMess 端口一致！%s\n' "$GREEN" "${vp:-<VMess端口>}" "$R" "$DIM" "$R"
  echo ""
}

_argo_check_health() {
  local vp logs bad_port
  vp="$(_argo_vmess_port)"
  sb_info "正在检查 Argo 隧道连接状态（等待 3 秒）..."
  sleep 3
  if ! systemctl is-active --quiet argo.service 2>/dev/null; then
    sb_err "argo.service 未能正常运行，请核对 Tunnel Token 是否复制完整。"
    return 1
  fi
  logs="$(journalctl -u argo.service -n 25 --no-pager 2>/dev/null || true)"
  if echo "$logs" | grep -qiE 'unauthorized|invalid token|failed to parse'; then
    sb_err "检测到 Token 校验失败，请重新在 [3] 配置隧道粘贴正确的 Token。"
    return 1
  fi
  if echo "$logs" | grep -qi 'connection refused'; then
    bad_port="$(echo "$logs" | sed -nE 's/.*dial tcp 127\.0\.0\.1:([0-9]+): connect: connection refused.*/\1/p' | tail -n 1 || true)"
    sb_warn "隧道已连上 Cloudflare，但回源失败（connection refused）："
    if [[ -n "$bad_port" && -n "$vp" && "$bad_port" != "$vp" ]]; then
      sb_warn "Cloudflare 后台填成了端口 ${bad_port}，但本机 VMess 实际端口是 ${vp}！"
    fi
    sb_info "请在 Cloudflare 隧道 → 路由设置把 Service 改为 http://127.0.0.1:${vp}（不要选 HTTPS）。"
    return 1
  fi
  if echo "$logs" | grep -qi 'Registered tunnel connection'; then
    sb_ok "已成功连接 Cloudflare 边缘节点！请刷新客户端订阅或重新扫码使用。"
  else
    sb_info "argo.service 已启动，正在建立连接中（稍后可在 [5]->[2] 节点实测检查）。"
  fi
}

plugin_install() {
  [[ -x "$ARGO_BIN" ]] || _argo_download_bin || return 1
  if [[ ! -f "$ARGO_META" && -t 0 ]]; then
    local d="" tok="" pref="" vp=""
    vp="$(_argo_vmess_port)"
    _argo_print_setup_guide
    read -r -p "Cloudflare Argo 固定隧道域名（留空稍后在插件内配）: " d || true
    d="$(_sb_trim "$d")"
    if [[ -n "$d" ]] && sb_validate_host "$d"; then
      read -r -p "Cloudflare Tunnel Token（可直接粘整条命令）: " tok || true
      tok="$(_argo_extract_token "$(_sb_trim "$tok")")"
      printf '  %s参考优选域名：www.visa.com / www.shopify.com / www.wto.org（留空直接用隧道域名）%s\n' "$DIM" "$R"
      read -r -p "优选 IP / 域名（回车默认用 ${d}）: " pref || true
      pref="$(_sb_trim "$pref")"; pref="${pref:-$d}"
      sb_validate_host "$pref" || pref="$d"
      if [[ -n "$tok" ]]; then
        local tenv
        tenv="$(mktemp "$SBOX_DATA_DIR/.argo-env.XXXXXX")"
        printf 'TUNNEL_TOKEN=%s\n' "$tok" > "$tenv"
        sb_atomic_write "$tenv" "$ARGO_ENV" 600
        _argo_set_meta "$d" "$pref"
        _argo_write_service
        systemctl restart argo.service || true
        sb_set '.protocols.vmess.enabled = true'
        sb_info "已启用 Argo：原明文 VMess 节点将被替换，端口 ${vp} 收口至 127.0.0.1（无需对外放行）。"
        _argo_check_health || true
      fi
    fi
  fi
}

plugin_enable() {
  [[ -f "${SBOX_SYSTEMD_DIR}/argo.service" ]] && systemctl enable --now argo.service 2>/dev/null || true
  sb_info "已启用 Argo：原明文 VMess 节点将被替换收口，请刷新订阅或重新扫码后生效。"
}

plugin_disable() {
  systemctl disable --now argo.service 2>/dev/null || true
  if [[ "$(sb_get '.protocols.vmess.enabled' 'false')" == "true" ]]; then
    sb_warn "Argo 已停用，VMess 将退回基础监听（端口 $(_argo_vmess_port)）；如不需要请在 [2] 协议参数关闭 VMess。"
  fi
}

plugin_uninstall() {
  local force="${1:-0}"
  systemctl disable --now argo.service 2>/dev/null || true
  rm -f "${SBOX_SYSTEMD_DIR}/argo.service" "$ARGO_META" "$ARGO_ENV" "$SBOX_BAK_DIR/cloudflared.bak"
  systemctl daemon-reload
  if [[ "$force" == "1" ]]; then rm -f "$ARGO_BIN"; return 0; fi
  if [[ -f "$ARGO_BIN" ]]; then
    local yn=""
    read -r -p "是否一并删除 ${ARGO_BIN}? [Y/n]: " yn || true
    [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] && rm -f "$ARGO_BIN"
  fi
  if [[ "$(sb_get '.protocols.vmess.enabled' 'false')" == "true" ]]; then
    local close_vm=""
    read -r -p "Argo 已卸载，是否顺便关闭 VMess 协议（防回退为公网明文）? [Y/n]: " close_vm || true
    [[ -z "$close_vm" || "$(_sb_trim "$close_vm")" =~ ^[Yy]$ ]] && sb_set '.protocols.vmess.enabled = false'
  fi
}

plugin_patch_config() {
  local cfg="$1" d
  d="$(_argo_get '.domain')"; [[ -n "$d" ]] || return 0
  local tmp="${cfg}.argo.$$"
  "$JQ_BIN" '.inbounds |= map(if .tag == "vmess-sb" then .listen = "127.0.0.1" else . end)' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}

plugin_patch_sub() {
  local work="$1" d pref uuid ws_path
  d="$(_argo_get '.domain')"
  [[ -n "$d" && -f "$work/nodes.json" ]] || return 0
  pref="$(_argo_get '.prefer_ip' "$d")"
  uuid="$(sb_get '.auth.uuid')"
  ws_path="$(sb_get '.protocols.vmess.ws_path' "/${uuid}-vm")"
  local tmp="$work/nodes.argo.json"
  "$JQ_BIN" --arg srv "${pref:-$d}" --arg host "$d" --arg uuid "$uuid" --arg wsp "$ws_path" '
    [{
      name: "☁️ Argo", type: "vmess", server: $srv, port: 443, uuid: $uuid,
      alterId: 0, cipher: "auto", tls: true, servername: $host, "client-fingerprint": "chrome",
      network: "ws", "ws-opts": { path: $wsp, headers: { Host: $host } },
      _proto: "argo", _stack: "v6"
    }] + [.[] | select((._proto // "") != "vmess_plain")]
  ' "$work/nodes.json" > "$tmp" && mv "$tmp" "$work/nodes.json"
}

plugin_upgrade() {
  local cur lat
  cur="$(_argo_ver)"; lat="$(sb_github_latest_tag 'cloudflare/cloudflared')"
  printf '  cloudflared 当前: %s  |  最新: %s\n' "$cur" "${lat:-查询失败}"
  [[ -n "$lat" ]] || return 1
  [[ "$cur" == "$lat" ]] && { sb_ok "cloudflared 已是最新 (${cur})"; return 0; }
  local yn=""
  read -r -p "升级 cloudflared 至 ${lat}? [Y/n]: " yn || return 0
  [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || return 0
  _argo_download_bin "$lat" || return 1
  if systemctl list-unit-files argo.service 2>/dev/null | grep -q '^argo\.service'; then
    systemctl restart argo.service || true; sleep 2
    if systemctl is-active --quiet argo.service 2>/dev/null; then
      sb_ok "cloudflared 升级并重启成功 (${lat})"
    else
      sb_err "新版启动失败，正在回滚..."
      sb_rollback_bin "$ARGO_BIN" && systemctl restart argo.service || true
      return 1
    fi
  fi
}

plugin_menu() {
  if [[ "${1:-}" == "--set-ip" ]]; then
    local nv d
    nv="$(_sb_trim "${2:-}")"; d="$(_argo_get '.domain')"
    [[ -n "$d" ]] || { sb_err "请先配置 Argo 隧道域名"; return 1; }
    sb_validate_host "$nv" || { sb_err "无效地址: $nv"; return 1; }
    _argo_set_meta "$d" "$nv"; sb_render_subscriptions
    sb_ok "本机 Argo 优选地址已更新为: $nv"; return 0
  fi

  while true; do
    local d pref vp
    d="$(_argo_get '.domain')"; pref="$(_argo_get '.prefer_ip')"; vp="$(_argo_vmess_port)"
    sb_plugin_header "运行 : $(sb_service_badge argo) (cloudflared $(_argo_ver))  |  回源: 127.0.0.1:${vp:-?}  |  优选: ${pref:-未配} → ${d:-未配}"
    sb_menu_row "1" "$CYAN" "更换优选" "修改本机 Argo 优选 IP / 域名并刷订阅" 12
    sb_menu_row "2" "$CYAN" "恢复默认" "还原为默认隧道域名 (${d:-未配})" 12
    sb_menu_row "3" "$CYAN" "配置隧道" "设置或更换固定隧道域名与 Token" 12
    sb_menu_row "4" "$CYAN" "重启服务" "重启 argo.service 并检查连接状态" 12
    sb_plugin_footer_render

    local sel="" rc=0
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        [[ -n "$d" ]] || { sb_warn "请先选 [3] 配置隧道域名与 Token"; continue; }
        printf '  %s参考优选域名：www.visa.com / www.shopify.com / www.wto.org%s\n' "$DIM" "$R"
        local nv=""
        read -r -p "新的优选 IP 或域名（留空取消）: " nv || continue
        nv="$(_sb_trim "$nv")"
        if [[ -n "$nv" ]]; then
          if sb_validate_host "$nv"; then
            _argo_set_meta "$d" "$nv"; sb_render_subscriptions || true
            sb_ok "已更新优选为 ${nv}，请刷新客户端订阅或重新扫码后生效！"
          else
            sb_err "格式无效"
          fi
        fi
        ;;
      2) [[ -n "$d" ]] && { _argo_set_meta "$d" "$d"; sb_render_subscriptions || true; sb_ok "已恢复默认域名 ${d}，请刷新订阅后生效！"; } ;;
      3)
        _argo_print_setup_guide
        local nd="" ntok="" new_pref=""
        read -r -p "Argo 隧道域名: " nd || continue
        nd="$(_sb_trim "$nd")"
        sb_validate_host "$nd" || { sb_err "域名无效"; continue; }
        read -r -p "Cloudflare Tunnel Token（可直接粘整条命令，留空保持原 Token）: " ntok || continue
        ntok="$(_argo_extract_token "$(_sb_trim "$ntok")")"
        if [[ -n "$ntok" ]]; then
          local tenv
          tenv="$(mktemp "$SBOX_DATA_DIR/.argo-env.XXXXXX")"
          printf 'TUNNEL_TOKEN=%s\n' "$ntok" > "$tenv"
          sb_atomic_write "$tenv" "$ARGO_ENV" 600
        fi
        [[ -x "$ARGO_BIN" ]] || _argo_download_bin || continue
        [[ -z "$pref" || "$pref" == "$d" ]] && new_pref="$nd" || new_pref="$pref"
        _argo_set_meta "$nd" "$new_pref"; _argo_write_service
        systemctl restart argo.service || true
        sb_set '.protocols.vmess.enabled = true'
        sb_sync_all || true
        sb_info "已将 VMess 端口 ${vp} 收口至 127.0.0.1，原明文 VMess 节点已被 Argo 替换（公网无需再放行 ${vp}/tcp）。"
        _argo_check_health || true
        _sb_pause
        ;;
      4) systemctl restart argo.service || true; _argo_check_health || true; _sb_pause ;;
      0|"") return 0 ;;
      *)
        sb_plugin_footer_handle "$sel" || rc=$?
        [[ "$rc" -eq 99 ]] && return 0
        [[ "$rc" -eq 1 ]] && sb_warn "无效输入"
        ;;
    esac
  done
}
