#!/usr/bin/env bash
# sbox-kit install.sh - 面向 Debian / Ubuntu 的极简一键安装引导脚本
set -euo pipefail

REPO_RAW="${SBOX_REPO_RAW:-https://raw.githubusercontent.com/pitterfishback/sbox-kit/main}"
OFFLINE_SRC=""
NON_INTERACTIVE="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --offline-src) OFFLINE_SRC="$2"; shift 2 ;;
    --core-only) NON_INTERACTIVE="1"; shift ;;
    --uninstall)
      if [[ -x /usr/local/bin/sb ]]; then
        exec /usr/local/bin/sb --uninstall
      else
        echo "未检测到已安装的 sbox-kit (/usr/local/bin/sb)" >&2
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

# 1. 确保基础微型依赖 (curl / openssl / jq)
for dep in curl openssl tar; do
  if ! command -v "$dep" >/dev/null 2>&1; then
    apt-get update -qq && apt-get install -y -qq curl openssl ca-certificates tar
    break
  fi
done

if ! command -v jq >/dev/null 2>&1; then
  echo "● 安装微型静态 jq (${ARCH})..."
  jq_tmp="$(mktemp /tmp/.jq-dl.XXXXXX)"
  curl -fsSL -o "$jq_tmp" "https://github.com/jqlang/jq/releases/latest/download/jq-linux-${ARCH}"
  chmod 755 "$jq_tmp"
  mv -f "$jq_tmp" "${SBOX_BIN_DIR}/jq"
fi

# 2. 部署纯核心代码至 /opt/sbox-kit/（与插件物理隔离）
mkdir -p "${SBOX_CORE_DIR}/bin" "${SBOX_CORE_DIR}/lib" "${SBOX_CORE_DIR}/official-plugins-cache"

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

# 仅缓存官方插件源码供 [4] 插件管理离线按需安装，绝不默认启用
for pl in argo.sh node-merge.sh vwarp.sh; do
  fetch_file "official-plugins/${pl}" "${SBOX_CORE_DIR}/official-plugins-cache/${pl}" 644 || true
done

# 建立常用快捷命令软链
ln -sf "${SBOX_CORE_DIR}/bin/sbox-kit" "${SBOX_BIN_DIR}/sbox-kit"
ln -sf "${SBOX_CORE_DIR}/bin/sbox-kit" "${SBOX_BIN_DIR}/sb"
cat > "${SBOX_BIN_DIR}/sb2" <<'EOF'
#!/usr/bin/env bash
exec /usr/local/bin/sb --plugin node-merge "$@"
EOF
chmod 755 "${SBOX_BIN_DIR}/sb2"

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
  sb_install_singbox_version "${lat_tag#v}"
fi

# --core-only 模式仅安装核心与二进制，方便老机子迁移脚本直接导入原参数
if [[ "$NON_INTERACTIVE" == "1" ]]; then
  sb_ok "sbox-kit 核心已安装至 ${SBOX_CORE_DIR}（--core-only 模式）"
  exit 0
fi

