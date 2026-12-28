#!/usr/bin/env bash
# official-plugins/bbr-tune.sh - 独立无侵入 BBR + FQ / FQ_CODEL 网络加速插件
PLUGIN_API="1"
PLUGIN_ID="bbr-tune"
PLUGIN_NAME="BBR 加速"
PLUGIN_DESC="通过独立 sysctl 配置安全开启 BBR + FQ / FQ_CODEL，提升跨国速度，不改原 sysctl.conf，卸载无痕还原。"
PLUGIN_KEY="b"

BBR_CONF="/etc/sysctl.d/99-sbox-kit-bbr.conf"
BBR_META="${SBOX_DATA_DIR}/bbr-tune.json"

_bbr_cur_cc()    { cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo "unknown"; }
_bbr_cur_qdisc() { cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo "unknown"; }
_bbr_can_tune()  { [[ -w /proc/sys/net/ipv4/tcp_congestion_control && -w /proc/sys/net/core/default_qdisc ]]; }

_bbr_supported() {
  local avail
  avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
  if [[ " $avail " != *" bbr "* ]]; then
    modprobe tcp_bbr 2>/dev/null || true
    avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
  fi
  [[ " $avail " == *" bbr "* ]]
}

_bbr_apply_preset() {
  local prof="$1" qdisc="$2" tmp
  _bbr_can_tune  || { sb_warn "当前容器虚拟化环境无权修改内核 BBR 参数。"; return 1; }
  _bbr_supported || { sb_err "当前 Linux 内核未提供 tcp_bbr 模块。"; return 1; }
  mkdir -p /etc/sysctl.d
  tmp="$(mktemp /tmp/.sbox-bbr.XXXXXX)"
  cat > "$tmp" <<EOF
# Managed by sbox-kit bbr-tune plugin
net.core.default_qdisc = ${qdisc}
net.ipv4.tcp_congestion_control = bbr
EOF
  if [[ "$prof" == "perf" ]]; then
    cat >> "$tmp" <<'EOF'
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.ipv4.tcp_rmem = 4096 87380 8388608
net.ipv4.tcp_wmem = 4096 65536 8388608
EOF
  fi
  sb_atomic_write "$tmp" "$BBR_CONF" 644
  if sysctl -p "$BBR_CONF" >/dev/null 2>&1; then
    local mt
    mt="$(mktemp "$SBOX_DATA_DIR/.bbr.XXXXXX")"
    "$JQ_BIN" -n --arg p "$prof" --arg q "$qdisc" '{profile:$p, qdisc:$q}' > "$mt"
    sb_atomic_write "$mt" "$BBR_META" 600
    sb_ok "已生效：$(_bbr_cur_cc) + $(_bbr_cur_qdisc)（独立配置 ${BBR_CONF}）"
  else
    rm -f "$BBR_CONF"; sb_err "应用 sysctl 参数失败，已还原。"; return 1
  fi
}

_bbr_revert() {
  if [[ -f "$BBR_CONF" ]]; then
    rm -f "$BBR_CONF"
    sysctl --system >/dev/null 2>&1 || true
    sb_ok "已移除 ${BBR_CONF} 并重载系统默认参数"
  fi
}

plugin_status() {
  local cc qd
  cc="$(_bbr_cur_cc)"; qd="$(_bbr_cur_qdisc)"
  if ! _bbr_can_tune; then printf '%s(%s) 容器受限\n' "$cc" "$qd"
  elif [[ "$cc" == "bbr" ]]; then printf '%s● BBR(%s)%s\n' "$GREEN" "$qd" "$R"
  else printf '%s○ %s(%s)%s\n' "$YELLOW" "$cc" "$qd" "$R"; fi
}

plugin_install() {
  local cc qd
  cc="$(_bbr_cur_cc)"; qd="$(_bbr_cur_qdisc)"
  _bbr_can_tune || { sb_warn "受限容器无法改内核参数，插件已安装但未改动 sysctl。"; return 0; }
  if [[ "$cc" == "bbr" && ! -f "$BBR_CONF" ]]; then
    sb_ok "本机原本已开启 BBR (${qd})，已保留您的原配置不覆盖。"
    return 0
  fi
  if [[ -t 0 ]]; then
    local yn=""
    read -r -p "立即开启纯净 BBR + fq 加速（卸载无痕还原）? [Y/n]: " yn || yn="y"
    [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] && _bbr_apply_preset "clean" "fq" || true
  fi
}

plugin_enable() {
  [[ -f "$BBR_META" && ! -f "$BBR_CONF" ]] && _bbr_apply_preset "$(sb_json_get "$BBR_META" '.profile' 'clean')" "$(sb_json_get "$BBR_META" '.qdisc' 'fq')" || true
}
plugin_disable()   { _bbr_revert; }
plugin_uninstall() { _bbr_revert; rm -f "$BBR_META"; }

plugin_menu() {
  while true; do
    local cc qd total_mb managed
    cc="$(_bbr_cur_cc)"; qd="$(_bbr_cur_qdisc)"; total_mb="$(sb_total_mem_mb)"
    [[ -f "$BBR_CONF" ]] && managed="${GREEN}本插件托管${R}" || managed="${DIM}系统原有配置${R}"
    sb_plugin_header "当前 : ${cc}(${qd})  |  托管: ${managed}  |  内存: ${total_mb}MiB"
    sb_menu_row "1" "$CYAN" "纯净 BBR+fq"  "最稳通用加速，128M 小鸡也适用（推荐）" 14
    sb_menu_row "2" "$CYAN" "BBR+fq_codel" "低延迟抗抖动队列加速" 14
    sb_menu_row "3" "$CYAN" "进阶大带宽"   "BBR + fq_codel + 8MB 缓冲 + TFO（建议 ≥512M 内存）" 14
    sb_menu_row "4" "$CYAN" "还原系统默认" "删除插件 sysctl 配置并重载" 14
    sb_plugin_footer_render

    local sel="" rc=0
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1) _bbr_apply_preset "clean" "fq" || true; _sb_pause ;;
      2) _bbr_apply_preset "clean" "fq_codel" || true; _sb_pause ;;
      3)
        if [[ "$total_mb" -lt 512 ]]; then
          local yn=""
          sb_warn "当前内存仅 ${total_mb} MiB，大缓冲区可能增加内存占用。"
          read -r -p "仍确认开启进阶大带宽档位? [y/N]: " yn || continue
          [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || continue
        fi
        _bbr_apply_preset "perf" "fq_codel" || true; _sb_pause
        ;;
      4) _bbr_revert; _sb_pause ;;
      0|"") return 0 ;;
      *)
        sb_plugin_footer_handle "$sel" || rc=$?
        [[ "$rc" -eq 99 ]] && return 0
        [[ "$rc" -eq 1 ]] && sb_warn "无效输入"
        ;;
    esac
  done
}
