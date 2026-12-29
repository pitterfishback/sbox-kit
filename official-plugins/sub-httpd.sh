#!/usr/bin/env bash
# official-plugins/sub-httpd.sh - 内置轻量订阅直链服务（busybox httpd，支持常驻与 5 分钟临时）
PLUGIN_API="1"
PLUGIN_ID="sub-httpd"
PLUGIN_NAME="订阅直链"
PLUGIN_DESC="无域名/无反代时提供整份订阅链接与二维码（常驻端口自动提示放行，或 5 分钟临时阅后即焚）。"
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
  _sh_busybox_bin >/dev/null 2>&1 && return 0
  sb_info "正在安装极轻量工具 busybox（提供微型静态 HTTP，内存 <2MB）..."
  apt-get update -qq >/dev/null 2>&1 || true
  apt-get install -y -qq busybox >/dev/null 2>&1 || apt-get install -y -qq busybox-static >/dev/null 2>&1 || true
  _sh_busybox_bin >/dev/null 2>&1 && { sb_ok "busybox 就绪"; return 0; }
  sb_err "未找到支持 httpd 的 busybox。"
  return 1
}

_sh_ensure_meta() {
  if [[ ! -f "$SH_META" ]]; then
    local used=() p tmp
    for p in vless hy2 tuic5 anytls vmess; do used+=("$(sb_get ".protocols.${p}.port" '')"); done
    p="$(sb_rand_port "${used[@]}")"
    tmp="$(mktemp "$SBOX_DATA_DIR/.sub-httpd.XXXXXX")"
    "$JQ_BIN" -n --argjson port "$p" '{mode:"daemon", port:$port, public_host:"", temp_mins:5}' > "$tmp"
    sb_atomic_write "$tmp" "$SH_META" 600
  fi
}

_sh_get() { _sh_ensure_meta; sb_json_get "$SH_META" "$1" "${2:-}"; }
_sh_set() { _sh_ensure_meta; sb_json_set "$SH_META" "$@"; }

_sh_effective_host() {
  local h
  h="$(_sh_get '.public_host')"
  [[ -n "$h" ]] || h="$(sb_get '.host.domain' '')"
  [[ -n "$h" ]] || h="$(sb_get '.host.v4_addr' '')"
  [[ -n "$h" ]] || h="$(sb_detect_ip4)"
  [[ -n "$h" ]] || h="$(sb_get '.host.v6_addr' '')"
  [[ -n "$h" ]] || h="$(sb_detect_ip6)"
  printf '%s' "$h"
}

_sh_url_base() {
  local host port
  host="$(_sh_effective_host)"
  port="$(_sh_get '.port' '38888')"
  [[ "$host" == *:* && "$host" != \[*\] ]] && host="[${host}]"
  printf 'http://%s:%s' "${host:-<你的服务器IP>}" "$port"
}

_sh_ensure_index_guards() {
  sb_ensure_dirs
  : > "$SBOX_SUB_PUBLIC_DIR/index.html"; chmod 644 "$SBOX_SUB_PUBLIC_DIR/index.html"
  local sdir
  sdir="$(sb_sub_dir_current 2>/dev/null || true)"
  [[ -n "$sdir" && -d "$sdir" ]] && { : > "$sdir/index.html"; chmod 644 "$sdir/index.html"; }
}

_sh_sync_profile_url() {
  local mode cur_hosting
  mode="$(_sh_get '.mode' 'daemon')"
  cur_hosting="$(sb_get '.subscription.hosting' 'none')"
  if [[ "$mode" == "daemon" ]]; then
    local host
    host="$(_sh_effective_host)"
    if [[ -n "$host" ]]; then
      sb_set --arg u "$(_sh_url_base)" '.subscription.hosting = "builtin" | .subscription.public_url = $u'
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
    [[ -n "$tpid" ]] && kill -0 "$tpid" 2>/dev/null && kill "$tpid" 2>/dev/null || true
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
  [[ -r /proc/net/if_inet6 ]] && bind_addr="[::]:${port}" || bind_addr="0.0.0.0:${port}"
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
  local bb port mins bind_addr secs tpid
  bb="$(_sh_busybox_bin)" || { _sh_ensure_busybox && bb="$(_sh_busybox_bin)"; } || return 1
  port="$(_sh_get '.port' '38888')"
  mins="$(_sh_get '.temp_mins' '5')"
  [[ "$mins" =~ ^[0-9]+$ && "$mins" -ge 1 ]] || mins=5
  [[ -r /proc/net/if_inet6 ]] && bind_addr="[::]:${port}" || bind_addr="0.0.0.0:${port}"
  _sh_stop_temp; _sh_ensure_index_guards; sb_render_subscriptions || true
  secs=$((mins * 60))
  nohup timeout "$secs" "$bb" httpd -f -p "$bind_addr" -h "$SBOX_SUB_PUBLIC_DIR" -u nobody:nogroup >/dev/null 2>&1 &
  tpid=$!; echo "$tpid" > "$SH_TEMP_PID"; chmod 600 "$SH_TEMP_PID"
  sleep 0.5
  if ! kill -0 "$tpid" 2>/dev/null; then
    rm -f "$SH_TEMP_PID"; sb_err "临时直链启动失败（端口 ${port} 可能被占用）"; return 1
  fi
  sb_ok "临时订阅直链已开启（${mins} 分钟后自动关闭，端口 ${port}）"
  _sh_print_urls
  sb_firewall_hint 1 || true
}

