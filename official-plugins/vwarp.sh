#!/usr/bin/env bash
# official-plugins/vwarp.sh - Vwarp 开源赛风多国出口 / WARP 本地 SOCKS5 服务插件
PLUGIN_API="1"
PLUGIN_ID="vwarp"
PLUGIN_NAME="赛风出口"
PLUGIN_DESC="在本机启动 Vwarp 代理端口（默认 127.0.0.1:40000），可一键切换日本/美国等多国免费赛风出口或 WARP 出口，配合分流插件解锁网站。"
PLUGIN_KEY="v"

VWARP_BIN="${SBOX_BIN_DIR}/vwarp"
VWARP_META="${SBOX_DATA_DIR}/vwarp.json"
VWARP_CACHE="/var/cache/sbox-kit/vwarp"

_vwarp_ver() {
  if [[ -x "$VWARP_BIN" ]]; then
    "$VWARP_BIN" version 2>/dev/null | sed 's#^refs/tags/##' | head -n 1
  else
    echo "未安装"
  fi
}

_vwarp_ensure_meta() {
  if [[ ! -f "$VWARP_META" ]]; then
    local tmp
    tmp="$(mktemp "$SBOX_DATA_DIR/.vwarp.XXXXXX")"
    cat > "$tmp" <<'EOF'
{
  "mode": "psiphon",
  "country": "JP",
  "port": 40000,
  "ipv4_only": true
}
EOF
    sb_atomic_write "$tmp" "$VWARP_META" 600
  fi
}

_vwarp_get() {
  _vwarp_ensure_meta
  "$JQ_BIN" -r "($1) // empty" "$VWARP_META" 2>/dev/null || printf '%s' "${2:-}"
}

_vwarp_set() {
  _vwarp_ensure_meta
  local tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.vwarp.XXXXXX")"
  if "$JQ_BIN" "$@" "$VWARP_META" > "$tmp" && "$JQ_BIN" empty "$tmp" 2>/dev/null; then
    sb_atomic_write "$tmp" "$VWARP_META" 600
  else
    rm -f "$tmp"
    sb_err "更新 vwarp.json 失败"
    return 1
  fi
}

_vwarp_download_bin() {
  local tag="${1:-}"
  local arch tmpdir asset_url new_bin
  arch="$(sb_arch)" || return 1
  [[ -n "$tag" ]] || tag="$(sb_github_latest_tag 'voidr3aper-anon/Vwarp')"
  [[ -n "$tag" ]] || { sb_err "无法获取 Vwarp 最新版本号"; return 1; }

  tmpdir="$(mktemp -d /tmp/.vwarp-dl.XXXXXX)"
  trap "rm -rf '${tmpdir}'; trap - RETURN" RETURN

  # 从 GitHub Release API 精准匹配 linux-amd64 / linux-arm64 资源链接
  asset_url="$(curl -fsSL --connect-timeout 15 --max-time 30 "https://api.github.com/repos/voidr3aper-anon/Vwarp/releases/tags/${tag}" 2>/dev/null \
    | "$JQ_BIN" -r --arg a "$arch" '.assets[] | select((.name | ascii_downcase | contains("linux")) and (.name | ascii_downcase | contains($a))) | .browser_download_url' \
    | head -n 1 || true)"
  if [[ -z "$asset_url" ]]; then
    asset_url="https://github.com/voidr3aper-anon/Vwarp/releases/download/${tag}/vwarp_linux-${arch}.tar.gz"
  fi

  sb_info "下载官方 Vwarp ${tag} (${arch})..."
  local fname
  fname="$(basename "$asset_url")"
  sb_download "$asset_url" "$tmpdir/$fname" || return 1

  case "$fname" in
    *.tar.gz|*.tgz)
      tar -xzf "$tmpdir/$fname" -C "$tmpdir"
      new_bin="$(find "$tmpdir" -maxdepth 3 -type f -name 'vwarp*' ! -name '*.tar*' | head -n 1)"
      ;;
    *.zip)
      command -v unzip >/dev/null 2>&1 || { sb_err "需要 unzip 解压 $fname"; return 1; }
      unzip -qo "$tmpdir/$fname" -d "$tmpdir"
      new_bin="$(find "$tmpdir" -maxdepth 3 -type f -name 'vwarp*' ! -name '*.zip' | head -n 1)"
      ;;
    *)
      new_bin="$tmpdir/$fname"
      ;;
  esac

  [[ -n "$new_bin" && -f "$new_bin" ]] || { sb_err "未找到 vwarp 可执行文件"; return 1; }
  chmod 755 "$new_bin"
  if ! "$new_bin" version >/dev/null 2>&1; then
    sb_err "下载的 vwarp 校验失败！"
    return 1
  fi
  sb_backup_and_swap "$VWARP_BIN" "$new_bin"
  sb_ok "vwarp 已就绪 ($(_vwarp_ver))"
}

