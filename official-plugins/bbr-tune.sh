#!/usr/bin/env bash
# official-plugins/bbr-tune.sh - 独立无侵入 BBR + FQ / FQ_CODEL 网络加速插件
PLUGIN_API="1"
PLUGIN_ID="bbr-tune"
PLUGIN_NAME="BBR 加速"
PLUGIN_DESC="通过独立 sysctl 配置文件安全开启 BBR + FQ / FQ_CODEL 队列算法，提升跨国 TCP/UDP 传输速度，卸载即可无痕还原。"
PLUGIN_KEY="b"

BBR_CONF="/etc/sysctl.d/99-sbox-kit-bbr.conf"
BBR_META="${SBOX_DATA_DIR}/bbr-tune.json"

_bbr_cur_cc() {
  cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo "unknown"
}

_bbr_cur_qdisc() {
  cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo "unknown"
}

_bbr_cur_rmem() {
  cat /proc/sys/net/core/rmem_max 2>/dev/null || echo "0"
}

_bbr_can_tune() {
  [[ -w /proc/sys/net/ipv4/tcp_congestion_control && -w /proc/sys/net/core/default_qdisc ]]
}

_bbr_supported() {
  local avail
  avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
  if [[ " $avail " != *" bbr "* ]]; then
    modprobe tcp_bbr 2>/dev/null || true
    avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
  fi
  [[ " $avail " == *" bbr "* ]]
}

_bbr_save_meta() {
  local prof="$1" qdisc="$2"
  local tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.bbr.XXXXXX")"
  "$JQ_BIN" -n --arg p "$prof" --arg q "$qdisc" '{profile:$p, qdisc:$q}' > "$tmp"
  sb_atomic_write "$tmp" "$BBR_META" 600
}

_bbr_apply_preset() {
  local prof="$1" qdisc="$2"
  if ! _bbr_can_tune; then
    sb_warn "当前虚拟化容器无权修改内核 BBR 参数，已跳过写入。"
    return 1
  fi
  if ! _bbr_supported; then
    sb_err "当前 Linux 内核未提供 tcp_bbr 模块，无法开启 BBR。"
    return 1
  fi

  mkdir -p /etc/sysctl.d
  local tmp
  tmp="$(mktemp /tmp/.sbox-bbr.XXXXXX)"
  if [[ "$prof" == "perf" ]]; then
    cat > "$tmp" <<EOF
# Managed by sbox-kit bbr-tune plugin (delete this file and run sysctl --system to revert)
net.core.default_qdisc = ${qdisc}
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.ipv4.tcp_rmem = 4096 87380 8388608
net.ipv4.tcp_wmem = 4096 65536 8388608
EOF
  else
    cat > "$tmp" <<EOF
# Managed by sbox-kit bbr-tune plugin (delete this file and run sysctl --system to revert)
net.core.default_qdisc = ${qdisc}
net.ipv4.tcp_congestion_control = bbr
EOF
  fi

  sb_atomic_write "$tmp" "$BBR_CONF" 644
  if sysctl -p "$BBR_CONF" >/dev/null 2>&1; then
    _bbr_save_meta "$prof" "$qdisc"
    sb_ok "已生效：$(_bbr_cur_cc) + $(_bbr_cur_qdisc)（配置文件 ${BBR_CONF}，未改写系统原有 sysctl.conf）"
  else
    rm -f "$BBR_CONF"
    sb_err "应用 sysctl 参数失败，已自动清理配置保持原状。"
    return 1
  fi
}

_bbr_revert() {
  if [[ -f "$BBR_CONF" ]]; then
    rm -f "$BBR_CONF"
    sysctl --system >/dev/null 2>&1 || true
    sb_ok "已移除 ${BBR_CONF} 并重载系统默认 sysctl 参数"
  else
    sb_info "未检测到本插件写入的配置文件，系统原参数未改动。"
  fi
}

