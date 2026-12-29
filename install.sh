#!/usr/bin/env bash
# sbox-kit install.sh - 面向 Debian / Ubuntu 的极简 4 步一键安装脚本
set -euo pipefail

REPO_RAW="${SBOX_REPO_RAW:-https://raw.githubusercontent.com/pitterfishback/sbox-kit/main}"
OFFLINE_SRC=""
NON_INTERACTIVE="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --offline-src) [[ $# -ge 2 ]] || { echo "缺少 --offline-src 路径参数" >&2; exit 1; }; OFFLINE_SRC="$2"; shift 2 ;;
    --core-only)   NON_INTERACTIVE="1"; shift ;;
    --uninstall)
      local_sb="${SBOX_BIN_DIR:-/usr/local/bin}/sb"
      [[ -x "$local_sb" ]] && exec "$local_sb" --uninstall || { echo "未检测到已安装的 sbox-kit ($local_sb)" >&2; exit 1; }
      ;;
    *) shift ;;
  esac
done

[[ "${EUID:-$(id -u)}" -eq 0 ]] || { echo "请使用 root 权限运行 install.sh" >&2; exit 1; }
if [[ -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  case "${ID:-}" in debian|ubuntu) ;; *) echo "警告：sbox-kit 主要面向 Debian / Ubuntu，当前系统为 ${ID:-unknown}，继续执行..." ;; esac
fi

SBOX_CORE_DIR="${SBOX_CORE_DIR:-/opt/sbox-kit}"
SBOX_ETC_DIR="${SBOX_ETC_DIR:-/etc/sbox-kit}"
SBOX_BIN_DIR="${SBOX_BIN_DIR:-/usr/local/bin}"

case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;; aarch64|arm64) ARCH="arm64" ;;
  *) echo "不支持的 CPU 架构: $(uname -m)" >&2; exit 1 ;;
esac

