#!/usr/bin/env bash
# official-plugins/sub-httpd.sh - 内置轻量订阅直链服务（busybox httpd，支持常驻与临时阅后即焚）
PLUGIN_API="1"
PLUGIN_ID="sub-httpd"
PLUGIN_NAME="订阅直链"
PLUGIN_DESC="无域名/无反代时提供整份订阅链接与二维码（支持常驻端口自动提示放行，或 5 分钟临时直链用完自动关停）。"
PLUGIN_KEY="s"

SH_META="${SBOX_DATA_DIR}/sub-httpd.json"
SH_SVC="sbox-sub-httpd"
SH_TEMP_PID="/run/sbox-sub-httpd-temp.pid"

_sh_busybox_bin() {
  local bb list
  bb="$(command -v busybox 2>/dev/null || true)"
  [[ -n "$bb" ]] || return 1
  list="$("$bb" --list 2>/dev/null || true)"
  [[ $'\n'"$list"$'\n' == *$'\nhttpd\n'* ]] || return 1
  printf '%s' "$bb"
}

_sh_ensure_busybox() {
  if _sh_busybox_bin >/dev/null 2>&1; then
    return 0
  fi
  sb_info "正在安装极轻量工具 busybox（提供微型静态 HTTP，内存占用 <2MB）..."
  apt-get update -qq && apt-get install -y -qq busybox >/dev/null 2>&1 || apt-get install -y -qq busybox-static >/dev/null 2>&1 || true
  if _sh_busybox_bin >/dev/null 2>&1; then
    sb_ok "busybox 就绪"
    return 0
  fi
  sb_err "未找到支持 httpd 的 busybox，无法启动订阅直链服务。"
  return 1
}

_sh_pick_free_port() {
  local used=() p
  for p in vless hy2 tuic5 anytls vmess; do
    used+=("$(sb_get ".protocols.${p}.port" '')")
  done
  sb_rand_port "${used[@]}"
}

_sh_ensure_meta() {
  if [[ ! -f "$SH_META" ]]; then
    local p tmp
    p="$(_sh_pick_free_port)"
    tmp="$(mktemp "$SBOX_DATA_DIR/.sub-httpd.XXXXXX")"
    "$JQ_BIN" -n --argjson port "$p" '{mode:"daemon", port:$port, public_host:"", temp_mins:5}' > "$tmp"
    sb_atomic_write "$tmp" "$SH_META" 600
  fi
}

_sh_get() {
  _sh_ensure_meta
  "$JQ_BIN" -r "($1) // empty" "$SH_META" 2>/dev/null || printf '%s' "${2:-}"
}

_sh_set() {
  _sh_ensure_meta
  local tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.sub-httpd.XXXXXX")"
  if "$JQ_BIN" "$@" "$SH_META" > "$tmp" && "$JQ_BIN" empty "$tmp" 2>/dev/null; then
    sb_atomic_write "$tmp" "$SH_META" 600
  else
    rm -f "$tmp"
    sb_err "更新 sub-httpd.json 失败"
    return 1
  fi
}

_sh_format_host_for_url() {
  local h="$1"
  if [[ "$h" == *:* && "$h" != \[*\] ]]; then
    printf '[%s]' "$h"
  else
    printf '%s' "$h"
  fi
}

_sh_effective_host() {
  local h
  h="$(_sh_get '.public_host')"
  if [[ -z "$h" ]]; then
    h="$(sb_get '.host.domain' '')"
  fi
  if [[ -z "$h" ]]; then
    h="$(sb_get '.host.v4_addr' '')"
  fi
  if [[ -z "$h" ]]; then
    h="$(sb_detect_ip4)"
  fi
  if [[ -z "$h" ]]; then
    h="$(sb_get '.host.v6_addr' '')"
    [[ -n "$h" ]] || h="$(sb_detect_ip6)"
  fi
  printf '%s' "$h"
}

_sh_ensure_index_guards() {
  sb_ensure_dirs
  # 放空 index.html 防止目录浏览泄露 Token 与文件名
  : > "$SBOX_SUB_PUBLIC_DIR/index.html"
  chmod 644 "$SBOX_SUB_PUBLIC_DIR/index.html"
  local sdir
  sdir="$(sb_sub_dir_current 2>/dev/null || true)"
  if [[ -n "$sdir" && -d "$sdir" ]]; then
    : > "$sdir/index.html"
    chmod 644 "$sdir/index.html"
  fi
}

