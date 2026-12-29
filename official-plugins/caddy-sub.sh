#!/usr/bin/env bash
# official-plugins/caddy-sub.sh - Caddy HTTPS 域名托管订阅插件（绝不抢占已有 80/443 与系统 /etc/caddy）
PLUGIN_API="1"
PLUGIN_ID="caddy-sub"
PLUGIN_NAME="域名托管"
PLUGIN_DESC="使用 Caddy 为订阅提供自动 HTTPS 域名托管；若 80/443 已被占用则仅给出配置片段，绝不抢占。"
PLUGIN_KEY="c"

CS_BIN="${SBOX_BIN_DIR}/caddy"
CS_META="${SBOX_DATA_DIR}/caddy-sub.json"
CS_FILE="${SBOX_DATA_DIR}/Caddyfile"
CS_SVC="sbox-caddy"

_cs_ver() {
  [[ -x "$CS_BIN" ]] && "$CS_BIN" version 2>/dev/null | awk '{print $1; exit}' || echo "未安装"
}

_cs_get() { sb_json_get "$CS_META" "$1" "${2:-}"; }

_cs_set_meta() {
  local mode="$1" domain="$2" tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.caddy-sub.XXXXXX")"
  "$JQ_BIN" -n --arg m "$mode" --arg d "$domain" '{mode:$m, domain:$d}' > "$tmp"
  sb_atomic_write "$tmp" "$CS_META" 600
}

_cs_normalize_domain() {
  local d="$1"
  d="$(_sb_trim "$d")"
  d="${d#https://}"; d="${d#http://}"; d="${d%%/*}"; d="${d%%:*}"
  printf '%s' "$d"
}

# 检测 80/443 占用状态：free | self | sys_caddy | other
_cs_port_owner_state() {
  if systemctl is-active --quiet "${CS_SVC}.service" 2>/dev/null; then
    echo "self"; return 0
  fi
  if systemctl is-active --quiet caddy.service 2>/dev/null; then
    echo "sys_caddy"; return 0
  fi
  local lines
  lines="$(ss -tlnp 2>/dev/null | awk '$4 ~ /:(80|443)$/ {print}' || true)"
  if [[ -z "$lines" ]]; then
    echo "free"
  elif echo "$lines" | grep -qi 'caddy'; then
    echo "sys_caddy"
  else
    echo "other"
  fi
}

_cs_print_snippet() {
  local dom="${1:-sub.example.com}" owner="${2:-sys_caddy}"
  echo ""
  if [[ "$owner" == "other" ]]; then
    sb_warn "检测到本机 80/443 已被其他 Web 服务占用，为保安全已拒绝抢占。"
    printf '  %s参考：请将以下静态目录交给现有 Caddy / Nginx 托管：%s\n' "$DIM" "$R"
  else
    sb_warn "检测到本机已运行系统级 caddy.service，未改写 /etc/caddy/Caddyfile。"
    printf '  %s请将以下站点块手动添加到 /etc/caddy/Caddyfile 并执行 systemctl reload caddy：%s\n' "$DIM" "$R"
  fi
  cat <<EOF

  ${dom} {
      @subfile path_regexp ^/[0-9a-fA-F-]+/(clmi\.yaml|sub\.txt|links\.txt|sbox\.json)$
      handle @subfile {
          root * ${SBOX_SUB_PUBLIC_DIR}
          file_server
      }
      handle {
          respond 404
      }
  }
EOF
}

_cs_download_bin() {
  local tag="${1:-}" ver arch url tmpdir new_bin
  arch="$(sb_arch)" || return 1
  [[ -n "$tag" ]] || tag="$(sb_github_latest_tag 'caddyserver/caddy')"
  [[ -n "$tag" ]] || { sb_err "无法获取 Caddy 最新版本号"; return 1; }
  ver="${tag#v}"
  url="https://github.com/caddyserver/caddy/releases/download/v${ver}/caddy_${ver}_linux_${arch}.tar.gz"
  tmpdir="$(mktemp -d /tmp/.sbox-caddy.XXXXXX)"
  trap "rm -rf '${tmpdir}'; trap - RETURN" RETURN

  sb_info "下载官方 Caddy v${ver} (${arch})..."
  sb_download "$url" "$tmpdir/caddy.tar.gz" || return 1
  tar -xzf "$tmpdir/caddy.tar.gz" -C "$tmpdir" caddy 2>/dev/null || { sb_err "解压 Caddy 失败"; return 1; }
  new_bin="$tmpdir/caddy"
  [[ -f "$new_bin" ]] || { sb_err "压缩包内未找到 caddy"; return 1; }
  chmod 755 "$new_bin"
  "$new_bin" version >/dev/null 2>&1 || { sb_err "下载的 Caddy 无法执行"; return 1; }
  sb_backup_and_swap "$CS_BIN" "$new_bin"
  sb_ok "Caddy 已就绪 ($(_cs_ver))"
}

