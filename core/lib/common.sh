#!/usr/bin/env bash
# sbox-kit core/lib/common.sh - 底层公共常量、防呆工具与系统探测

# 允许通过环境变量覆盖，便于沙盒离线校验
SBOX_VERSION="1.0.0"
SBOX_CORE_DIR="${SBOX_CORE_DIR:-/opt/sbox-kit}"
SBOX_ETC_DIR="${SBOX_ETC_DIR:-/etc/sbox-kit}"
SBOX_VAR_DIR="${SBOX_VAR_DIR:-/var/lib/sbox-kit}"
SBOX_BIN_DIR="${SBOX_BIN_DIR:-/usr/local/bin}"
SBOX_BAK_DIR="${SBOX_BAK_DIR:-/var/backups/sbox-kit}"
SBOX_SYSTEMD_DIR="${SBOX_SYSTEMD_DIR:-/etc/systemd/system}"
SBOX_OFFICIAL_SRC="${SBOX_OFFICIAL_SRC:-$SBOX_CORE_DIR/official-plugins-cache}"
SBOX_REPO_RAW="${SBOX_REPO_RAW:-https://raw.githubusercontent.com/pitterfishback/sbox-kit/main}"

SBOX_PROFILE="$SBOX_ETC_DIR/profile.json"
SBOX_CONFIG="$SBOX_ETC_DIR/config.json"
SBOX_CERTS_DIR="$SBOX_ETC_DIR/certs"
SBOX_DATA_DIR="$SBOX_ETC_DIR/data"
SBOX_PLUGINS_OFFICIAL="$SBOX_ETC_DIR/plugins/official"
SBOX_PLUGINS_CUSTOM="$SBOX_ETC_DIR/plugins/custom"
SBOX_SUB_PUBLIC_DIR="$SBOX_VAR_DIR/sub"

SING_BOX_BIN="${SING_BOX_BIN:-$SBOX_BIN_DIR/sing-box}"
JQ_BIN="${JQ_BIN:-$(command -v jq 2>/dev/null || echo "$SBOX_BIN_DIR/jq")}"

# 终端颜色
R=$'\033[0m'
DIM=$'\033[2m'
BOLD=$'\033[1m'
RED=$'\033[1;31m'
GREEN=$'\033[1;32m'
YELLOW=$'\033[1;33m'
CYAN=$'\033[1;36m'

sb_info() { printf '%s●%s %s\n' "$CYAN" "$R" "$*"; }
sb_ok()   { printf '%s✓%s %s\n' "$GREEN" "$R" "$*"; }
sb_warn() { printf '%s!%s %s\n' "$YELLOW" "$R" "$*" >&2; }
sb_err()  { printf '%s✗%s %s\n' "$RED" "$R" "$*" >&2; }