# 1. 确保基础微型依赖 (curl / openssl / tar / qrencode / jq)
missing_deps=()
for dep in curl openssl tar qrencode; do command -v "$dep" >/dev/null 2>&1 || missing_deps+=("$dep"); done
if [[ ${#missing_deps[@]} -gt 0 ]]; then
  apt-get update -qq >/dev/null 2>&1 || true
  apt-get install -y -qq curl openssl ca-certificates tar qrencode >/dev/null 2>&1 || true
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "● 安装微型静态 jq (${ARCH})..."
  jq_tmp="$(mktemp /tmp/.jq-dl.XXXXXX)"
  curl -fsSL -o "$jq_tmp" "https://github.com/jqlang/jq/releases/latest/download/jq-linux-${ARCH}"
  chmod 755 "$jq_tmp"; mkdir -p "$SBOX_BIN_DIR"; mv -f "$jq_tmp" "${SBOX_BIN_DIR}/jq"
fi

# 2. 部署核心代码与推荐插件缓存
mkdir -p "${SBOX_CORE_DIR}/bin" "${SBOX_CORE_DIR}/lib" "${SBOX_CORE_DIR}/official-plugins-cache" "$SBOX_BIN_DIR"
fetch_file() {
  local rel="$1" dst="$2" mode="${3:-644}"
  [[ -n "$OFFLINE_SRC" ]] && cp -f "${OFFLINE_SRC}/${rel}" "$dst" || curl -fsSL -o "$dst" "${REPO_RAW}/${rel}"
  chmod "$mode" "$dst"
}
fetch_file "core/bin/sbox-kit" "${SBOX_CORE_DIR}/bin/sbox-kit" 755
for mod in common.sh plugin.sh config.sh sub.sh upgrade.sh; do fetch_file "core/lib/${mod}" "${SBOX_CORE_DIR}/lib/${mod}" 644; done
for pl in sub-httpd.sh argo.sh vwarp.sh route-preset.sh bbr-tune.sh caddy-sub.sh; do
  fetch_file "official-plugins/${pl}" "${SBOX_CORE_DIR}/official-plugins-cache/${pl}" 644 || true
done
ln -sf "${SBOX_CORE_DIR}/bin/sbox-kit" "${SBOX_BIN_DIR}/sbox-kit"
ln -sf "${SBOX_CORE_DIR}/bin/sbox-kit" "${SBOX_BIN_DIR}/sb"

# shellcheck source=core/lib/common.sh
source "${SBOX_CORE_DIR}/lib/common.sh"
source "${SBOX_CORE_DIR}/lib/plugin.sh"
source "${SBOX_CORE_DIR}/lib/config.sh"
source "${SBOX_CORE_DIR}/lib/sub.sh"
source "${SBOX_CORE_DIR}/lib/upgrade.sh"
sb_ensure_dirs

# 3. 确保官方 sing-box 就绪
if [[ ! -x "$SING_BOX_BIN" ]]; then
  lat_tag="$(sb_github_latest_tag 'SagerNet/sing-box')"
  [[ -n "$lat_tag" ]] || { sb_err "无法获取 sing-box 最新版本，请检查网络"; exit 1; }
  sb_install_singbox_version "${lat_tag#v}"
fi
[[ "$NON_INTERACTIVE" == "1" ]] && { sb_ok "sbox-kit 核心已安装至 ${SBOX_CORE_DIR}（--core-only 模式）"; exit 0; }

# 4. 已有配置：无损更新核心程序
if [[ -f "$SBOX_PROFILE" ]]; then
  echo ""
  sb_info "检测到已有配置文件 (${SBOX_PROFILE})，已保留全部现役参数，仅更新核心程序。"
  shopt -s nullglob; installed_official=("$SBOX_PLUGINS_OFFICIAL"/*.sh); shopt -u nullglob
  if [[ ${#installed_official[@]} -gt 0 ]]; then
    upd_pl="y"
    [[ -t 0 ]] && read -r -p "是否刷新已安装的 ${#installed_official[@]} 个推荐插件脚本 (不动自定义插件与数据)? [Y/n]: " upd_pl || true
    if [[ -z "$upd_pl" || "$(_sb_trim "$upd_pl")" =~ ^[Yy]$ ]]; then
      for pf in "${installed_official[@]}"; do
        bn="$(basename "$pf")"
        [[ -f "${SBOX_OFFICIAL_SRC}/${bn}" ]] && { cp -f "${SBOX_OFFICIAL_SRC}/${bn}" "$pf"; chmod 700 "$pf"; }
      done
      sb_ok "已刷新推荐插件脚本。"
    fi
  fi
  sb_write_singbox_service; sb_apply_config; sb_render_subscriptions
  echo ""; sb_ok "sbox-kit 核心更新完成！输入 sb 即可进入控制面板。"
  exit 0
fi

# ---- 端口防呆输入辅助 ----
USED_PORTS=" "
_inst_ask_port() {
  local label="$1" def_p="$2" out_var="$3" val="" yn=""
  while true; do
    read -r -p "  ${label} 端口 [回车用随机 ${def_p}]: " val || val=""
    val="$(_sb_trim "$val")"; [[ -z "$val" ]] && val="$def_p"
    sb_valid_port "$val" || { sb_err "端口无效，请输入 1~65535"; continue; }
    [[ "$USED_PORTS" == *" ${val} "* ]] && { sb_err "端口 ${val} 与其他协议冲突，请换一个"; continue; }
    if ss -tuln 2>/dev/null | grep -E "[:.]${val}[[:space:]]" >/dev/null; then
      sb_warn "端口 ${val} 当前已被其他程序占用！"
      read -r -p "  仍坚持使用 ${val}? [y/N]: " yn || yn="n"
      [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || continue
    fi
    USED_PORTS="${USED_PORTS}${val} "; printf -v "$out_var" '%s' "$val"; return 0
  done
}
_inst_ask_nat_ports() {
  local label="$1" def_in="$2" in_var="$3" ext_var="$4" p_in="" p_ext=""
  _inst_ask_port "${label} 内网监听" "$def_in" p_in
  while true; do
    read -r -p "  ${label} 商家面板外部端口 [回车同内网 ${p_in}]: " p_ext || p_ext=""
    p_ext="$(_sb_trim "$p_ext")"; [[ -z "$p_ext" ]] && p_ext="$p_in"
    sb_valid_port "$p_ext" && break || sb_err "外部端口无效，请输入 1~65535"
  done
  printf -v "$in_var" '%s' "$p_in"; printf -v "$ext_var" '%s' "$p_ext"
}

# 5. 极简 4 步交互向导
echo ""
printf '%s========================================================%s\n' "$CYAN" "$R"
printf '             🚀 欢迎安装 sbox-kit v%s\n' "$SBOX_VERSION"
printf '%s========================================================%s\n' "$CYAN" "$R"
printf '  %s一路回车即可按默认配置完成安装，所有参数与进阶插件日后都能在 sb 面板管理。%s\n' "$DIM" "$R"

# [1/4] 选择安装模式
echo ""; printf '%s[1/4] 选择安装模式%s\n' "$BOLD" "$R"
sb_menu_row "1" "$CYAN" "全量模式" "VLESS-Reality · Hy2 · TUIC5 · AnyTLS · VMess（默认）" 12
sb_menu_row "2" "$CYAN" "极简模式" "VLESS-Reality · Hy2 · VMess（适合低配 / NAT 小鸡）" 12
sb_menu_row "3" "$CYAN" "自定义"   "5 种协议逐项自由开关" 12
read -r -p "请选择 [1-3，回车默认 1]: " preset || preset="1"
preset="$(_sb_trim "${preset:-1}")"; [[ "$preset" =~ ^[1-3]$ ]] || preset="1"

low_mem="false"; [[ "$(sb_total_mem_mb)" -lt 512 ]] && low_mem="true"
is_nat="false"; mode="full"
en_vl="true"; en_hy="true"; en_tu="true"; en_an="true"; en_vm="true"
if [[ "$preset" == "2" ]]; then
  mode="mini"; low_mem="true"; is_nat="true"; en_tu="false"; en_an="false"
elif [[ "$preset" == "3" ]]; then
  en_tu="false"; en_an="false"
  read -r -p "  启用 VLESS-Reality ? [Y/n]: " a || a=""; [[ "$(_sb_trim "$a")" =~ ^[Nn]$ ]] && en_vl="false"
  read -r -p "  启用 Hysteria2     ? [Y/n]: " a || a=""; [[ "$(_sb_trim "$a")" =~ ^[Nn]$ ]] && en_hy="false"
  read -r -p "  启用 TUIC v5       ? [y/N]: " a || a=""; [[ "$(_sb_trim "$a")" =~ ^[Yy]$ ]] && en_tu="true"
  read -r -p "  启用 AnyTLS        ? [y/N]: " a || a=""; [[ "$(_sb_trim "$a")" =~ ^[Yy]$ ]] && en_an="true"
  read -r -p "  启用 VMess-WS      ? [Y/n]: " a || a=""; [[ "$(_sb_trim "$a")" =~ ^[Nn]$ ]] && en_vm="false"
  read -r -p "  是否为 NAT 小鸡    ? [y/N]: " a || a=""; [[ "$(_sb_trim "$a")" =~ ^[Yy]$ ]] && is_nat="true"
fi

# [2/4] 分配节点端口
echo ""; printf '%s[2/4] 分配节点端口%s\n' "$BOLD" "$R"
p_vl="$(sb_rand_port)"; p_hy="$(sb_rand_port "$p_vl")"; p_tu="$(sb_rand_port "$p_vl" "$p_hy")"
p_an="$(sb_rand_port "$p_vl" "$p_hy" "$p_tu")"; p_vm="$(sb_rand_port "$p_vl" "$p_hy" "$p_tu" "$p_an")"
ep_vl="$p_vl"; ep_hy="$p_hy"; ep_tu="$p_tu"; ep_an="$p_an"; ep_vm="$p_vm"

if [[ "$is_nat" == "true" ]]; then
  echo "  NAT 模式，请确认各协议内网端口与商家面板外部端口（回车用随机端口）："
  [[ "$en_vl" == "true" ]] && _inst_ask_nat_ports "VLESS " "$p_vl" p_vl ep_vl
  [[ "$en_hy" == "true" ]] && _inst_ask_nat_ports "Hy2   " "$p_hy" p_hy ep_hy
  [[ "$en_tu" == "true" ]] && _inst_ask_nat_ports "TUIC5 " "$p_tu" p_tu ep_tu
  [[ "$en_an" == "true" ]] && _inst_ask_nat_ports "AnyTLS" "$p_an" p_an ep_an
  [[ "$en_vm" == "true" ]] && _inst_ask_nat_ports "VMess " "$p_vm" p_vm ep_vm
else
  sb_menu_row "1" "$CYAN" "随机端口" "自动分配高位随机端口（默认）" 12
  sb_menu_row "2" "$CYAN" "手动指定" "逐个输入端口（回车则该项用随机端口）" 12
  read -r -p "请选择 [1-2，回车默认 1]: " pmode || pmode="1"
  if [[ "$(_sb_trim "${pmode:-1}")" == "2" ]]; then
    [[ "$en_vl" == "true" ]] && { _inst_ask_port "VLESS " "$p_vl" p_vl; ep_vl="$p_vl"; }
    [[ "$en_hy" == "true" ]] && { _inst_ask_port "Hy2   " "$p_hy" p_hy; ep_hy="$p_hy"; }
    [[ "$en_tu" == "true" ]] && { _inst_ask_port "TUIC5 " "$p_tu" p_tu; ep_tu="$p_tu"; }
    [[ "$en_an" == "true" ]] && { _inst_ask_port "AnyTLS" "$p_an" p_an; ep_an="$p_an"; }
    [[ "$en_vm" == "true" ]] && { _inst_ask_port "VMess " "$p_vm" p_vm; ep_vm="$p_vm"; }
  fi
fi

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

# [3/4] 选择节点地址模式
echo ""
det_v4="$(sb_detect_ip4)"; det_v6="$(sb_detect_ip6)"
v4_tag="${DIM}未检测到${R}"; [[ -n "$det_v4" ]] && v4_tag="${GREEN}可用${R}"
v6_tag="${DIM}未检测到${R}"; [[ -n "$det_v6" ]] && v6_tag="${GREEN}可用${R}"
def_stack="1"; v4_def="，默认"; v6_def=""
[[ -z "$det_v4" && -n "$det_v6" ]] && { def_stack="2"; v4_def=""; v6_def="，当前仅V6默认"; }

printf '%s[3/4] 选择节点地址模式%s（本机检测：IPv4 %s · IPv6 %s）\n' "$BOLD" "$R" "$v4_tag" "$v6_tag"
sb_menu_row "1" "$CYAN" "仅 IPv4"  "只生成 IPv4 节点（兼容性最好${v4_def}）" 12
sb_menu_row "2" "$CYAN" "仅 IPv6"  "只生成 IPv6 节点（直连通常更快${v6_def}）" 12
sb_menu_row "3" "$CYAN" "双栈输出" "同时生成 IPv4 + IPv6 两套节点" 12
read -r -p "请选择 [1-3，回车默认 ${def_stack}]: " smode || smode="$def_stack"
smode="$(_sb_trim "${smode:-$def_stack}")"; [[ "$smode" =~ ^[1-3]$ ]] || smode="$def_stack"
case "$smode" in
  2) node_stack="v6_only"; dual_stack="false" ;;
  3) node_stack="dual";    dual_stack="true"  ;;
  *) node_stack="v4_only"; dual_stack="false" ;;
esac

# [4/4] 订阅输出方式
echo ""
printf '%s[4/4] 订阅输出方式%s（节点均会自动生成，按需选导入方式）\n' "$BOLD" "$R"
sb_menu_row "1" "$CYAN" "内置直链"   "自动安装「订阅直链」插件，输出整份订阅链接与二维码（默认）" 12
sb_menu_row "2" "$CYAN" "单节点链接" "不生成整份订阅，装完直接打印单节点与二维码（0 额外进程）" 12
read -r -p "请选择 [1-2，回车默认 1]: " sub_mode || sub_mode="1"
sub_mode="$(_sb_trim "${sub_mode:-1}")"; [[ "$sub_mode" =~ ^[1-2]$ ]] || sub_mode="1"

want_sub_httpd=0; sub_formats='[]'
if [[ "$sub_mode" == "1" ]]; then
  want_sub_httpd=1
  echo ""; printf '  %s选择订阅格式（多选用空格隔开，回车默认 1）%s\n' "$BOLD" "$R"
  sb_menu_row "1" "$CYAN" "Clash"    "clmi.yaml（FlClash / Clash Verge / Stash）" 12
  sb_menu_row "2" "$CYAN" "通用链接" "sub.txt（Shadowrocket / v2rayN / NekoBox）" 12
  sb_menu_row "3" "$CYAN" "sing-box" "sbox.json（sing-box 原生客户端）" 12
  while true; do
    read -r -p "请输入编号（多选用空格隔开，如 1 2 或 1 2 3，回车默认 1）: " fmode || fmode="1"
    fmode="$(_sb_trim "${fmode:-1}")"; [[ -z "$fmode" ]] && fmode="1"
    fparsed="$(_sb_parse_space_nums 3 "$fmode")" && break
    sb_warn "格式无效，多选请用空格隔开编号（1~3），例如：1 2 或 1 2 3。"
  done
  sel_fmts=()
  for ftok in $fparsed; do
    case "$ftok" in 1) sel_fmts+=("flclash") ;; 2) sel_fmts+=("v2ray") ;; 3) sel_fmts+=("singbox") ;; esac
  done
  sub_formats="$(printf '%s\n' "${sel_fmts[@]}" | "$JQ_BIN" -R . | "$JQ_BIN" -s .)"
fi

# 生成凭据与初始配置
echo ""; sb_info "正在生成随机密钥、证书与初始配置..."
uuid="$(sb_gen_uuid)"; pwd_str="$(sb_gen_uuid)"
kp="$(sb_gen_reality_keypair)"
r_priv="$(printf '%s\n' "$kp" | awk '/PrivateKey:/{print $2}')"
r_pub="$(printf '%s\n' "$kp" | awk '/PublicKey:/{print $2}')"
r_sid="$(sb_rand_hex 4)"; sub_tok="$(sb_rand_hex 8)"
sb_gen_self_signed_cert "www.bing.com"

tmp_p="$(mktemp "$SBOX_ETC_DIR/.profile.XXXXXX")"
"$JQ_BIN" -n \
  --arg hname "$(hostname)" --arg mode "$mode" --argjson low "$low_mem" --argjson nat "$is_nat" \
  --argjson has_v4 "$([[ -n "$det_v4" ]] && echo true || echo false)" \
  --arg nstack "$node_stack" --argjson dstack "$dual_stack" \
  --argjson evl "$en_vl" --argjson ehy "$en_hy" --argjson etu "$en_tu" --argjson ean "$en_an" --argjson evm "$en_vm" \
  --argjson pvl "$p_vl" --argjson epvl "$ep_vl" --argjson phy "$p_hy" --argjson ephy "$ep_hy" \
  --argjson ptu "$p_tu" --argjson eptu "$ep_tu" --argjson pan "$p_an" --argjson epan "$ep_an" \
  --argjson pvm "$p_vm" --argjson epvm "$ep_vm" \
  --arg uuid "$uuid" --arg pwd "$pwd_str" --arg rpriv "$r_priv" --arg rpub "$r_pub" --arg rsid "$r_sid" \
  --arg tok "$sub_tok" --argjson fmts "$sub_formats" '
  {
    version: 1,
    host: {
      name: $hname, mode: $mode, low_mem: $low, is_nat: $nat, domain: "", v6_addr: "", v4_addr: "",
      node_stack: $nstack, dual_stack: $dstack,
      outbound_strategy: (if ($nat or $has_v4) then "ipv4_only" else "default" end), ipv4_only: ($nat or $has_v4)
    },
    protocols: {
      vless:  { enabled: $evl, port: $pvl, ext_port: $epvl, sni: "www.apple.com" },
      hy2:    { enabled: $ehy, port: $phy, ext_port: $ephy, up_mbps: 120, down_mbps: 200 },
      tuic5:  { enabled: $etu, port: $ptu, ext_port: $eptu },
      anytls: { enabled: $ean, port: $pan, ext_port: $epan },
      vmess:  { enabled: $evm, port: $pvm, ext_port: $epvm, ws_path: ("/" + $uuid + "-vm") }
    },
    auth: { uuid: $uuid, password: $pwd, reality_private_key: $rpriv, reality_public_key: $rpub, reality_short_id: $rsid },
    certs: { mode: "self_signed", sni: "www.bing.com", cert_path: "", key_path: "" },
    subscription: { formats: $fmts, hosting: "none", token: $tok, public_url: "" },
    plugins: { enabled: [], disabled: [] }
  }
' > "$tmp_p"
sb_atomic_write "$tmp_p" "$SBOX_PROFILE" 600

sb_write_singbox_service
sb_apply_config || sb_warn "sing-box 首次启动未成功，请排查服务状态。"
sb_render_subscriptions || true

if [[ "$want_sub_httpd" -eq 1 ]]; then
  echo ""; sb_info "正在自动安装并配置「订阅直链」插件..."
  sb_plugin_install_official "sub-httpd" || true
  sb_render_subscriptions || true
fi

if [[ "$(sb_get '.protocols.vmess.enabled' 'false')" == "true" ]]; then
  echo ""
  sb_warn "提示：当前 VMess 为无 TLS 基础模式，建议稍后在 [4] 插件管理 开启「Argo 隧道」升级加密通道，或在 [2] 关闭 VMess。"
fi

echo ""
printf '%s========================================================%s\n' "$GREEN" "$R"
printf '                ✓ sbox-kit 安装完成！\n'
printf '%s========================================================%s\n' "$GREEN" "$R"
printf '  sing-box 状态 : %s (%s)\n' "$(sb_service_badge sing-box)" "$(sb_singbox_current_ver)"
printf '  日常快捷命令  : sb (控制面板)  |  sb --sync (同步)  |  sb --uninstall (彻底卸载)\n'
sb_firewall_hint 1 || true
sb_print_share_summary || true
printf '  %s提示：进阶插件（Argo / 赛风 / 快捷分流 / BBR 加速）请在控制面板 [4] 插件管理按需安装。%s\n' "$DIM" "$R"

if [[ -t 0 ]]; then
  echo ""
  read -r -p "${CYAN}扫码完成后，按回车直接进入 sb 控制面板（按 Ctrl+C 退出）...${R}" _ || exit 0
  exec "${SBOX_BIN_DIR}/sb"
fi