_cs_write_caddyfile() {
  local dom="$1" tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.Caddyfile.XXXXXX")"
  cat > "$tmp" <<EOF
${dom} {
	encode gzip
	@subfile path_regexp ^/[0-9a-fA-F-]+/(clmi\.yaml|sub\.txt|links\.txt|sbox\.json)$
	handle @subfile {
		root * ${SBOX_SUB_PUBLIC_DIR}
		file_server
	}
	handle {
		respond 404
	}
}
EOF
  sb_atomic_write "$tmp" "$CS_FILE" 600
}

_cs_write_service() {
  local unit tmp
  mkdir -p "${SBOX_DATA_DIR}/caddy-data" "${SBOX_DATA_DIR}/caddy-config"
  chmod 700 "${SBOX_DATA_DIR}/caddy-data" "${SBOX_DATA_DIR}/caddy-config"
  unit="${SBOX_SYSTEMD_DIR}/${CS_SVC}.service"
  tmp="$(mktemp /tmp/.cs-unit.XXXXXX)"
  cat > "$tmp" <<EOF
[Unit]
Description=sbox-kit Managed Caddy HTTPS Subscription Service
After=network-online.target nftables.service
Wants=network-online.target

[Service]
Type=simple
NoNewPrivileges=yes
AmbientCapabilities=CAP_NET_BIND_SERVICE
Environment="GOMEMLIMIT=40MiB"
Environment="XDG_DATA_HOME=${SBOX_DATA_DIR}/caddy-data"
Environment="XDG_CONFIG_HOME=${SBOX_DATA_DIR}/caddy-config"
ExecStart=${CS_BIN} run --config ${CS_FILE} --adapter caddyfile
ExecReload=${CS_BIN} reload --config ${CS_FILE} --adapter caddyfile --force
Restart=on-failure
RestartSec=5s
MemoryHigh=48M
MemoryMax=96M

[Install]
WantedBy=multi-user.target
EOF
  sb_atomic_write "$tmp" "$unit" 644
  systemctl daemon-reload
  systemctl enable "${CS_SVC}.service" >/dev/null 2>&1 || true
}

_cs_disable_sub_httpd_if_on() {
  local sh_pf sh_kind="custom"
  sh_pf="$(sb_plugin_find_by_id sub-httpd 2>/dev/null || true)"
  [[ -n "$sh_pf" ]] || return 0
  [[ "$sh_pf" == "$SBOX_PLUGINS_OFFICIAL/"* ]] && sh_kind="official"
  if sb_plugin_is_enabled sub-httpd "$sh_kind"; then
    ( sb_plugin_toggle "sub-httpd" "$sh_kind" || true )
    sb_info "已自动停用明文「订阅直链」插件，避免多开明文端口。"
  fi
}