_vwarp_write_service() {
  _vwarp_ensure_meta
  mkdir -p "$VWARP_CACHE"
  chmod 700 "$VWARP_CACHE"

  local mode country port v4only args unit tmp
  mode="$(_vwarp_get '.mode' 'psiphon')"
  country="$(_vwarp_get '.country' 'JP')"
  port="$(_vwarp_get '.port' '40000')"
  v4only="$(_vwarp_get '.ipv4_only' 'true')"

  args="-b 127.0.0.1:${port}"
  if [[ "$mode" == "psiphon" ]]; then
    args="${args} --cfon --country ${country}"
  fi
  [[ "$v4only" == "true" ]] && args="${args} -4"
  args="${args} --cache-dir ${VWARP_CACHE}"

  unit="${SBOX_SYSTEMD_DIR}/vwarp.service"
  tmp="$(mktemp /tmp/.vwarp-unit.XXXXXX)"
  cat > "$tmp" <<EOF
[Unit]
Description=Vwarp Local SOCKS5 Proxy (sbox-kit)
After=network-online.target nftables.service
Wants=network-online.target

[Service]
Type=simple
NoNewPrivileges=yes
Environment="GOMEMLIMIT=48MiB"
ExecStart=${VWARP_BIN} ${args}
Restart=on-failure
RestartSec=10
MemoryHigh=64M
MemoryMax=128M

[Install]
WantedBy=multi-user.target
EOF
  sb_atomic_write "$tmp" "$unit" 644
  systemctl daemon-reload
  systemctl enable vwarp.service >/dev/null 2>&1 || true
}

plugin_status() {
  _vwarp_ensure_meta
  local mode cc port
  mode="$(_vwarp_get '.mode' 'psiphon')"
  cc="$(_vwarp_get '.country' 'JP')"
  port="$(_vwarp_get '.port' '40000')"
  if [[ "$mode" == "psiphon" ]]; then
    printf '%s :%s %s\n' "$cc" "$port" "$(sb_service_badge vwarp)"
  else
    printf 'WARP :%s %s\n' "$port" "$(sb_service_badge vwarp)"
  fi
}

plugin_install() {
  _vwarp_ensure_meta
  [[ -x "$VWARP_BIN" ]] || _vwarp_download_bin || return 1
  _vwarp_write_service
  systemctl restart vwarp.service || true
  sb_info "提示：vwarp 仅提供本地 SOCKS5 端口，分流规则请在 ${SBOX_PLUGINS_CUSTOM}/ 放自定义分流插件。"
}

plugin_enable() {
  if [[ -f "${SBOX_SYSTEMD_DIR}/vwarp.service" ]]; then
    systemctl enable --now vwarp.service 2>/dev/null || true
    sb_info "已恢复启动 vwarp.service"
  fi
}

plugin_disable() {
  systemctl disable --now vwarp.service 2>/dev/null || true
  sb_info "已停止 vwarp.service"
}

plugin_uninstall() {
  local force="${1:-0}"
  local cur_port="40000"
  [[ -f "$VWARP_META" ]] && cur_port="$(_vwarp_get '.port' '40000')"
  systemctl disable --now vwarp.service 2>/dev/null || true
  rm -f "${SBOX_SYSTEMD_DIR}/vwarp.service" "$VWARP_META" "$SBOX_BAK_DIR/vwarp.bak"
  rm -rf "$VWARP_CACHE"
  systemctl daemon-reload
  if [[ "$force" == "1" ]]; then
    rm -f "$VWARP_BIN"
    return 0
  fi
  if [[ -f "$VWARP_BIN" ]]; then
    local yn=""
    read -r -p "是否一并删除 ${VWARP_BIN} 程序文件? [Y/n]: " yn || true
    [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]] && rm -f "$VWARP_BIN" && sb_ok "已删除 vwarp"
  fi
  sb_warn "清理提醒：请检查 ${SBOX_PLUGINS_CUSTOM}/ 中是否有指向 127.0.0.1:${cur_port} 的自定义分流插件，若有请一并禁用或删除！"
}