plugin_status() {
  local cc qd
  cc="$(_bbr_cur_cc)"
  qd="$(_bbr_cur_qdisc)"
  if ! _bbr_can_tune; then
    printf '%s(%s) · 容器受限\n' "$cc" "$qd"
  elif [[ "$cc" == "bbr" ]]; then
    printf '%s● BBR(%s)%s\n' "$GREEN" "$qd" "$R"
  else
    printf '%s○ %s(%s)%s\n' "$YELLOW" "$cc" "$qd" "$R"
  fi
}

plugin_install() {
  local cc qd
  cc="$(_bbr_cur_cc)"
  qd="$(_bbr_cur_qdisc)"
  if ! _bbr_can_tune; then
    sb_warn "当前环境不支持修改内核 sysctl（如 OpenVZ/受限容器），插件已安装但未修改参数。"
    return 0
  fi
  # 若用户机器原本就已经调优开启了 BBR，避免擅自覆盖
  if [[ "$cc" == "bbr" && ! -f "$BBR_CONF" ]]; then
    sb_ok "检测到本机原本已开启 BBR（当前队列：${qd}），已保持您的原配置不覆盖。"
    sb_info "如需切换预设档位，随时在 [4] 插件管理或按 [b] 进入 BBR 加速菜单调整。"
    return 0
  fi
  if [[ -t 0 ]]; then
    local yn=""
    read -r -p "是否立即开启纯净 BBR + fq 加速（仅写独立配置，卸载无痕还原）? [Y/n]: " yn || yn="y"
    if [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
      _bbr_apply_preset "clean" "fq" || true
    fi
  fi
}

plugin_enable() {
  if [[ -f "$BBR_META" && ! -f "$BBR_CONF" ]]; then
    local p q
    p="$("$JQ_BIN" -r '.profile // "clean"' "$BBR_META" 2>/dev/null || echo clean)"
    q="$("$JQ_BIN" -r '.qdisc // "fq"' "$BBR_META" 2>/dev/null || echo fq)"
    _bbr_apply_preset "$p" "$q" || true
  fi
}

plugin_disable() {
  _bbr_revert
}

plugin_uninstall() {
  _bbr_revert
  rm -f "$BBR_META"
}

plugin_menu() {
  while true; do
    local cc qd rmem managed total_mb
    cc="$(_bbr_cur_cc)"
    qd="$(_bbr_cur_qdisc)"
    rmem="$(_bbr_cur_rmem)"
    total_mb="$(sb_total_mem_mb)"
    [[ -f "$BBR_CONF" ]] && managed="${GREEN}由本插件托管 (${BBR_CONF})${R}" || managed="${DIM}未托管（使用系统原有配置）${R}"

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                 ⚡ BBR + FQ 网络加速\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  当前拥塞算法 : %s   |   队列算法: %s\n' "$cc" "$qd"
    printf '  接收缓冲上限 : %s bytes   |   本机内存: %s MiB\n' "$rmem" "$total_mb"
    printf '  配置托管状态 : %s\n' "$managed"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  [1] 纯净提速 · BBR + fq        （推荐，低内存小鸡也稳）\n'
    printf '  [2] 纯净提速 · BBR + fq_codel  （低延迟抗抖动）\n'
    printf '  [3] 进阶大带宽 · BBR + fq_codel + 8MB 缓冲 + TFO（建议 ≥512M 内存）\n'
    printf '  [4] 移除本插件配置，还原系统默认 sysctl\n'
    printf '  [0] 返回\n'
    local sel=""
    read -r -p "请选择 [0-4, 回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1) _bbr_apply_preset "clean" "fq" || true; _sb_pause ;;
      2) _bbr_apply_preset "clean" "fq_codel" || true; _sb_pause ;;
      3)
        if [[ "$total_mb" -lt 512 ]]; then
          local yn=""
          sb_warn "当前内存仅 ${total_mb} MiB，大缓冲区可能增加内存占用，建议选 [1] 或 [2]。"
          read -r -p "仍确认开启进阶大带宽档位? [y/N]: " yn || continue
          [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || continue
        fi
        _bbr_apply_preset "perf" "fq_codel" || true
        _sb_pause
        ;;
      4) _bbr_revert; _sb_pause ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
