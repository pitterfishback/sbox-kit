#!/usr/bin/env bash
# sbox-kit install.sh - 面向 Debian / Ubuntu 的极简一键安装引导脚本
set -euo pipefail

REPO_RAW="${SBOX_REPO_RAW:-https://raw.githubusercontent.com/pitterfishback/sbox-kit/main}"
OFFLINE_SRC=""
NON_INTERACTIVE="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --offline-src)
      [[ $# -ge 2 ]] || { echo "缺少 --offline-src 路径参数" >&2; exit 1; }
      OFFLINE_SRC="$2"; shift 2
      ;;
    --core-only) NON_INTERACTIVE="1"; shift ;;
    --uninstall)
      local_sb="${SBOX_BIN_DIR:-/usr/local/bin}/sb"
      if [[ -x "$local_sb" ]]; then
        exec "$local_sb" --uninstall
      else
        echo "未检测到已安装的 sbox-kit ($local_sb)" >&2
        exit 1
      fi
      ;;
    *) shift ;;
  esac
done

[[ "${EUID:-$(id -u)}" -eq 0 ]] || { echo "请使用 root 权限运行 install.sh" >&2; exit 1; }

if [[ -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  case "${ID:-}" in
    debian|ubuntu) ;;
    *) echo "警告：sbox-kit 主要面向 Debian / Ubuntu，当前系统为 ${ID:-unknown}，继续执行..." ;;
  esac
fi

SBOX_CORE_DIR="${SBOX_CORE_DIR:-/opt/sbox-kit}"
SBOX_ETC_DIR="${SBOX_ETC_DIR:-/etc/sbox-kit}"
SBOX_BIN_DIR="${SBOX_BIN_DIR:-/usr/local/bin}"

arch="$(uname -m)"
case "$arch" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) echo "不支持的 CPU 架构: $arch" >&2; exit 1 ;;
esac

# 1. 确保基础微型依赖 (curl / openssl / tar / qrencode / jq)
missing_deps=()
for dep in curl openssl tar qrencode; do
  command -v "$dep" >/dev/null 2>&1 || missing_deps+=("$dep")