plugin_upgrade() {
  local cur lat
  cur="$(_vwarp_ver)"
  lat="$(sb_github_latest_tag 'voidr3aper-anon/Vwarp')"
  printf '  vwarp 当前: %s  |  最新: %s\n' "$cur" "${lat:-查询失败}"
  [[ -n "$lat" ]] || return 1
  if [[ "${cur#v}" == "${lat#v}" ]]; then
    sb_ok "vwarp 已是最新 (${cur})"
    return 0
  fi
  read -r -p "升级 vwarp 至 ${lat}? [Y/n]: " yn || return 0
  [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]] || return 0
  _vwarp_download_bin "$lat" || return 1
  if systemctl list-unit-files vwarp.service 2>/dev/null | grep -q '^vwarp\.service'; then
    systemctl restart vwarp.service || true
    sleep 2
    if systemctl is-active --quiet vwarp.service 2>/dev/null; then
      sb_ok "vwarp 升级并重启成功 (${lat})"
    else
      sb_err "新版 vwarp 启动异常，正在秒回滚..."
      sb_rollback_bin "$VWARP_BIN" && systemctl restart vwarp.service || true
      return 1
    fi
  fi
}

plugin_menu() {
  _vwarp_ensure_meta
  while true; do
    local mode cc port
    mode="$(_vwarp_get '.mode' 'psiphon')"
    cc="$(_vwarp_get '.country' 'JP')"
    port="$(_vwarp_get '.port' '40000')"
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '               🌐 Vwarp 赛风 / WARP 出口管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  服务状态 : %s  (vwarp %s)\n' "$(sb_service_badge vwarp)" "$(_vwarp_ver)"
    printf '  运行模式 : %s  |  监听: 127.0.0.1:%s\n' "$([[ "$mode" == "psiphon" ]] && echo "Psiphon 赛风 (${cc})" || echo "普通 WARP")" "$port"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  [1] 实测当前出口 IP 与所在国家\n'
    printf '  [2] 切换赛风国家代码 (如 JP / US / SG / DE / GB)\n'
    printf '  [3] 切换模式 (赛风 Psiphon ↔ 普通 WARP)\n'
    printf '  [4] 重启 vwarp 服务 / 查看最近日志\n'
    printf '  [0] 返回\n'
    local sel=""
    read -r -p "请选择 [0-4, 回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        sb_info "正在经 127.0.0.1:${port} 探测真实出口..."
        local tr ip loc
        tr="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
          curl -fsSL --socks5-hostname "127.0.0.1:${port}" --connect-timeout 8 --max-time 12 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
        if [[ -n "$tr" ]]; then
          ip="$(printf '%s\n' "$tr" | awk -F= '$1=="ip"{print $2}')"
          loc="$(printf '%s\n' "$tr" | awk -F= '$1=="loc"{print $2}')"
          sb_ok "出口连通！IP=${ip:-?}  地区=${loc:-?}"
        else
          sb_err "经 127.0.0.1:${port} 探测失败，请检查 vwarp 日志或稍候重试。"
        fi
        _sb_pause
        ;;
      2)
        local ncc=""
        read -r -p "输入两位大写国家码 (如 JP / US / SG / DE / NL，当前 ${cc}): " ncc || continue
        ncc="$(_sb_trim "$ncc" | tr '[:lower:]' '[:upper:]')"
        if [[ "$ncc" =~ ^[A-Z]{2}$ ]]; then
          _vwarp_set --arg c "$ncc" '.mode = "psiphon" | .country = $c'
          _vwarp_write_service
          systemctl restart vwarp.service || true
          sb_ok "已切换赛风出口为 ${ncc} 并重启 vwarp"
        else
          sb_err "国家码必须为两位英文字母（如 JP）"
        fi
        ;;
      3)
        local nm="warp"
        [[ "$mode" != "psiphon" ]] && nm="psiphon"
        _vwarp_set --arg m "$nm" '.mode = $m'
        _vwarp_write_service
        systemctl restart vwarp.service || true
        sb_ok "已切换为: ${nm} 模式并重启 vwarp"
        ;;
      4)
        printf '  [1] 重启 vwarp 服务   [2] 查看最近 30 行日志\n'
        local sub=""
        read -r -p "选择 [1-2]: " sub || continue
        sub="$(_sb_trim "$sub")"
        if [[ "$sub" == "1" ]]; then
          systemctl restart vwarp.service || true
          sleep 1
          sb_ok "状态: $(sb_service_badge vwarp)"
        elif [[ "$sub" == "2" ]]; then
          journalctl -u vwarp -n 30 --no-pager || true
          _sb_pause
        fi
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