_cs_apply_domain() {
  local dom="$1" owner
  dom="$(_cs_normalize_domain "$dom")"
  sb_validate_host "$dom" || { sb_err "域名格式无效: ${dom}"; return 1; }
  owner="$(_cs_port_owner_state)"

  if [[ "$owner" == "sys_caddy" || "$owner" == "other" ]]; then
    _cs_set_meta "external" "$dom"
    _cs_disable_sub_httpd_if_on
    sb_set --arg u "https://${dom}" '.subscription.hosting = "static_dir" | .subscription.public_url = $u'
    sb_render_subscriptions || true
    _cs_print_snippet "$dom" "$owner"
    return 0
  fi

  [[ -x "$CS_BIN" ]] || _cs_download_bin || return 1
  _cs_write_caddyfile "$dom"
  if ! "$CS_BIN" validate --config "$CS_FILE" --adapter caddyfile >/dev/null 2>&1; then
    sb_err "Caddyfile 校验未通过："
    "$CS_BIN" validate --config "$CS_FILE" --adapter caddyfile >&2 || true
    return 1
  fi
  _cs_set_meta "managed" "$dom"
  _cs_write_service
  systemctl restart "${CS_SVC}.service" || true
  sleep 2
  _cs_disable_sub_httpd_if_on
  sb_set --arg u "https://${dom}" '.subscription.hosting = "static_dir" | .subscription.public_url = $u'
  sb_render_subscriptions || true
  if systemctl is-active --quiet "${CS_SVC}.service" 2>/dev/null; then
    sb_ok "Caddy HTTPS 域名托管已启动：https://${dom}"
    sb_info "提示：首次申请 SSL 证书需保证域名已解析到本机，且 80/443 (TCP) 可从公网访问。"
    sb_firewall_hint 1 || true
  else
    sb_warn "sbox-caddy 未能正常运行，请确认域名已解析到本机且 80/443 未被占用。"
  fi
}

plugin_status() {
  local mode dom
  mode="$(_cs_get '.mode' '')"
  dom="$(_cs_get '.domain' '')"
  if [[ -z "$dom" ]]; then
    printf '尚未绑定域名\n'
  elif [[ "$mode" == "managed" ]]; then
    printf 'https://%s %s\n' "$dom" "$(sb_service_badge "$CS_SVC")"
  else
    printf 'https://%s (沿用本机现有服务)\n' "$dom"
  fi
}

plugin_ports() {
  [[ -s "$CS_META" && "$(_cs_get '.mode' '')" == "managed" ]] || return 0
  printf '80|tcp|Caddy-HTTP\n'
  printf '443|tcp|Caddy-HTTPS\n'
}

plugin_install() {
  [[ -t 0 ]] || return 0
  local owner dom=""
  owner="$(_cs_port_owner_state)"
  echo ""
  if [[ "$owner" == "free" ]]; then
    sb_info "检测到本机 80/443 空闲，可由本插件独立托管 Caddy 自动申请 HTTPS 证书。"
  elif [[ "$owner" == "sys_caddy" ]]; then
    sb_warn "检测到本机已运行系统 caddy.service：本插件不会改写 /etc/caddy/Caddyfile，仅生成配置片段并切换订阅链接为 HTTPS。"
  else
    sb_warn "检测到本机 80/443 已被其他程序占用：本插件不会抢占端口，仅生成参考配置并切换订阅链接为 HTTPS。"
  fi
  read -r -p "请输入已解析到本机的订阅域名（如 sub.example.com，留空稍后配）: " dom || return 0
  dom="$(_sb_trim "$dom")"
  [[ -n "$dom" ]] && _cs_apply_domain "$dom" || sb_info "已跳过域名绑定，稍后可在插件页 [1] 绑定。"
}

plugin_enable() {
  if [[ "$(_cs_get '.mode' '')" == "managed" && -f "${SBOX_SYSTEMD_DIR}/${CS_SVC}.service" ]]; then
    systemctl enable --now "${CS_SVC}.service" 2>/dev/null || true
  fi
  local dom; dom="$(_cs_get '.domain' '')"
  [[ -n "$dom" ]] && sb_set --arg u "https://${dom}" '.subscription.hosting = "static_dir" | .subscription.public_url = $u'
}

plugin_disable() {
  systemctl disable --now "${CS_SVC}.service" 2>/dev/null || true
  local dom; dom="$(_cs_get '.domain' '')"
  if [[ -n "$dom" && "$(sb_get '.subscription.public_url' '')" == "https://${dom}" ]]; then
    sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  fi
  sb_info "已停用 Caddy 域名托管。"
}