_sh_sync_profile_url() {
  local mode port host url cur_hosting
  mode="$(_sh_get '.mode' 'daemon')"
  port="$(_sh_get '.port' '38888')"
  cur_hosting="$(sb_get '.subscription.hosting' 'none')"

  if [[ "$mode" == "daemon" ]]; then
    host="$(_sh_effective_host)"
    if [[ -n "$host" ]]; then
      url="http://$(_sh_format_host_for_url "$host"):${port}"
      sb_set --arg u "$url" '.subscription.hosting = "builtin" | .subscription.public_url = $u'
    else
      sb_set '.subscription.hosting = "builtin"'
    fi
  elif [[ "$cur_hosting" == "builtin" ]]; then
    sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  fi
}

_sh_stop_temp() {
  if [[ -f "$SH_TEMP_PID" ]]; then
    local tpid
    tpid="$(cat "$SH_TEMP_PID" 2>/dev/null || true)"
    if [[ -n "$tpid" ]] && kill -0 "$tpid" 2>/dev/null; then
      kill "$tpid" 2>/dev/null || true
    fi
    rm -f "$SH_TEMP_PID"
  fi
}

_sh_temp_running() {
  [[ -f "$SH_TEMP_PID" ]] || return 1
  local tpid
  tpid="$(cat "$SH_TEMP_PID" 2>/dev/null || true)"
  [[ -n "$tpid" ]] && kill -0 "$tpid" 2>/dev/null
}

_sh_write_service() {
  local bb port bind_addr unit tmp
  bb="$(_sh_busybox_bin)" || return 1
  port="$(_sh_get '.port' '38888')"
  if [[ -r /proc/net/if_inet6 ]]; then
    bind_addr="[::]:${port}"
  else
    bind_addr="0.0.0.0:${port}"
  fi
  _sh_ensure_index_guards

  unit="${SBOX_SYSTEMD_DIR}/${SH_SVC}.service"
  tmp="$(mktemp /tmp/.sh-unit.XXXXXX)"
  cat > "$tmp" <<EOF
[Unit]
Description=sbox-kit Lightweight Subscription HTTP Service
After=network-online.target nftables.service
Wants=network-online.target

[Service]
Type=simple
User=nobody
Group=nogroup
NoNewPrivileges=yes
ExecStart=${bb} httpd -f -p ${bind_addr} -h ${SBOX_SUB_PUBLIC_DIR}
Restart=on-failure
RestartSec=3
MemoryHigh=8M
MemoryMax=16M

[Install]
WantedBy=multi-user.target
EOF
  sb_atomic_write "$tmp" "$unit" 644
  systemctl daemon-reload
  systemctl enable "${SH_SVC}.service" >/dev/null 2>&1 || true
}

_sh_start_temp() {
  local bb port mins bind_addr host url tok sdir
  bb="$(_sh_busybox_bin)" || { _sh_ensure_busybox && bb="$(_sh_busybox_bin)"; } || return 1
  port="$(_sh_get '.port' '38888')"
  mins="$(_sh_get '.temp_mins' '5')"
  [[ "$mins" =~ ^[0-9]+$ && "$mins" -ge 1 ]] || mins=5
  if [[ -r /proc/net/if_inet6 ]]; then
    bind_addr="[::]:${port}"
  else
    bind_addr="0.0.0.0:${port}"
  fi
  _sh_stop_temp
  _sh_ensure_index_guards
  sb_render_subscriptions || true

  local secs=$((mins * 60))
  nohup timeout "$secs" "$bb" httpd -f -p "$bind_addr" -h "$SBOX_SUB_PUBLIC_DIR" -u nobody:nogroup >/dev/null 2>&1 &
  local tpid=$!
  echo "$tpid" > "$SH_TEMP_PID"
  chmod 600 "$SH_TEMP_PID"
  sleep 0.5
  if ! kill -0 "$tpid" 2>/dev/null; then
    rm -f "$SH_TEMP_PID"
    sb_err "临时订阅直链启动失败（端口 ${port} 可能被占用）"
    return 1
  fi

  host="$(_sh_effective_host)"
  url="http://$(_sh_format_host_for_url "${host:-<你的服务器IP>}"):${port}"
  tok="$(sb_get '.subscription.token' '')"
  sdir="$(sb_sub_dir_current 2>/dev/null || true)"
  sb_ok "临时订阅直链已开启（将在 ${mins} 分钟后自动关闭并释放端口 ${port}）"
  [[ -f "$sdir/clmi.yaml" ]] && printf '  Clash 订阅   : %s/%s/clmi.yaml\n' "$url" "$tok"
  [[ -f "$sdir/sub.txt" ]]   && printf '  通用链接订阅 : %s/%s/sub.txt\n' "$url" "$tok"
  [[ -f "$sdir/sbox.json" ]] && printf '  sing-box 原生: %s/%s/sbox.json\n' "$url" "$tok"
  sb_firewall_hint 1 || true
}