# 4. 交互式初始化 profile.json（若尚不存在）
if [[ ! -f "$SBOX_PROFILE" ]]; then
  echo ""
  sb_info "请选择本机初始化预设："
  echo "  [1] 全能常规模式 (5 协议全开，适合常规公网 VPS)"
  echo "  [2] 极简 / NAT 小鸡模式 (VLESS + Hy2 + VMess，自动低内存限额与 NAT 端口映射)"
  echo "  [3] 自定义 5 选 N"
  read -r -p "请选择 [1-3，回车默认 1]: " preset || preset="1"
  preset="${preset:-1}"

  total_mb="$(sb_total_mem_mb)"
  low_mem="false"
  [[ "$total_mb" -lt 512 ]] && low_mem="true"
  is_nat="false"
  mode="full"
  en_vl="true"; en_hy="true"; en_tu="true"; en_an="true"; en_vm="true"

  if [[ "$preset" == "2" ]]; then
    mode="mini"; low_mem="true"; is_nat="true"
    en_tu="false"; en_an="false"
  elif [[ "$preset" == "3" ]]; then
    read -r -p "启用 VLESS-Reality? [Y/n]: " a && [[ "$a" =~ ^[Nn]$ ]] && en_vl="false"
    read -r -p "启用 Hysteria2?     [Y/n]: " a && [[ "$a" =~ ^[Nn]$ ]] && en_hy="false"
    read -r -p "启用 TUIC v5?       [y/N]: " a && [[ ! "$a" =~ ^[Yy]$ ]] && en_tu="false"
    read -r -p "启用 AnyTLS?        [y/N]: " a && [[ ! "$a" =~ ^[Yy]$ ]] && en_an="false"
    read -r -p "启用 VMess-WS?      [Y/n]: " a && [[ "$a" =~ ^[Nn]$ ]] && en_vm="false"
    read -r -p "是否为 NAT 小鸡?    [y/N]: " a && [[ "$a" =~ ^[Yy]$ ]] && is_nat="true"
  fi

  p_vl="$(sb_rand_port)"; ep_vl="$p_vl"
  p_hy="$(sb_rand_port)"; ep_hy="$p_hy"
  p_tu="$(sb_rand_port)"; ep_tu="$p_tu"
  p_an="$(sb_rand_port)"; ep_an="$p_an"
  p_vm="8080"; ep_vm="8080"

  if [[ "$is_nat" == "true" ]]; then
    [[ "$en_vl" == "true" ]] && { read -r -p "VLESS 内网监听端口 [回车默认 34433]: " t && p_vl="${t:-34433}"; read -r -p "VLESS 商家面板外部端口 [回车同内网 ${p_vl}]: " t && ep_vl="${t:-$p_vl}"; }
    [[ "$en_hy" == "true" ]] && { read -r -p "Hy2   内网监听端口 [回车默认 34434]: " t && p_hy="${t:-34434}"; read -r -p "Hy2   商家面板外部端口 [回车同内网 ${p_hy}]: " t && ep_hy="${t:-$p_hy}"; }
    [[ "$en_tu" == "true" ]] && { read -r -p "TUIC5 内网监听端口 [回车随机 ${p_tu}]: " t && p_tu="${t:-$p_tu}"; read -r -p "TUIC5 商家面板外部端口 [回车同内网 ${p_tu}]: " t && ep_tu="${t:-$p_tu}"; }
    [[ "$en_an" == "true" ]] && { read -r -p "AnyTLS 内网监听端口 [回车随机 ${p_an}]: " t && p_an="${t:-$p_an}"; read -r -p "AnyTLS 商家面板外部端口 [回车同内网 ${p_an}]: " t && ep_an="${t:-$p_an}"; }
  else
    echo ""
    echo "端口分配方式："
    echo "  [1] 自动随机生成高位端口（推荐，直接回车最省事）"
    echo "  [2] 手动指定每个协议的端口"
    read -r -p "请选择 [1-2，回车默认 1]: " pmode || pmode="1"
    if [[ "$pmode" == "2" ]]; then
      [[ "$en_vl" == "true" ]] && { read -r -p "VLESS  端口 [回车用随机 ${p_vl}]: " t && p_vl="${t:-$p_vl}"; ep_vl="$p_vl"; }
      [[ "$en_hy" == "true" ]] && { read -r -p "Hy2    端口 [回车用随机 ${p_hy}]: " t && p_hy="${t:-$p_hy}"; ep_hy="$p_hy"; }
      [[ "$en_tu" == "true" ]] && { read -r -p "TUIC5  端口 [回车用随机 ${p_tu}]: " t && p_tu="${t:-$p_tu}"; ep_tu="$p_tu"; }
      [[ "$en_an" == "true" ]] && { read -r -p "AnyTLS 端口 [回车用随机 ${p_an}]: " t && p_an="${t:-$p_an}"; ep_an="$p_an"; }
      [[ "$en_vm" == "true" ]] && { read -r -p "VMess  端口 [回车默认 8080]: " t && p_vm="${t:-8080}"; ep_vm="$p_vm"; }
    fi
  fi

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
    --argjson evl "$en_vl" --argjson ehy "$en_hy" --argjson etu "$en_tu" --argjson ean "$en_an" --argjson evm "$en_vm" \
    --argjson pvl "$p_vl" --argjson epvl "$ep_vl" \
    --argjson phy "$p_hy" --argjson ephy "$ep_hy" \
    --argjson ptu "$p_tu" --argjson eptu "$ep_tu" \
    --argjson pan "$p_an" --argjson epan "$ep_an" \
    --argjson pvm "$p_vm" --argjson epvm "$ep_vm" \
    --arg uuid "$uuid" --arg pwd "$pwd_str" --arg rpriv "$r_priv" --arg rpub "$r_pub" --arg rsid "$r_sid" \
    --arg tok "$sub_tok" '
    {
      version: 1,
      host: {
        name: $hname, mode: $mode, low_mem: $low, is_nat: $nat,
        domain: "", v6_addr: "", v4_addr: "",
        node_stack: "dual", dual_stack: true,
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
      subscription: { formats: ["flclash"], hosting: "none", token: $tok, public_url: "" },
      plugins: { enabled: [], disabled: [] }
    }
  ' > "$tmp_p"
  sb_atomic_write "$tmp_p" "$SBOX_PROFILE" 600
fi

sb_write_singbox_service
sb_apply_config
sb_render_subscriptions
sb_firewall_hint 1

echo ""
sb_ok "sbox-kit 安装完成！敲 sb 进入控制面板，如需 Argo / 赛风 / 节点聚合请在菜单 [4] 插件管理按需开启。"