plugin_uninstall() {
  local force="${1:-0}" dom=""
  [[ -f "$CS_META" ]] && dom="$(_cs_get '.domain' '')"
  systemctl disable --now "${CS_SVC}.service" 2>/dev/null || true
  rm -f "${SBOX_SYSTEMD_DIR}/${CS_SVC}.service" "$CS_META" "$CS_FILE" "$SBOX_BAK_DIR/caddy.bak"
  rm -rf "${SBOX_DATA_DIR}/caddy-data" "${SBOX_DATA_DIR}/caddy-config"
  systemctl daemon-reload
  if [[ -n "$dom" && "$(sb_get '.subscription.public_url' '')" == "https://${dom}" ]]; then
    sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  fi
  [[ "$force" == "1" ]] && { rm -f "$CS_BIN"; return 0; }
  if [[ -f "$CS_BIN" ]]; then
    local yn=""
    read -r -p "是否一并删除 ${CS_BIN}? [Y/n]: " yn || true
    [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] && rm -f "$CS_BIN"
  fi
}

plugin_upgrade() {
  [[ -x "$CS_BIN" ]] || return 0
  local cur lat
  cur="$(_cs_ver)"; lat="$(sb_github_latest_tag 'caddyserver/caddy')"
  printf '  Caddy 当前: %s  |  最新: %s\n' "$cur" "${lat:-查询失败}"
  [[ -n "$lat" ]] || return 1
  [[ "${cur#v}" == "${lat#v}" ]] && { sb_ok "Caddy 已是最新 (${cur})"; return 0; }
  local yn=""
  read -r -p "升级 Caddy 至 ${lat}? [Y/n]: " yn || return 0
  [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || return 0
  _cs_download_bin "$lat" || return 1
  if systemctl list-unit-files "${CS_SVC}.service" 2>/dev/null | grep -q "^${CS_SVC}\.service"; then
    systemctl restart "${CS_SVC}.service" || true; sleep 2
    if systemctl is-active --quiet "${CS_SVC}.service" 2>/dev/null; then
      sb_ok "Caddy 升级并重启成功 (${lat})"
    else
      sb_err "新版 Caddy 启动失败，正在回滚..."
      sb_rollback_bin "$CS_BIN" && systemctl restart "${CS_SVC}.service" || true
      return 1
    fi
  fi
}

plugin_menu() {
  while true; do
    local mode dom st_line
    mode="$(_cs_get '.mode' '')"
    dom="$(_cs_get '.domain' '')"
    if [[ -z "$dom" ]]; then
      st_line="运行 : 尚未绑定域名"
    elif [[ "$mode" == "managed" ]]; then
      st_line="运行 : 独立托管 $(sb_service_badge "$CS_SVC") (Caddy $(_cs_ver))  |  https://${dom}"
    else
      st_line="运行 : 外部已有服务 (未改系统 Caddy)  |  https://${dom}"
    fi
    sb_plugin_header "$st_line"
    sb_menu_row "1" "$CYAN" "绑定域名" "设置或更换订阅域名并启用 HTTPS 托管" 12
    sb_menu_row "2" "$CYAN" "查看配置" "打印 Caddy 站点块参考配置" 12
    [[ "$mode" == "managed" ]] && sb_menu_row "3" "$CYAN" "重启服务" "重启 sbox-caddy 并查看运行状态" 12
    [[ "$mode" == "managed" ]] && sb_menu_row "4" "$CYAN" "放行端口" "检查并在防火墙一键放行 80/443 (TCP)" 12
    sb_plugin_footer_render

    local sel="" rc=0
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        local nd=""
        read -r -p "已解析到本机的订阅域名（留空取消）: " nd || continue
        nd="$(_sb_trim "$nd")"
        [[ -n "$nd" ]] && (_cs_apply_domain "$nd" || true)
        _sb_pause
        ;;
      2) _cs_print_snippet "${dom:-sub.example.com}" "$(_cs_port_owner_state)"; _sb_pause ;;
      3)
        [[ "$mode" == "managed" ]] || { sb_warn "当前未由本插件托管 Caddy"; continue; }
        systemctl restart "${CS_SVC}.service" || true; sleep 1
        sb_ok "状态: $(sb_service_badge "$CS_SVC")"; _sb_pause
        ;;
      4) [[ "$mode" == "managed" ]] && { sb_firewall_hint 1 || true; _sb_pause; } || sb_warn "无效输入" ;;
      0|"") return 0 ;;
      *)
        sb_plugin_footer_handle "$sel" || rc=$?
        [[ "$rc" -eq 99 ]] && return 0
        [[ "$rc" -eq 1 ]] && sb_warn "无效输入"
        ;;
    esac
  done
}