_sh_print_urls() {
  local mode port host url tok sdir
  mode="$(_sh_get '.mode' 'daemon')"
  port="$(_sh_get '.port' '38888')"
  host="$(_sh_effective_host)"
  url="http://$(_sh_format_host_for_url "${host:-<你的服务器IP>}"):${port}"
  tok="$(sb_get '.subscription.token' '')"
  sdir="$(sb_sub_dir_current 2>/dev/null || true)"
  if [[ -z "$tok" || -z "$sdir" ]]; then
    sb_warn "尚未生成订阅文件，正在自动刷新..."
    sb_render_subscriptions || return 1
    tok="$(sb_get '.subscription.token' '')"
    sdir="$(sb_sub_dir_current 2>/dev/null || true)"
  fi
  echo ""
  if [[ -f "$sdir/clmi.yaml" ]]; then
    printf '  Clash 订阅   : %s/%s/clmi.yaml\n' "$url" "$tok"
  fi
  if [[ -f "$sdir/sub.txt" ]]; then
    printf '  通用链接订阅 : %s/%s/sub.txt\n' "$url" "$tok"
  fi
  if [[ -f "$sdir/sbox.json" ]]; then
    printf '  sing-box 原生: %s/%s/sbox.json\n' "$url" "$tok"
  fi
  if [[ "$mode" == "temp" ]] && ! _sh_temp_running; then
    sb_warn "当前为临时直链模式且尚未启动，请先选 [2] 开启 5 分钟临时直链后再用手机拉取。"
  fi
}

plugin_status() {
  _sh_ensure_meta
  local mode port
  mode="$(_sh_get '.mode' 'daemon')"
  port="$(_sh_get '.port' '38888')"
  if [[ "$mode" == "daemon" ]]; then
    printf '常驻 :%s %s\n' "$port" "$(sb_service_badge "$SH_SVC")"
  elif _sh_temp_running; then
    printf '%s临时运行中 :%s%s\n' "$GREEN" "$port" "$R"
  else
    printf '临时模式 (平时0端口)\n'
  fi
}

plugin_patch_sub() {
  # 每次刷新订阅时顺手保证防目录浏览空文件到位
  _sh_ensure_index_guards
}

plugin_install() {
  _sh_ensure_busybox || return 1
  _sh_ensure_meta
  local cur_hosting
  cur_hosting="$(sb_get '.subscription.hosting' 'none')"
  if [[ "$cur_hosting" == "static_dir" ]]; then
    sb_warn "检测到当前已配置由 Caddy/Nginx 静态托管订阅，启用订阅直链会改为内置直链托管。"
  fi

  local m="1" port def_p
  def_p="$(_sh_get '.port' '38888')"
  if [[ -t 0 ]]; then
    echo ""
    printf '  请选择订阅直链模式：\n'
    printf '    %s[1]%s 常驻直链    随时可用，客户端可自动定时更新订阅（推荐）\n' "$CYAN" "$R"
    printf '    %s[2]%s 临时直链    平时 0 进程 0 端口，需要导入时进 [s] 临时开 5 分钟\n' "$CYAN" "$R"
    read -r -p "  请选择 [1-2，回车默认 1]: " m || m="1"
    m="$(_sb_trim "${m:-1}")"
    read -r -p "  订阅直链监听端口 [回车用随机 ${def_p}]: " port || port=""
    port="$(_sb_trim "$port")"
    if [[ -n "$port" ]]; then
      if sb_valid_port "$port"; then
        _sh_set --argjson p "$port" '.port = $p'
      else
        sb_warn "端口无效，已使用随机端口 ${def_p}"
      fi
    fi
  fi

  if [[ "$m" == "2" ]]; then
    _sh_set '.mode = "temp"'
    systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
    _sh_sync_profile_url
    sb_ok "订阅直链已设为【临时模式】（平时 0 端口，需要导入时在主菜单按 [s] 临时开启）"
  else
    _sh_set '.mode = "daemon"'
    _sh_write_service
    systemctl restart "${SH_SVC}.service" || true
    _sh_sync_profile_url
    sb_ok "常驻订阅直链已启动（端口 $(_sh_get '.port')，将在防火墙提示中一并列出放行）"
  fi
}

plugin_enable() {
  _sh_ensure_meta
  if [[ "$(_sh_get '.mode' 'daemon')" == "daemon" ]]; then
    _sh_write_service || return 0
    systemctl enable --now "${SH_SVC}.service" 2>/dev/null || true
    _sh_sync_profile_url
    sb_info "已恢复启动订阅直链服务 (:$(_sh_get '.port'))"
  fi
}

plugin_disable() {
  _sh_stop_temp
  systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
  if [[ "$(sb_get '.subscription.hosting' 'none')" == "builtin" ]]; then
    sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  fi
  sb_info "已停止订阅直链服务"
}