done
if [[ ${#missing_deps[@]} -gt 0 ]]; then
  apt-get update -qq >/dev/null 2>&1 || true
  apt-get install -y -qq curl openssl ca-certificates tar qrencode >/dev/null 2>&1 || true
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "● 安装微型静态 jq (${ARCH})..."
  jq_tmp="$(mktemp /tmp/.jq-dl.XXXXXX)"
  curl -fsSL -o "$jq_tmp" "https://github.com/jqlang/jq/releases/latest/download/jq-linux-${ARCH}"
  chmod 755 "$jq_tmp"
  mkdir -p "$SBOX_BIN_DIR"
  mv -f "$jq_tmp" "${SBOX_BIN_DIR}/jq"
fi

# 2. 部署纯核心代码至 /opt/sbox-kit/（与插件物理隔离）
mkdir -p "${SBOX_CORE_DIR}/bin" "${SBOX_CORE_DIR}/lib" "${SBOX_CORE_DIR}/official-plugins-cache" "$SBOX_BIN_DIR"

fetch_file() {
  local rel="$1" dst="$2" mode="${3:-644}"
  if [[ -n "$OFFLINE_SRC" ]]; then
    cp -f "${OFFLINE_SRC}/${rel}" "$dst"
  else
    curl -fsSL -o "$dst" "${REPO_RAW}/${rel}"
  fi
  chmod "$mode" "$dst"
}

fetch_file "core/bin/sbox-kit" "${SBOX_CORE_DIR}/bin/sbox-kit" 755
for mod in common.sh plugin.sh config.sh sub.sh upgrade.sh; do
  fetch_file "core/lib/${mod}" "${SBOX_CORE_DIR}/lib/${mod}" 644
done

# 缓存推荐插件脚本供按需安装，绝不默认启用
for pl in sub-httpd.sh argo.sh vwarp.sh route-preset.sh; do
  fetch_file "official-plugins/${pl}" "${SBOX_CORE_DIR}/official-plugins-cache/${pl}" 644 || true
done

# 建立常用快捷命令软链
ln -sf "${SBOX_CORE_DIR}/bin/sbox-kit" "${SBOX_BIN_DIR}/sbox-kit"
ln -sf "${SBOX_CORE_DIR}/bin/sbox-kit" "${SBOX_BIN_DIR}/sb"

# 加载核心公共库
# shellcheck source=core/lib/common.sh
source "${SBOX_CORE_DIR}/lib/common.sh"
source "${SBOX_CORE_DIR}/lib/plugin.sh"
source "${SBOX_CORE_DIR}/lib/config.sh"
source "${SBOX_CORE_DIR}/lib/sub.sh"
source "${SBOX_CORE_DIR}/lib/upgrade.sh"

sb_ensure_dirs

# 3. 确保官方 sing-box 二进制就绪
if [[ ! -x "$SING_BOX_BIN" ]]; then
  lat_tag="$(sb_github_latest_tag 'SagerNet/sing-box')"
  [[ -n "$lat_tag" ]] || { sb_err "无法获取 sing-box 最新版本，请检查网络连通性"; exit 1; }
  sb_install_singbox_version "${lat_tag#v}"
fi

# --core-only 模式仅安装核心与二进制，方便老机子迁移脚本直接导入原参数
if [[ "$NON_INTERACTIVE" == "1" ]]; then
  sb_ok "sbox-kit 核心已安装至 ${SBOX_CORE_DIR}（--core-only 模式）"
  exit 0
fi

# ---- 统一排版行打印 + 端口防呆辅助 ----
_inst_row() {
  local key="$1" title="$2" desc="$3"
  local dw sp
  dw="$(_sb_display_width "$title")"
  sp=$((12 - dw)); [[ "$sp" -lt 2 ]] && sp=2
  printf '  %s[%s]%s %s%*s%s\n' "$CYAN" "$key" "$R" "$title" "$sp" "" "$desc"
}

USED_PORTS=" "

_inst_port_in_use_sys() {
  local p="$1"
  ss -tuln 2>/dev/null | grep -E "[:.]${p}[[:space:]]" >/dev/null
}

_inst_ask_port() {
  local label="$1" def_p="$2" out_var="$3"
  local val="" yn=""
  while true; do
    read -r -p "  ${label} 端口 [回车用随机 ${def_p}]: " val || val=""
    val="$(_sb_trim "$val")"
    [[ -z "$val" ]] && val="$def_p"
    if ! sb_valid_port "$val"; then
      sb_err "端口无效，请输入 1~65535 之间的数字。"
      continue
    fi
    if [[ "$USED_PORTS" == *" ${val} "* ]]; then
      sb_err "端口 ${val} 与本轮已选的其他协议冲突，请换一个端口。"
      continue
    fi
    if _inst_port_in_use_sys "$val"; then
      sb_warn "检测到本机已有程序正在占用端口 ${val}！"
      read -r -p "  仍坚持使用 ${val} 吗? [y/N]: " yn || yn="n"
      [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || continue
    fi
    USED_PORTS="${USED_PORTS}${val} "
    printf -v "$out_var" '%s' "$val"
    return 0
  done
}

_inst_ask_nat_ports() {
  local label="$1" def_in="$2" in_var="$3" ext_var="$4"
  local p_in="" p_ext=""
  _inst_ask_port "${label} 内网监听" "$def_in" p_in
  while true; do
    read -r -p "  ${label} 商家面板外部端口 [回车同内网 ${p_in}]: " p_ext || p_ext=""
    p_ext="$(_sb_trim "$p_ext")"
    [[ -z "$p_ext" ]] && p_ext="$p_in"
    if ! sb_valid_port "$p_ext"; then
      sb_err "外部端口无效，请输入 1~65535 之间的数字。"
      continue
    fi
    break
  done
  printf -v "$in_var" '%s' "$p_in"
  printf -v "$ext_var" '%s' "$p_ext"
}

# 安装完成后直观输出订阅链接/单节点链接 + 终端高清二维码
_inst_show_share_result() {
  local sub_dir pub_url tok hosting
  sub_dir="$(sb_sub_dir_current 2>/dev/null || true)"
  pub_url="$(sb_get '.subscription.public_url' '')"
  tok="$(sb_get '.subscription.token' '')"
  hosting="$(sb_get '.subscription.hosting' 'none')"

  echo ""
  printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"
  printf '  %s【连接信息与扫码导入】%s\n' "$BOLD" "$R"
  printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"

  local qr_title="" qr_payload=""
  if [[ -n "$pub_url" && -n "$tok" && "$hosting" != "none" ]]; then
    local u_mi="" u_v2="" u_sb=""
    if [[ -f "$sub_dir/clmi.yaml" ]]; then
      u_mi="${pub_url%/}/${tok}/clmi.yaml"
      printf '  Clash 订阅        : %s\n' "$u_mi"
      [[ -z "$qr_payload" ]] && { qr_title="Clash 整份订阅"; qr_payload="$u_mi"; }
    fi
    if [[ -f "$sub_dir/sub.txt" ]]; then
      u_v2="${pub_url%/}/${tok}/sub.txt"
      printf '  通用链接订阅      : %s\n' "$u_v2"
      [[ -z "$qr_payload" ]] && { qr_title="通用链接整份订阅"; qr_payload="$u_v2"; }
    fi
    if [[ -f "$sub_dir/sbox.json" ]]; then
      u_sb="${pub_url%/}/${tok}/sbox.json"
      printf '  sing-box 原生订阅 : %s\n' "$u_sb"
      [[ -z "$qr_payload" ]] && { qr_title="sing-box 原生整份订阅"; qr_payload="$u_sb"; }
    fi
    if [[ -n "$qr_payload" ]] && command -v qrencode >/dev/null 2>&1; then
      echo ""
      printf '  %s📱 手机代理软件直接扫下方二维码导入（%s）：%s\n' "$GREEN" "$qr_title" "$R"
      qrencode -t ANSIUTF8 -m 1 "$qr_payload"
    fi
    printf '  %s提示：如需扫其他订阅格式或单个节点二维码，进入 sb -> [1] -> [6] 随时查看。%s\n' "$DIM" "$R"
  else
    # 无公网订阅托管时：直接展示全部单节点链接 + 主力节点二维码
    if [[ -s "$SBOX_DATA_DIR/links.txt" ]]; then
      printf '  %s全部单节点分享链接（可直接复制导入客户端）：%s\n' "$BOLD" "$R"
      sed 's/^/  /' "$SBOX_DATA_DIR/links.txt"
    fi
    local first_nm="" first_ln="" pref_nm="" pref_ln="" nm ln
    while IFS=$'\t' read -r nm ln; do
      [[ -n "$ln" ]] || continue
      if [[ -z "$first_ln" ]]; then
        first_nm="$nm"; first_ln="$ln"
      fi
      # 优先推荐 VLESS-Reality 作为首扫主力节点
      if [[ -z "$pref_ln" && "$ln" == vless://* ]]; then
        pref_nm="$nm"; pref_ln="$ln"
      fi
    done < <(sb_render_named_links "$SBOX_DATA_DIR/rendered-nodes.json" 2>/dev/null || true)

    qr_title="${pref_nm:-$first_nm}"
    qr_payload="${pref_ln:-$first_ln}"
    if [[ -n "$qr_payload" ]] && command -v qrencode >/dev/null 2>&1; then
      echo ""
      printf '  %s📱 主力节点二维码（%s，手机客户端扫码即连）：%s\n' "$GREEN" "$qr_title" "$R"
      qrencode -t ANSIUTF8 -m 1 "$qr_payload"
    fi
    if [[ -f "$SBOX_PLUGINS_OFFICIAL/sub-httpd.sh" ]] && sb_plugin_is_enabled sub-httpd official; then
      printf '  %s提示：订阅直链当前为临时模式，进入 sb 后按 [s] 即可随时开启 5 分钟整份订阅链接。%s\n' "$DIM" "$R"
    elif [[ -f "$sub_dir/clmi.yaml" || -f "$sub_dir/sub.txt" || -f "$sub_dir/sbox.json" ]]; then
      printf '  %s提示：订阅文件已生成至 %s，可在 sb -> [1] -> [4] 查看 Caddy 托管示例，或在 [4] 插件管理启用「订阅直链」。%s\n' "$DIM" "$sub_dir" "$R"
    else
      printf '  %s提示：进入 sb -> [1] -> [6] 可扫全部节点二维码；日后如需整份订阅链接，可在 [4] 插件管理启用「订阅直链」。%s\n' "$DIM" "$R"
    fi
  fi
}

# 4. 已有配置时：仅无损更新核心程序（可选刷新已装推荐插件，永不碰 custom 与数据）
if [[ -f "$SBOX_PROFILE" ]]; then
  echo ""
  sb_info "检测到已有配置文件 (${SBOX_PROFILE})，已保留全部现役参数，仅更新核心程序。"
  shopt -s nullglob
  installed_official=("$SBOX_PLUGINS_OFFICIAL"/*.sh)
  shopt -u nullglob
  if [[ ${#installed_official[@]} -gt 0 ]]; then
    upd_pl="y"
    if [[ -t 0 ]]; then
      read -r -p "是否顺便刷新已安装的 ${#installed_official[@]} 个推荐插件脚本 (不动自定义插件与数据)? [Y/n]: " upd_pl || upd_pl="y"
    fi
    if [[ -z "$upd_pl" || "$(_sb_trim "$upd_pl")" =~ ^[Yy]$ ]]; then
      for pf in "${installed_official[@]}"; do
        bn="$(basename "$pf")"
        if [[ -f "${SBOX_OFFICIAL_SRC}/${bn}" ]]; then
          cp -f "${SBOX_OFFICIAL_SRC}/${bn}" "$pf"
          chmod 700 "$pf"
        fi
      done
      sb_ok "已刷新推荐插件脚本（自定义插件与数据均未改动）。"
    fi
  fi
  sb_write_singbox_service
  sb_apply_config
  sb_render_subscriptions
  echo ""
  sb_ok "sbox-kit 核心更新完成！输入 sb 即可进入控制面板。"
  exit 0
fi

# 5. 全新交互式安装向导（风格与主面板完全统一）
echo ""
printf '%s========================================================%s\n' "$CYAN" "$R"
printf '             🚀 欢迎安装 sbox-kit v%s\n' "$SBOX_VERSION"
printf '%s========================================================%s\n' "$CYAN" "$R"
printf '  一路回车即可按默认配置完成安装，所有参数日后都能在 sb 面板修改。\n'

# ---- [1/5] 选择安装模式 ----
echo ""
printf '%s[1/5] 选择安装模式%s\n' "$BOLD" "$R"
_inst_row "1" "全量模式" "VLESS-Reality · Hy2 · TUIC5 · AnyTLS · VMess（默认）"
_inst_row "2" "极简模式" "VLESS-Reality · Hy2 · VMess（适合低配 / NAT 小鸡）"
_inst_row "3" "自定义"   "5 种协议逐项自由开关"
read -r -p "请选择 [1-3，回车默认 1]: " preset || preset="1"
preset="$(_sb_trim "${preset:-1}")"
[[ "$preset" =~ ^[1-3]$ ]] || preset="1"

total_mb="$(sb_total_mem_mb)"
low_mem="false"
if [[ "$total_mb" -lt 512 ]]; then
  low_mem="true"
fi
is_nat="false"
mode="full"
en_vl="true"; en_hy="true"; en_tu="true"; en_an="true"; en_vm="true"

if [[ "$preset" == "2" ]]; then
  mode="mini"; low_mem="true"; is_nat="true"
  en_tu="false"; en_an="false"
elif [[ "$preset" == "3" ]]; then
  en_vl="true"; en_hy="true"; en_tu="false"; en_an="false"; en_vm="true"
  read -r -p "  启用 VLESS-Reality ? [Y/n]: " a || a=""
  [[ "$(_sb_trim "$a")" =~ ^[Nn]$ ]] && en_vl="false"
  read -r -p "  启用 Hysteria2     ? [Y/n]: " a || a=""
  [[ "$(_sb_trim "$a")" =~ ^[Nn]$ ]] && en_hy="false"
  read -r -p "  启用 TUIC v5       ? [y/N]: " a || a=""
  [[ "$(_sb_trim "$a")" =~ ^[Yy]$ ]] && en_tu="true"
  read -r -p "  启用 AnyTLS        ? [y/N]: " a || a=""
  [[ "$(_sb_trim "$a")" =~ ^[Yy]$ ]] && en_an="true"
  read -r -p "  启用 VMess-WS      ? [Y/n]: " a || a=""
  [[ "$(_sb_trim "$a")" =~ ^[Nn]$ ]] && en_vm="false"
  read -r -p "  是否为 NAT 小鸡    ? [y/N]: " a || a=""
  if [[ "$(_sb_trim "$a")" =~ ^[Yy]$ ]]; then
    is_nat="true"
  fi
fi

# ---- [2/5] 分配节点端口 ----
echo ""
printf '%s[2/5] 分配节点端口%s\n' "$BOLD" "$R"

# 无论当前是否启用，先为 5 种协议全部预分配互不冲突的高位随机端口（以后随时启用无需重配）
p_vl="$(sb_rand_port)"
p_hy="$(sb_rand_port "$p_vl")"
p_tu="$(sb_rand_port "$p_vl" "$p_hy")"
p_an="$(sb_rand_port "$p_vl" "$p_hy" "$p_tu")"
p_vm="$(sb_rand_port "$p_vl" "$p_hy" "$p_tu" "$p_an")"
ep_vl="$p_vl"; ep_hy="$p_hy"; ep_tu="$p_tu"; ep_an="$p_an"; ep_vm="$p_vm"

if [[ "$is_nat" == "true" ]]; then
  echo "  当前为 NAT 模式，请依次确认已启协议的内网端口与商家面板外部端口（回车用随机端口）："
  [[ "$en_vl" == "true" ]] && _inst_ask_nat_ports "VLESS " "$p_vl" p_vl ep_vl
  [[ "$en_hy" == "true" ]] && _inst_ask_nat_ports "Hy2   " "$p_hy" p_hy ep_hy
  [[ "$en_tu" == "true" ]] && _inst_ask_nat_ports "TUIC5 " "$p_tu" p_tu ep_tu
  [[ "$en_an" == "true" ]] && _inst_ask_nat_ports "AnyTLS" "$p_an" p_an ep_an
  [[ "$en_vm" == "true" ]] && _inst_ask_nat_ports "VMess " "$p_vm" p_vm ep_vm
else
  _inst_row "1" "随机端口" "自动分配高位随机端口（默认）"
  _inst_row "2" "手动指定" "逐个输入端口（回车则该项用随机端口）"
  read -r -p "请选择 [1-2，回车默认 1]: " pmode || pmode="1"
  pmode="$(_sb_trim "${pmode:-1}")"
  if [[ "$pmode" == "2" ]]; then
    [[ "$en_vl" == "true" ]] && { _inst_ask_port "VLESS " "$p_vl" p_vl; ep_vl="$p_vl"; }
    [[ "$en_hy" == "true" ]] && { _inst_ask_port "Hy2   " "$p_hy" p_hy; ep_hy="$p_hy"; }
    [[ "$en_tu" == "true" ]] && { _inst_ask_port "TUIC5 " "$p_tu" p_tu; ep_tu="$p_tu"; }
    [[ "$en_an" == "true" ]] && { _inst_ask_port "AnyTLS" "$p_an" p_an; ep_an="$p_an"; }
    [[ "$en_vm" == "true" ]] && { _inst_ask_port "VMess " "$p_vm" p_vm; ep_vm="$p_vm"; }
  fi
fi

# 立即回显本次已分配的端口
assigned_list=()
[[ "$en_vl" == "true" ]] && assigned_list+=("VLESS ${p_vl}(TCP)")
[[ "$en_hy" == "true" ]] && assigned_list+=("Hy2 ${p_hy}(UDP)")
[[ "$en_tu" == "true" ]] && assigned_list+=("TUIC5 ${p_tu}(UDP)")
[[ "$en_an" == "true" ]] && assigned_list+=("AnyTLS ${p_an}(TCP)")
[[ "$en_vm" == "true" ]] && assigned_list+=("VMess ${p_vm}(TCP)")
if [[ ${#assigned_list[@]} -gt 0 ]]; then
  joined_p="${assigned_list[0]}"
  for ((i = 1; i < ${#assigned_list[@]}; i++)); do joined_p="${joined_p} · ${assigned_list[$i]}"; done
  sb_ok "已分配端口：${joined_p}"
fi

# ---- [3/5] 选择节点地址模式（自动探测本机公网 IPv4 / IPv6） ----
echo ""
det_v4="$(sb_detect_ip4)"
det_v6="$(sb_detect_ip6)"
v4_tag="${DIM}未检测到${R}"; [[ -n "$det_v4" ]] && v4_tag="${GREEN}可用${R}"
v6_tag="${DIM}未检测到${R}"; [[ -n "$det_v6" ]] && v6_tag="${GREEN}可用${R}"

# 默认仅 IPv4；若是纯 IPv6 小鸡（无公网 IPv4 但有 IPv6），自动把默认项切为 2（仅 IPv6）
def_stack="1"
v4_def_txt="，默认"
v6_def_txt=""
if [[ -z "$det_v4" && -n "$det_v6" ]]; then
  def_stack="2"
  v4_def_txt=""
  v6_def_txt="，当前仅V6默认"
fi

printf '%s[3/5] 选择节点地址模式%s（本机检测：IPv4 %s · IPv6 %s）\n' "$BOLD" "$R" "$v4_tag" "$v6_tag"
_inst_row "1" "仅 IPv4"  "只生成 IPv4 节点（兼容性最好${v4_def_txt}）"
_inst_row "2" "仅 IPv6"  "只生成 IPv6 节点（直连通常更快${v6_def_txt}）"
_inst_row "3" "双栈输出" "同时生成 IPv4 + IPv6 两套节点"
read -r -p "请选择 [1-3，回车默认 ${def_stack}]: " smode || smode="$def_stack"
smode="$(_sb_trim "${smode:-$def_stack}")"
[[ "$smode" =~ ^[1-3]$ ]] || smode="$def_stack"

node_stack="v4_only"
dual_stack="false"
case "$smode" in
  1) node_stack="v4_only"; dual_stack="false" ;;
  2) node_stack="v6_only"; dual_stack="false" ;;
  3) node_stack="dual";    dual_stack="true"  ;;
esac

# ---- [4/5] 订阅输出方式（节点均会自动生成，按需选整份订阅托管或单节点直连） ----
echo ""
printf '%s[4/5] 订阅输出方式%s（节点均会自动生成，按需选导入方式）\n' "$BOLD" "$R"
_inst_row "1" "内置直链"   "自动安装「订阅直链」插件，生成整份订阅链接与二维码（默认）"
_inst_row "2" "仅生文件"   "仅本地生成订阅文件，供已有 Caddy/Nginx 托管（不装直链插件）"
_inst_row "3" "单节点链接" "不生成整份订阅，装完直接打印单节点链接与二维码（0 额外进程）"
read -r -p "请选择 [1-3，回车默认 1]: " sub_mode || sub_mode="1"
sub_mode="$(_sb_trim "${sub_mode:-1}")"
[[ "$sub_mode" =~ ^[1-3]$ ]] || sub_mode="1"

want_sub_httpd=0
sub_formats='[]'
if [[ "$sub_mode" == "1" || "$sub_mode" == "2" ]]; then
  [[ "$sub_mode" == "1" ]] && want_sub_httpd=1
  echo ""
  printf '  %s选择订阅格式（多选用空格隔开，回车默认 1）%s\n' "$BOLD" "$R"
  _inst_row "1" "Clash"    "clmi.yaml（FlClash / Clash Verge / Stash）"
  _inst_row "2" "通用链接" "sub.txt（Shadowrocket / v2rayN / NekoBox）"
  _inst_row "3" "sing-box" "sbox.json（sing-box 原生客户端）"
  while true; do
    read -r -p "请输入编号（多选用空格隔开，如 1 2 或 1 2 3，回车默认 1）: " fmode || fmode="1"
    fmode="$(_sb_trim "${fmode:-1}")"
    [[ -z "$fmode" ]] && fmode="1"
    if ! fparsed="$(_sb_parse_space_nums 3 "$fmode")"; then
      sb_warn "格式无效，多选请用空格隔开编号（1~3），例如：1 2 或 1 2 3。"
      continue
    fi
    sel_fmts=()
    for ftok in $fparsed; do
      case "$ftok" in
        1) sel_fmts+=("flclash") ;;
        2) sel_fmts+=("v2ray") ;;
        3) sel_fmts+=("singbox") ;;
      esac
    done
    sub_formats="$(printf '%s\n' "${sel_fmts[@]}" | "$JQ_BIN" -R . | "$JQ_BIN" -s .)"
    break
  done
fi

# 生成凭据与初始配置
echo ""
sb_info "正在生成随机密钥、证书与初始配置..."
uuid="$(sb_gen_uuid)"
pwd_str="$(sb_gen_uuid)"
kp="$(sb_gen_reality_keypair)"
r_priv="$(printf '%s\n' "$kp" | awk '/PrivateKey:/{print $2}')"
r_pub="$(printf '%s\n' "$kp" | awk '/PublicKey:/{print $2}')"
r_sid="$(sb_rand_hex 4)"
sub_tok="$(sb_gen_uuid)"
sb_gen_self_signed_cert "www.bing.com"

tmp_p="$(mktemp "$SBOX_ETC_DIR/.profile.XXXXXX")"
"$JQ_BIN" -n \
  --arg hname "$(hostname)" --arg mode "$mode" \
  --argjson low "$low_mem" --argjson nat "$is_nat" \
  --arg nstack "$node_stack" --argjson dstack "$dual_stack" \
  --argjson evl "$en_vl" --argjson ehy "$en_hy" --argjson etu "$en_tu" --argjson ean "$en_an" --argjson evm "$en_vm" \
  --argjson pvl "$p_vl" --argjson epvl "$ep_vl" \
  --argjson phy "$p_hy" --argjson ephy "$ep_hy" \
  --argjson ptu "$p_tu" --argjson eptu "$ep_tu" \
  --argjson pan "$p_an" --argjson epan "$ep_an" \
  --argjson pvm "$p_vm" --argjson epvm "$ep_vm" \
  --arg uuid "$uuid" --arg pwd "$pwd_str" --arg rpriv "$r_priv" --arg rpub "$r_pub" --arg rsid "$r_sid" \
  --arg tok "$sub_tok" --argjson fmts "$sub_formats" '
  {
    version: 1,
    host: {
      name: $hname, mode: $mode, low_mem: $low, is_nat: $nat,
      domain: "", v6_addr: "", v4_addr: "",
      node_stack: $nstack, dual_stack: $dstack,
      outbound_strategy: (if $nat then "ipv4_only" else "default" end), ipv4_only: $nat
    },
    protocols: {
      vless:  { enabled: $evl, port: $pvl, ext_port: $epvl, sni: "www.apple.com" },
      hy2:    { enabled: $ehy, port: $phy, ext_port: $ephy, up_mbps: 120, down_mbps: 200 },
      tuic5:  { enabled: $etu, port: $ptu, ext_port: $eptu },
      anytls: { enabled: $ean, port: $pan, ext_port: $epan },
      vmess:  { enabled: $evm, port: $pvm, ext_port: $epvm, ws_path: ("/" + $uuid + "-vm") }
    },
    auth: {
      uuid: $uuid, password: $pwd,
      reality_private_key: $rpriv, reality_public_key: $rpub, reality_short_id: $rsid
    },
    certs: { mode: "self_signed", sni: "www.bing.com", cert_path: "", key_path: "" },
    subscription: { formats: $fmts, hosting: "none", token: $tok, public_url: "" },
    plugins: { enabled: [], disabled: [] }
  }
' > "$tmp_p"
sb_atomic_write "$tmp_p" "$SBOX_PROFILE" 600

sb_write_singbox_service
sb_apply_config || sb_warn "sing-box 首次启动未成功，请进入面板 [6] 查看日志排查。"
sb_render_subscriptions || true

# 若在 [4/5] 选择了「内置直链」，自动安装并初始化 sub-httpd 插件
if [[ "$want_sub_httpd" -eq 1 ]]; then
  echo ""
  sb_info "正在为您安装并配置「订阅直链」插件..."
  sb_plugin_install_official "sub-httpd" || true
  sb_render_subscriptions || true
fi

# ---- [5/5] 推荐扩展插件（按需安装，严格空格隔开多选） ----
echo ""
printf '%s[5/5] 推荐扩展插件（按需安装，直接回车跳过）%s\n' "$BOLD" "$R"
_inst_row "1" "Argo 隧道" "提供 443 加密节点与优选 IP（需 Cloudflare 固定隧道）"
_inst_row "2" "赛风/WARP" "启动多国免费赛风 / WARP 本地代理，提供干净外网出口"
_inst_row "3" "快捷分流"  "一键将 AI / 流媒体 / 防送中 / 禁 BT 导流至本地出口"

pl_parsed=""
while true; do
  read -r -p "请输入编号（多选用空格隔开，如 1 2 或 1 2 3，回车跳过）: " pl_pick || pl_pick=""
  pl_pick="$(_sb_trim "$pl_pick")"
  [[ -z "$pl_pick" ]] && break
  if pl_parsed="$(_sb_parse_space_nums 3 "$pl_pick")"; then
    break
  fi
  sb_warn "格式无效，多选请用空格隔开编号（1~3），例如：1 2 或 1 2 3。"
done

installed_any_pl=0
if [[ -n "$pl_parsed" ]]; then
  for ptok in $pl_parsed; do
    pid=""
    case "$ptok" in
      1) pid="argo" ;;
      2) pid="vwarp" ;;
      3) pid="route-preset" ;;
    esac
    sb_plugin_install_official "$pid" || true
    installed_any_pl=1
  done
  if [[ "$installed_any_pl" -eq 1 ]]; then
    sb_apply_config || true
    sb_render_subscriptions || true
  fi
fi

# 若启用了 VMess 且未安装/配置 Argo，给出温和明文提示
if [[ "$(sb_get '.protocols.vmess.enabled' 'false')" == "true" ]]; then
  if ! ([[ -f "$SBOX_PLUGINS_OFFICIAL/argo.sh" ]] && sb_plugin_is_enabled argo official && [[ -s "$SBOX_DATA_DIR/argo.json" ]]); then
    echo ""
    sb_warn "提示：当前 VMess 为无 TLS 基础模式，适合套 CDN 回源或搭配 Argo 插件使用，不建议长期裸 IP 明文直连。"
  fi
fi

# 安装完成总览 + 防火墙一键放行询问 + 直接打印连接地址与二维码
echo ""
printf '%s========================================================%s\n' "$GREEN" "$R"
printf '                ✓ sbox-kit 安装完成！\n'
printf '%s========================================================%s\n' "$GREEN" "$R"
printf '  sing-box 状态 : %s (%s)\n' "$(sb_service_badge sing-box)" "$(sb_singbox_current_ver)"
printf '  节点地址模式  : %s\n' "$(case "$node_stack" in v4_only) echo '仅 IPv4';; v6_only) echo '仅 IPv6';; *) echo '双栈 (IPv4 + IPv6)';; esac)"
printf '  订阅输出目录  : %s\n' "$(sb_sub_dir_current 2>/dev/null || echo '未生成')"
printf '  日常快捷命令  : sb (主面板)  |  sb --sync (同步)  |  sb --uninstall (彻底卸载)\n'
sb_firewall_hint 1 || true
_inst_show_share_result || true

if [[ -t 0 ]]; then
  echo ""
  read -r -p "是否立即打开 sb 控制面板? [Y/n]: " open_sb || open_sb="n"
  if [[ -z "$open_sb" || "$(_sb_trim "$open_sb")" =~ ^[Yy]$ ]]; then
    exec "${SBOX_BIN_DIR}/sb"
  fi
fi