_sh_print_urls() {
  local url tok sdir
  url="$(_sh_url_base)"
  tok="$(sb_get '.subscription.token' '')"
  sdir="$(sb_sub_dir_current 2>/dev/null || true)"
  [[ -n "$tok" && -n "$sdir" ]] || { sb_render_subscriptions || return 1; tok="$(sb_get '.subscription.token' '')"; sdir="$(sb_sub_dir_current)"; }
  echo ""
  [[ -f "$sdir/clmi.yaml" ]] && printf '  Clash 订阅   : %s/%s/clmi.yaml\n' "$url" "$tok"
  [[ -f "$sdir/sub.txt" ]]   && printf '  通用链接订阅 : %s/%s/sub.txt\n' "$url" "$tok"
  [[ -f "$sdir/sbox.json" ]] && printf '  sing-box 原生: %s/%s/sbox.json\n' "$url" "$tok"
  if [[ "$(_sh_get '.mode' 'daemon')" == "temp" ]] && ! _sh_temp_running; then
    sb_warn "当前为临时模式且未启动，请先选 [2] 开启 5 分钟临时直链。"
  fi
}

plugin_status() {
  _sh_ensure_meta
  local mode port
  mode="$(_sh_get '.mode' 'daemon')"; port="$(_sh_get '.port' '38888')"
  if [[ "$mode" == "daemon" ]]; then
    printf '常驻 :%s %s\n' "$port" "$(sb_service_badge "$SH_SVC")"
  elif _sh_temp_running; then
    printf '%s临时运行中 :%s%s\n' "$GREEN" "$port" "$R"
  else
    printf '临时模式 (0 端口)\n'
  fi
}

plugin_ports() {
  [[ -s "$SH_META" ]] || return 0
  local sh_mode sh_port
  sh_mode="$(_sh_get '.mode' 'daemon')"
  sh_port="$(_sh_get '.port' '')"
  if [[ "$sh_mode" == "daemon" ]] || _sh_temp_running; then
    sb_valid_port "$sh_port" && printf '%s|tcp|订阅直链\n' "$sh_port"
  fi
}

plugin_health() {
  [[ -s "$SH_META" ]] || return 0
  local sp code
  sp="$(_sh_get '.port' '')"
  if sb_valid_port "$sp"; then
    code="$(curl -4s -o /dev/null -w '%{http_code}' --connect-timeout 2 "http://127.0.0.1:${sp}/" 2>/dev/null || true)"
    [[ -n "$code" ]] || code="000"
    printf '      └─ 本地回环拉取测试 (127.0.0.1:%s): HTTP %s\n' "$sp" "$code"
  fi
}

plugin_patch_sub() { _sh_ensure_index_guards; }

plugin_install() {
  _sh_ensure_busybox || return 1
  _sh_ensure_meta
  local m="1" port def_p
  def_p="$(_sh_get '.port' '38888')"
  if [[ -t 0 ]]; then
    echo ""
    printf '  请选择订阅直链模式：\n'
    sb_menu_row "1" "$CYAN" "常驻直链" "随时可用，客户端可自动更新订阅（默认）" 12
    sb_menu_row "2" "$CYAN" "临时直链" "平时 0 进程 0 端口，需要导入时临时开 5 分钟" 12
    read -r -p "  请选择 [1-2，回车默认 1]: " m || m="1"
    m="$(_sb_trim "${m:-1}")"
    read -r -p "  订阅直链监听端口 [回车用随机 ${def_p}]: " port || port=""
    port="$(_sb_trim "$port")"
    if [[ -n "$port" ]]; then
      sb_valid_port "$port" && _sh_set --argjson p "$port" '.port = $p' || sb_warn "端口无效，已使用随机 ${def_p}"
    fi
  fi
  if [[ "$m" == "2" ]]; then
    _sh_set '.mode = "temp"'
    systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
    _sh_sync_profile_url
    sb_ok "订阅直链已设为【临时模式】（平时 0 端口）"
  else
    _sh_set '.mode = "daemon"'
    _sh_write_service
    systemctl restart "${SH_SVC}.service" || true
    _sh_sync_profile_url
    sb_ok "常驻订阅直链已启动（端口 $(_sh_get '.port')）"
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
  [[ "$(sb_get '.subscription.hosting' 'none')" == "builtin" ]] && sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  sb_info "已停止订阅直链服务"
}