plugin_uninstall() {
  local force="${1:-0}"
  local cur_p=""
  [[ -f "$SH_META" ]] && cur_p="$(_sh_get '.port' '')"
  _sh_stop_temp
  systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
  rm -f "${SBOX_SYSTEMD_DIR}/${SH_SVC}.service" "$SH_META" "$SBOX_SUB_PUBLIC_DIR/index.html"
  systemctl daemon-reload
  if [[ "$(sb_get '.subscription.hosting' 'none')" == "builtin" ]]; then
    sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  fi
  if [[ "$force" != "1" && -n "$cur_p" ]]; then
    sb_info "提示：如曾在防火墙放行过订阅直链端口 ${cur_p}/tcp，可手动回收。"
  fi
}

plugin_menu() {
  _sh_ensure_meta
  while true; do
    local mode port host
    mode="$(_sh_get '.mode' 'daemon')"
    port="$(_sh_get '.port' '38888')"
    host="$(_sh_effective_host)"
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                   🔗 订阅直链管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    if [[ "$mode" == "daemon" ]]; then
      printf '  运行模式 : 常驻直链  %s\n' "$(sb_service_badge "$SH_SVC")"
    else
      printf '  运行模式 : 临时直链 (5 分钟自动关)  %s\n' "$(_sh_temp_running && echo "${GREEN}● 运行中${R}" || echo "${DIM}○ 未开启 (0 端口)${R}")"
    fi
    printf '  监听端口 : %s/TCP   |   对外地址: %s\n' "$port" "${host:-自动检测}"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  [1] 查看当前整份订阅链接\n'
    if [[ "$mode" == "daemon" ]]; then
      printf '  [2] 重启常驻直链服务\n'
    else
      printf '  [2] 立即开启 5 分钟临时直链 (扫完自动关)\n'
    fi
    printf '  [3] 切换运行模式 (常驻直链 ↔ 临时阅后即焚)\n'
    printf '  [4] 修改直链端口 / 绑定订阅域名 (可选，默认自动用本机 IP)\n'
    printf '  [5] 检查并放行订阅端口 (防火墙提示)\n'
    if [[ "$mode" == "temp" ]] && _sh_temp_running; then
      printf '  [6] 立即手动关闭临时直链\n'
    fi
    printf '  [0] 返回\n'
    local sel=""
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        _sh_print_urls || true
        _sb_pause
        ;;
      2)
        if [[ "$mode" == "daemon" ]]; then
          _sh_write_service && systemctl restart "${SH_SVC}.service" && sleep 0.5
          sb_ok "常驻直链状态: $(sb_service_badge "$SH_SVC")"
        else
          _sh_start_temp || true
          _sb_pause
        fi
        ;;
      3)
        if [[ "$mode" == "daemon" ]]; then
          systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
          _sh_set '.mode = "temp"'
          _sh_sync_profile_url
          sb_ok "已切换为【临时模式】（常驻服务已停止，平时 0 进程 0 端口）"
        else
          _sh_stop_temp
          _sh_ensure_busybox || continue
          _sh_set '.mode = "daemon"'
          _sh_write_service
          systemctl restart "${SH_SVC}.service" || true
          _sh_sync_profile_url
          sb_ok "已切换为【常驻模式】并启动订阅直链 (端口 ${port})"
          sb_firewall_hint 1 || true
        fi
        ;;
      4)
        local np="" nh=""
        read -r -p "新的直链端口 (当前 ${port}，留空不改): " np || continue
        np="$(_sb_trim "$np")"
        if [[ -n "$np" ]]; then
          if sb_valid_port "$np"; then
            _sh_set --argjson p "$np" '.port = $p'
            port="$np"
          else
            sb_err "端口无效 (需 1~65535)"
            continue
          fi
        fi
        read -r -p "绑定订阅域名 (仅在已解析域名或 NAT 入口不同时填写，普通机器留空自动用本机 IP，输入 auto 恢复自动): " nh || continue
        nh="$(_sb_trim "$nh")"
        if [[ "$nh" == "auto" ]]; then
          _sh_set '.public_host = ""'
        elif [[ -n "$nh" ]]; then
          if sb_validate_host "$nh"; then
            _sh_set --arg h "$nh" '.public_host = $h'
          else
            sb_err "地址格式无效"
            continue
          fi
        fi
        if [[ "$mode" == "daemon" ]]; then
          _sh_write_service
          systemctl restart "${SH_SVC}.service" || true
          _sh_sync_profile_url
          sb_ok "已更新直链配置并重启服务"
          sb_firewall_hint 1 || true
        else
          sb_ok "已保存新的临时直链参数"
        fi
        ;;
      5)
        sb_firewall_hint 1 || true
        _sb_pause
        ;;
      6)
        _sh_stop_temp
        sb_ok "临时直链已手动关闭"
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