# 纯 Bash 精确计算 UTF-8 中英文混排终端显示列宽
_sb_display_width() {
  local s="$1" chars bytes
  chars=${#s}
  bytes="$(LC_ALL=C printf '%s' "$s" | wc -c)"
  echo $(( chars + (bytes - chars) / 2 ))
}

_sb_trim() {
  local s="${1:-}"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

_sb_pause() {
  [[ -t 0 ]] || return 0
  read -r -p "${DIM}按回车继续...${R}" _ || true
}

sb_valid_port() {
  local p="${1:-}"
  [[ "$p" =~ ^[0-9]+$ && "$p" -ge 1 && "$p" -le 65535 ]]
}

# 严格按空格切分解析多选编号（1..max_num），拒绝无空格连写（如 12），去重输出
_sb_parse_space_nums() {
  local max_n="$1" raw="$2"
  local tok seen=" " out=()
  for tok in $raw; do
    if [[ ! "$tok" =~ ^[0-9]+$ || "$tok" -lt 1 || "$tok" -gt "$max_n" ]]; then
      return 1
    fi
    if [[ "$seen" != *" $tok "* ]]; then
      seen="${seen}${tok} "
      out+=("$tok")
    fi
  done
  [[ ${#out[@]} -gt 0 ]] || return 1
  printf '%s' "${out[*]}"
}

sb_require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    sb_err "请使用 root 权限运行本工具。"
    exit 1
  fi
}

sb_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) sb_err "暂不支持的架构: $(uname -m)"; return 1 ;;
  esac
}

sb_ensure_dirs() {
  mkdir -p "$SBOX_ETC_DIR" "$SBOX_CERTS_DIR" "$SBOX_DATA_DIR" \
           "$SBOX_PLUGINS_OFFICIAL" "$SBOX_PLUGINS_CUSTOM" \
           "$SBOX_BAK_DIR" "$SBOX_SUB_PUBLIC_DIR"
  chmod 700 "$SBOX_ETC_DIR" "$SBOX_CERTS_DIR" "$SBOX_DATA_DIR" \
            "$SBOX_PLUGINS_OFFICIAL" "$SBOX_PLUGINS_CUSTOM" "$SBOX_BAK_DIR"
  chmod 711 "$SBOX_VAR_DIR" "$SBOX_SUB_PUBLIC_DIR"
  # 便利软链：/etc/sbox-kit/sub -> /var/lib/sbox-kit/sub（兼顾 700 密钥锁与 Caddy 静态读权限）
  if [[ ! -L "$SBOX_ETC_DIR/sub" && ! -d "$SBOX_ETC_DIR/sub" ]]; then
    ln -s "$SBOX_SUB_PUBLIC_DIR" "$SBOX_ETC_DIR/sub"
  fi
}

sb_get() {
  local expr="$1"
  local def="${2:-}"
  [[ -f "$SBOX_PROFILE" ]] || { printf '%s' "$def"; return 0; }
  local val
  val="$("$JQ_BIN" -r "($expr) // empty" "$SBOX_PROFILE" 2>/dev/null || true)"
  if [[ -z "$val" ]]; then
    printf '%s' "$def"
  else
    printf '%s' "$val"
  fi
}

sb_set() {
  [[ -f "$SBOX_PROFILE" ]] || { sb_err "未找到 $SBOX_PROFILE"; return 1; }
  [[ $# -ge 1 ]] || { sb_err "sb_set 缺少 jq 表达式"; return 1; }
  local tmp
  tmp="$(mktemp "$SBOX_ETC_DIR/.profile.XXXXXX")"
  if "$JQ_BIN" "$@" "$SBOX_PROFILE" > "$tmp" && "$JQ_BIN" empty "$tmp" 2>/dev/null; then
    sb_atomic_write "$tmp" "$SBOX_PROFILE" 600
  else
    rm -f "$tmp"
    sb_err "更新 profile.json 失败，已保持原配置不变。"
    return 1
  fi
}

sb_atomic_write() {
  local src="$1"
  local dst="$2"
  local mode="${3:-600}"
  mkdir -p "$(dirname "$dst")"
  chmod "$mode" "$src"
  mv -f "$src" "$dst"
}

sb_download() {
  local url="$1"
  local dst="$2"
  local tmp
  tmp="$(mktemp "${dst}.dl.XXXXXX")"
  if curl -fsSL --retry 2 --connect-timeout 15 --max-time 180 -o "$tmp" "$url"; then
    if [[ ! -s "$tmp" ]]; then
      rm -f "$tmp"
      sb_err "下载内容为空: $url"
      return 1
    fi
    # 防止 503/HTML 错误页面伪装成脚本或二进制
    if head -c 64 "$tmp" 2>/dev/null | tr '[:upper:]' '[:lower:]' | grep -qE '<!doctype html|<html'; then
      rm -f "$tmp"
      sb_err "上游返回了 HTML 错误页而非目标文件: $url"
      return 1
    fi
    mv -f "$tmp" "$dst"
    return 0
  else
    rm -f "$tmp"
    sb_err "下载失败: $url"
    return 1
  fi
}

sb_backup_and_swap() {
  local live="$1"
  local new_bin="$2"
  local base
  base="$(basename "$live")"
  mkdir -p "$SBOX_BAK_DIR"
  chmod 700 "$SBOX_BAK_DIR"
  if [[ -f "$live" ]]; then
    ln -f "$live" "$SBOX_BAK_DIR/${base}.bak" 2>/dev/null || cp -a "$live" "$SBOX_BAK_DIR/${base}.bak"
  fi
  chmod 755 "$new_bin"
  mv -f "$new_bin" "$live"
}

sb_rollback_bin() {
  local live="$1"
  local base
  base="$(basename "$live")"
  local bak="$SBOX_BAK_DIR/${base}.bak"
  if [[ -f "$bak" ]]; then
    cp -f "$bak" "${live}.rb.$$"
    chmod 755 "${live}.rb.$$"
    mv -f "${live}.rb.$$" "$live"
    return 0
  fi
  return 1
}

sb_github_latest_tag() {
  local repo="$1"
  local tag=""
  # 优先通过 releases/latest 302 跳转解析版本号，避免 GitHub API 匿名限流
  tag="$(curl -fsSLI --connect-timeout 10 --max-time 20 -o /dev/null -w '%{url_effective}' "https://github.com/${repo}/releases/latest" 2>/dev/null | sed -n 's#.*/tag/##p' || true)"
  if [[ -z "$tag" || "$tag" == *"/releases"* ]]; then
    tag="$(curl -fsSL --connect-timeout 10 --max-time 20 "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null | "$JQ_BIN" -r '.tag_name // empty' 2>/dev/null || true)"
  fi
  printf '%s' "$tag"
}

sb_validate_host() {
  local raw="${1:-}"
  [[ -n "$raw" && ${#raw} -le 253 ]] || return 1
  [[ "$raw" =~ ^[A-Za-z0-9.:_-]+$ ]] || return 1
  [[ "$raw" != -* && "$raw" != .* && "$raw" != *. ]] || return 1
  return 0
}

sb_detect_ip4() {
  local ip="" pub=""
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  if [[ -z "$ip" || "$ip" =~ ^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]; then
    pub="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl -4fsSL --connect-timeout 5 --max-time 8 https://api.ipify.org 2>/dev/null \
      || env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl -4fsSL --connect-timeout 5 --max-time 8 https://ifconfig.me/ip 2>/dev/null || true)"
    ip="$pub"
  fi
  printf '%s' "${ip//[$'\r\n ']}"
}

sb_detect_ip6() {
  local ip="" pub=""
  ip="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  if [[ -z "$ip" || "$ip" =~ ^(fe80:|fc|fd) ]]; then
    pub="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl -6fsSL --connect-timeout 5 --max-time 8 https://api6.ipify.org 2>/dev/null || true)"
    ip="$pub"
  fi
  printf '%s' "${ip//[$'\r\n ']}"
}

sb_gen_uuid() {
  if [[ -r /proc/sys/kernel/random/uuid ]]; then
    cat /proc/sys/kernel/random/uuid
  elif [[ -x "$SING_BOX_BIN" ]]; then
    "$SING_BOX_BIN" generate uuid
  else
    openssl rand -hex 16 | sed -E 's/(.{8})(.{4})(.{4})(.{4})(.{12})/\1-\2-\3-\4-\5/'
  fi
}

sb_rand_hex() {
  openssl rand -hex "${1:-8}"
}

sb_rand_port() {
  local exclude=" $* "
  local p try=0
  while [[ $try -lt 60 ]]; do
    p=$(( (RANDOM % 40000) + 15000 ))
    if [[ "$exclude" == *" $p "* ]]; then
      try=$((try + 1))
      continue
    fi
    if ! ss -tuln 2>/dev/null | grep -E "[:.]${p}[[:space:]]" >/dev/null; then
      echo "$p"
      return 0
    fi
    try=$((try + 1))
  done
  echo $(( (RANDOM % 40000) + 15000 ))
}

_sb_nft_drop_input_chains() {
  nft list ruleset 2>/dev/null | awk '
    /^table / { fam=$2; tbl=$3; gsub(/\{$/, "", tbl) }
    /^[[:space:]]*chain / { chn=$2; gsub(/\{$/, "", chn) }
    /hook input/ && /policy drop/ { if (fam && tbl && chn) print fam, tbl, chn }
  '
}

_sb_nft_port_allowed() {
  local fam="$1" tbl="$2" chn="$3" proto="$4" port="$5"
  nft list chain "$fam" "$tbl" "$chn" 2>/dev/null \
    | grep -E "${proto}[[:space:]]+dport[[:space:]]+(\{[^}]*\b${port}\b|${port}\b).*accept" >/dev/null
}

# 智能检测服务器防火墙并按 TCP / UDP 精准提示需放行端口（支持 UFW / firewalld / iptables / nftables 可选 y/N 一键放行节点端口，不动 SSH）
sb_firewall_hint() {
  local allow_prompt="${1:-0}"
  [[ -f "$SBOX_PROFILE" ]] || return 0

  local is_nat argo_on="0"
  is_nat="$(sb_get '.host.is_nat' 'false')"
  if [[ -f "$SBOX_PLUGINS_OFFICIAL/argo.sh" ]] && sb_plugin_is_enabled argo official && [[ -s "$SBOX_DATA_DIR/argo.json" ]]; then
    argo_on="1"
  fi

  local tcp_list=() udp_list=() fw_rules=() vmess_local="0" vmess_port=""
  local p
  if [[ "$(sb_get '.protocols.vless.enabled')" == "true" ]]; then
    p="$(sb_get '.protocols.vless.port')"
    tcp_list+=("${p}(VLESS)"); fw_rules+=("${p}/tcp")
  fi
  if [[ "$(sb_get '.protocols.anytls.enabled')" == "true" ]]; then
    p="$(sb_get '.protocols.anytls.port')"
    tcp_list+=("${p}(AnyTLS)"); fw_rules+=("${p}/tcp")
  fi
  if [[ "$(sb_get '.protocols.vmess.enabled')" == "true" ]]; then
    vmess_port="$(sb_get '.protocols.vmess.port')"
    if [[ "$argo_on" == "1" ]]; then
      vmess_local="1"
    else
      tcp_list+=("${vmess_port}(VMess)"); fw_rules+=("${vmess_port}/tcp")
    fi
  fi
  if [[ "$(sb_get '.protocols.hy2.enabled')" == "true" ]]; then
    p="$(sb_get '.protocols.hy2.port')"
    udp_list+=("${p}(Hy2)"); fw_rules+=("${p}/udp")
  fi
  if [[ "$(sb_get '.protocols.tuic5.enabled')" == "true" ]]; then
    p="$(sb_get '.protocols.tuic5.port')"
    udp_list+=("${p}(TUIC5)"); fw_rules+=("${p}/udp")
  fi

  # 若已启用「订阅直链」插件（常驻模式或临时直链运行中），同步纳入端口放行列表
  if [[ -f "$SBOX_PLUGINS_OFFICIAL/sub-httpd.sh" ]] && sb_plugin_is_enabled sub-httpd official && [[ -s "$SBOX_DATA_DIR/sub-httpd.json" ]]; then
    local sh_mode sh_port sh_tpid="" sh_active=0
    sh_mode="$("$JQ_BIN" -r '.mode // "daemon"' "$SBOX_DATA_DIR/sub-httpd.json" 2>/dev/null || echo daemon)"
    sh_port="$("$JQ_BIN" -r '.port // empty' "$SBOX_DATA_DIR/sub-httpd.json" 2>/dev/null || true)"
    if [[ "$sh_mode" == "daemon" ]]; then
      sh_active=1
    elif [[ -f /run/sbox-sub-httpd-temp.pid ]]; then
      sh_tpid="$(cat /run/sbox-sub-httpd-temp.pid 2>/dev/null || true)"
      [[ -n "$sh_tpid" ]] && kill -0 "$sh_tpid" 2>/dev/null && sh_active=1
    fi
    if [[ "$sh_active" -eq 1 ]] && sb_valid_port "$sh_port"; then
      tcp_list+=("${sh_port}(订阅直链)"); fw_rules+=("${sh_port}/tcp")
    fi
  fi

  [[ ${#tcp_list[@]} -gt 0 || ${#udp_list[@]} -gt 0 || "$vmess_local" == "1" ]] || return 0

  # 识别当前服务器防火墙类型
  local fw_type="none"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    fw_type="ufw"
  elif systemctl is-active --quiet firewalld 2>/dev/null && command -v firewall-cmd >/dev/null 2>&1; then
    fw_type="firewalld"
  elif systemctl is-active --quiet nftables 2>/dev/null || (command -v nft >/dev/null 2>&1 && [[ "$(nft list ruleset 2>/dev/null | wc -l)" -gt 5 ]]); then
    fw_type="nftables"
  elif command -v iptables >/dev/null 2>&1 && iptables -S INPUT 2>/dev/null | grep -qE -- '-P INPUT DROP|-j DROP|-j REJECT'; then
    fw_type="iptables"
  fi

  echo ""
  case "$fw_type" in
    ufw|firewalld|nftables|iptables)
      printf '%s!%s 端口放行提示（检测到本机已开启 %s 防火墙）：\n' "$YELLOW" "$R" "$fw_type"
      ;;
    *)
      printf '%s●%s 端口放行提示（本机未检测到拦截型防火墙；如使用阿里云/甲骨文/AWS 等云商，请在网页安全组放行）：\n' "$CYAN" "$R"
      ;;
  esac

  if [[ "$is_nat" == "true" ]]; then
    printf '  说明：当前为 NAT 小鸡模式，请在商家端口转发面板将下列内网端口映射出去。\n'
  fi
  if [[ ${#tcp_list[@]} -gt 0 ]]; then
    local joined="${tcp_list[0]}" idx
    for ((idx = 1; idx < ${#tcp_list[@]}; idx++)); do joined="${joined}, ${tcp_list[$idx]}"; done
    printf '    TCP 端口 : %s\n' "$joined"
  fi
  if [[ ${#udp_list[@]} -gt 0 ]]; then
    local joined="${udp_list[0]}" idx
    for ((idx = 1; idx < ${#udp_list[@]}; idx++)); do joined="${joined}, ${udp_list[$idx]}"; done
    printf '    UDP 端口 : %s\n' "$joined"
  fi
  if [[ "$vmess_local" == "1" ]]; then
    printf '    备注     : VMess (127.0.0.1:%s) 仅本机内部供 Argo 使用，无需对外开放。\n' "$vmess_port"
  fi

  [[ "$allow_prompt" == "1" && ${#fw_rules[@]} -gt 0 && -t 0 && "$fw_type" != "none" ]] || return 0

  # 对于 nftables，先检测是否所有端口均已放行
  local nft_chains=()
  if [[ "$fw_type" == "nftables" ]]; then
    local line
    while IFS= read -r line; do
      [[ -n "$line" ]] && nft_chains+=("$line")
    done < <(_sb_nft_drop_input_chains)

    if [[ ${#nft_chains[@]} -eq 0 ]]; then
      sb_info "未检测到默认丢弃型 nftables input 链，如需手动放行请按上方端口配置规则。"
      return 0
    fi

    local missing_any=0 r rp rproto fam tbl chn
    for r in "${fw_rules[@]}"; do
      rp="${r%/*}"; rproto="${r#*/}"
      for line in "${nft_chains[@]}"; do
        read -r fam tbl chn <<< "$line"
        if ! _sb_nft_port_allowed "$fam" "$tbl" "$chn" "$rproto" "$rp"; then
          missing_any=1
          break 2
        fi
      done
    done
    if [[ "$missing_any" -eq 0 ]]; then
      sb_ok "以上全部端口均已在当前 nftables 中放行，无需重复操作。"
      return 0
    fi
  fi

  local yn=""
  printf '  %s说明：以下仅为本套件运行必须的节点与订阅端口（不动 SSH 及现有规则）；如不放行，客户端可能连不上节点或无法拉取订阅。%s\n' "$DIM" "$R"
  read -r -p "是否一键放行以上必须端口? [y/N]: " yn || true
  yn="$(_sb_trim "$yn")"
  [[ "$yn" =~ ^[Yy]$ ]] || return 0

  local r rp rproto
  case "$fw_type" in
    ufw)
      for r in "${fw_rules[@]}"; do
        ufw allow "$r" >/dev/null 2>&1 || true
      done
      sb_ok "已通过 UFW 永久放行: ${fw_rules[*]}"
      ;;
    firewalld)
      for r in "${fw_rules[@]}"; do
        firewall-cmd --permanent --add-port="$r" >/dev/null 2>&1 || true
      done
      firewall-cmd --reload >/dev/null 2>&1 || true
      sb_ok "已通过 firewalld 永久放行: ${fw_rules[*]}"
      ;;
    iptables)
      for r in "${fw_rules[@]}"; do
        rp="${r%/*}"; rproto="${r#*/}"
        iptables -C INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null \
          || iptables -I INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null || true
        if command -v ip6tables >/dev/null 2>&1; then
          ip6tables -C INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null \
            || ip6tables -I INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null || true
        fi
      done
      if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
        sb_ok "已通过 iptables 放行并保存: ${fw_rules[*]}"
      else
        sb_ok "已通过 iptables 放行（当前运行态立即生效）: ${fw_rules[*]}"
        sb_info "提示：重启服务器后如需保留，请通过您的防火墙持久化工具保存规则。"
      fi
      ;;
    nftables)
      local added=() line fam tbl chn
      for r in "${fw_rules[@]}"; do
        rp="${r%/*}"; rproto="${r#*/}"
        for line in "${nft_chains[@]}"; do
          read -r fam tbl chn <<< "$line"
          if ! _sb_nft_port_allowed "$fam" "$tbl" "$chn" "$rproto" "$rp"; then
            if nft add rule "$fam" "$tbl" "$chn" "$rproto" dport "$rp" accept 2>/dev/null; then
              added+=("$r")
            fi
          fi
        done
      done
      if [[ ${#added[@]} -gt 0 ]]; then
        sb_ok "已在当前运行态 nftables 放行（立即生效，未改写 /etc/nftables.conf）: ${added[*]}"
        sb_info "提示：重启服务器后如需永久生效，请顺手将上述端口写入 /etc/nftables.conf。"
      else
        sb_warn "未新增 nftables 规则，请检查当前规则集权限或手动放行。"
      fi
      ;;
  esac
}

sb_gen_self_signed_cert() {
  local cn="${1:-www.bing.com}"
  sb_ensure_dirs
  local tmp_key tmp_crt
  tmp_key="$(mktemp "$SBOX_CERTS_DIR/.key.XXXXXX")"
  tmp_crt="$(mktemp "$SBOX_CERTS_DIR/.crt.XXXXXX")"
  openssl ecparam -genkey -name prime256v1 -out "$tmp_key" 2>/dev/null
  openssl req -new -x509 -days 3650 -key "$tmp_key" -out "$tmp_crt" -subj "/CN=${cn}" 2>/dev/null
  sb_atomic_write "$tmp_key" "$SBOX_CERTS_DIR/private.key" 600
  sb_atomic_write "$tmp_crt" "$SBOX_CERTS_DIR/cert.pem" 644
}

sb_gen_reality_keypair() {
  "$SING_BOX_BIN" generate reality-keypair
}

sb_service_badge() {
  local svc="$1"
  if systemctl is-active --quiet "$svc" 2>/dev/null; then
    printf '%s● 运行中%s' "$GREEN" "$R"
  elif systemctl list-unit-files "${svc}.service" 2>/dev/null | grep -q "^${svc}\.service"; then
    printf '%s○ 未运行%s' "$YELLOW" "$R"
  else
    printf '%s- 未安装%s' "$DIM" "$R"
  fi
}

sb_total_mem_mb() {
  awk '/MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 1024
}

sb_check_google_region() {
  local fam="$1" # -4 or -6
  local label="$2"
  local ip_var loc g204 term_geo
  ip_var="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
    curl "$fam" -fsSL --connect-timeout 5 --max-time 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
  if [[ -z "$ip_var" ]]; then
    printf '  %-6s : %s无可用公网连通性%s\n' "$label" "$DIM" "$R"
    return 0
  fi
  local cur_ip
  cur_ip="$(printf '%s\n' "$ip_var" | awk -F= '$1=="ip"{print $2}')"
  loc="$(printf '%s\n' "$ip_var" | awk -F= '$1=="loc"{print $2}')"
  g204="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
    curl "$fam" -s -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 8 https://www.google.com/generate_204 2>/dev/null || echo 000)"
  term_geo="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
    curl "$fam" -sIL --connect-timeout 5 --max-time 8 https://www.google.com 2>/dev/null | grep -iE '^location:|hkredirect' | head -n 1 || true)"
  local verdict="${GREEN}正常 (CF=${loc:-?}, Google=${g204})${R}"
  if echo "$term_geo" | grep -qiE 'google\.com\.hk|google\.cn|hkredirect'; then
    verdict="${YELLOW}疑似送中/跳转 HK (CF=${loc:-?}, Google=${g204})${R}"
  elif [[ "$g204" != "204" ]]; then
    verdict="${RED}异常 (CF=${loc:-?}, Google=${g204})${R}"
  fi
  printf '  %-6s : %s  →  %s\n' "$label" "${cur_ip:-?}" "$verdict"
}

sb_sub_dir_current() {
  local tok
  tok="$(sb_get '.subscription.token')"
  [[ -n "$tok" ]] || return 1
  printf '%s/%s' "$SBOX_SUB_PUBLIC_DIR" "$tok"
}