plugin_uninstall() {
  local force="${1:-0}" cur_p=""
  [[ -f "$SH_META" ]] && cur_p="$(_sh_get '.port' '')"
  _sh_stop_temp
  systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
  rm -f "${SBOX_SYSTEMD_DIR}/${SH_SVC}.service" "$SH_META" "$SBOX_SUB_PUBLIC_DIR/index.html"
  systemctl daemon-reload
  [[ "$(sb_get '.subscription.hosting' 'none')" == "builtin" ]] && sb_set '.subscription.hosting = "none" | .subscription.public_url = ""'
  [[ "$force" != "1" && -n "$cur_p" ]] && sb_firewall_close_port tcp "$cur_p"
}

plugin_menu() {
  _sh_ensure_meta
  while true; do
    local mode port host st_line
    mode="$(_sh_get '.mode' 'daemon')"
    port="$(_sh_get '.port' '38888')"
    host="$(_sh_get '.public_host' '')"
    if [[ "$mode" == "daemon" ]]; then
      st_line="状态 : 常驻直链 $(sb_service_badge "$SH_SVC")  |  端口: ${port}/TCP  |  域名: ${host:-自动本机IP}"
    else
      st_line="状态 : 临时模式 $(_sh_temp_running && echo "${GREEN}● 运行中${R}" || echo "${DIM}○ 未开启${R}")  |  端口: ${port}/TCP"
    fi
    sb_plugin_header "$st_line"
    sb_menu_row "1" "$CYAN" "查看链接" "打印当前全部整份订阅链接" 12
    if [[ "$mode" == "daemon" ]]; then
      sb_menu_row "2" "$CYAN" "重启服务" "重启常驻订阅直链服务" 12
    else
      sb_menu_row "2" "$CYAN" "临时开启" "开启 5 分钟临时直链（到点自动关闭）" 12
    fi
    sb_menu_row "3" "$CYAN" "切换模式" "常驻直链 ↔ 5 分钟临时阅后即焚" 12
    sb_menu_row "4" "$CYAN" "端口域名" "修改直链端口 / 绑定订阅域名（可选）" 12
    sb_menu_row "5" "$CYAN" "放行端口" "检查并在防火墙一键放行订阅端口" 12
    sb_plugin_footer_render

    local sel="" rc=0
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1) _sh_print_urls || true; _sb_pause ;;
      2)
        if [[ "$mode" == "daemon" ]]; then
          _sh_write_service && systemctl restart "${SH_SVC}.service" && sleep 0.5
          _sh_sync_profile_url
          sb_ok "状态: $(sb_service_badge "$SH_SVC")"
        else
          _sh_start_temp || true
        fi
        _sb_pause
        ;;
      3)
        if [[ "$mode" == "daemon" ]]; then
          systemctl disable --now "${SH_SVC}.service" 2>/dev/null || true
          _sh_set '.mode = "temp"'; _sh_sync_profile_url
          sb_ok "已切换为【临时模式】（平时 0 端口）"
          sb_firewall_close_port tcp "$port"
        else
          _sh_stop_temp; _sh_ensure_busybox || continue
          _sh_set '.mode = "daemon"'; _sh_write_service
          systemctl restart "${SH_SVC}.service" || true
          _sh_sync_profile_url
          sb_ok "已切换为【常驻模式】并启动服务 (端口 ${port})"
          sb_firewall_hint 1 || true
        fi
        ;;
      4)
        local old_p="$port" np="" nh=""
        read -r -p "新的直链端口 (当前 ${port}，留空不改): " np || continue
        np="$(_sb_trim "$np")"
        if [[ -n "$np" ]]; then
          sb_valid_port "$np" || { sb_err "端口无效"; continue; }
          _sh_set --argjson p "$np" '.port = $p'; port="$np"
        fi
        read -r -p "绑定订阅域名 (仅在已解析域名或 NAT 入口不同时填写，普通机器留空自动用本机 IP，输 auto 恢复自动): " nh || continue
        nh="$(_sb_trim "$nh")"
        if [[ "$nh" == "auto" ]]; then
          _sh_set '.public_host = ""'
        elif [[ -n "$nh" ]]; then
          sb_validate_host "$nh" || { sb_err "域名格式无效"; continue; }
          _sh_set --arg h "$nh" '.public_host = $h'
        fi
        if [[ "$mode" == "daemon" ]]; then
          _sh_write_service; systemctl restart "${SH_SVC}.service" || true; _sh_sync_profile_url
          sb_ok "已更新直链配置"
          [[ "$old_p" != "$port" ]] && sb_firewall_close_port tcp "$old_p"
          sb_firewall_hint 1 || true
        else
          sb_ok "已保存新的临时直链参数"
        fi
        ;;
      5) sb_firewall_hint 1 || true; _sb_pause ;;
      0|"") return 0 ;;
      *)
        sb_plugin_footer_handle "$sel" || rc=$?
        [[ "$rc" -eq 99 ]] && return 0
        [[ "$rc" -eq 1 ]] && sb_warn "无效输入"
        ;;
    esac
  done
}
