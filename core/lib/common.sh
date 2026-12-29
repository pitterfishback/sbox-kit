#!/usr/bin/env bash
# sbox-kit core/lib/common.sh - 底层公共常量、JSON/排版/防呆工具与防火墙联动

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

# UTF-8 中英文混排显示宽度计算（剔除变体选择符与 ZWJ，修正 2 字节间隔符 · 的奇偶进位误差）
_sb_display_width() {
  local s="$1" clean chars bytes
  clean="${s//$'\xef\xb8\x8f'/}"
  clean="${clean//$'\xef\xb8\x8e'/}"
  clean="${clean//$'\xe2\x80\x8d'/}"
  clean="${clean//·/.}"
  chars=${#clean}
  bytes="$(LC_ALL=C printf '%s' "$clean" | wc -c)"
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

# 统一两列菜单行（主标题清晰，右侧普通说明自动暗灰弱化，含彩色码则保留原高亮）
sb_menu_row() {
  local key="$1" color="$2" title="$3" desc="${4:-}" col_w="${5:-12}"
  local disp_w sp
  disp_w="$(_sb_display_width "$title")"
  sp=$((col_w - disp_w)); [[ "$sp" -lt 2 ]] && sp=2
  if [[ -z "$desc" ]]; then
    printf '  %s[%s]%s %s\n' "$color" "$key" "$R" "$title"
  elif [[ "$desc" == *$'\033'* ]]; then
    printf '  %s[%s]%s %s%*s%s\n' "$color" "$key" "$R" "$title" "$sp" "" "$desc"
  else
    printf '  %s[%s]%s %s%*s%s%s%s\n' "$color" "$key" "$R" "$title" "$sp" "" "$DIM" "$desc" "$R"
  fi
}

sb_valid_port() {
  local p="${1:-}"
  [[ "$p" =~ ^[0-9]+$ && "$p" -ge 1 && "$p" -le 65535 ]]
}

# 严格按空格切分解析多选编号（1..max_n），拒绝无空格连写（如 12）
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
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || { sb_err "请使用 root 权限运行本工具。"; exit 1; }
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
  if [[ ! -L "$SBOX_ETC_DIR/sub" && ! -d "$SBOX_ETC_DIR/sub" ]]; then
    ln -s "$SBOX_SUB_PUBLIC_DIR" "$SBOX_ETC_DIR/sub"
  fi
}

sb_atomic_write() {
  local src="$1" dst="$2" mode="${3:-600}"
  mkdir -p "$(dirname "$dst")"
  chmod "$mode" "$src"
  mv -f "$src" "$dst"
}

# 通用 JSON 原子读写（核心与全部插件共用，彻底消除重复代码）
sb_json_get() {
  local file="$1" expr="$2" def="${3:-}"
  [[ -f "$file" ]] || { printf '%s' "$def"; return 0; }
  local val
  val="$("$JQ_BIN" -r "($expr) // empty" "$file" 2>/dev/null || true)"
  [[ -n "$val" ]] && printf '%s' "$val" || printf '%s' "$def"
}

sb_json_set() {
  local file="$1"
  shift
  [[ -f "$file" ]] || { sb_err "未找到 $file"; return 1; }
  local tmp
  tmp="$(mktemp "$(dirname "$file")/.json.XXXXXX")"
  if "$JQ_BIN" "$@" "$file" > "$tmp" && "$JQ_BIN" empty "$tmp" 2>/dev/null; then
    sb_atomic_write "$tmp" "$file" 600
  else
    rm -f "$tmp"
    sb_err "更新 $(basename "$file") 失败，已保持原配置不变。"
    return 1
  fi
}

sb_get() { sb_json_get "$SBOX_PROFILE" "$1" "${2:-}"; }
sb_set() { sb_json_set "$SBOX_PROFILE" "$@"; }

sb_download() {
  local url="$1" dst="$2" tmp
  tmp="$(mktemp "${dst}.dl.XXXXXX")"
  if curl -fsSL --retry 2 --connect-timeout 15 --max-time 180 -o "$tmp" "$url"; then
    if [[ ! -s "$tmp" ]]; then
      rm -f "$tmp"; sb_err "下载内容为空: $url"; return 1
    fi
    if head -c 64 "$tmp" 2>/dev/null | tr '[:upper:]' '[:lower:]' | grep -qE '<!doctype html|<html'; then
      rm -f "$tmp"; sb_err "上游返回了 HTML 错误页而非目标文件: $url"; return 1
    fi
    mv -f "$tmp" "$dst"
    return 0
  fi
  rm -f "$tmp"
  sb_err "下载失败: $url"
  return 1
}

sb_backup_and_swap() {
  local live="$1" new_bin="$2" base
  base="$(basename "$live")"
  mkdir -p "$SBOX_BAK_DIR"; chmod 700 "$SBOX_BAK_DIR"
  if [[ -f "$live" ]]; then
    ln -f "$live" "$SBOX_BAK_DIR/${base}.bak" 2>/dev/null || cp -a "$live" "$SBOX_BAK_DIR/${base}.bak"
  fi
  chmod 755 "$new_bin"
  mv -f "$new_bin" "$live"
}

sb_rollback_bin() {
  local live="$1" base bak
  base="$(basename "$live")"
  bak="$SBOX_BAK_DIR/${base}.bak"
  if [[ -f "$bak" ]]; then
    cp -f "$bak" "${live}.rb.$$"
    chmod 755 "${live}.rb.$$"
    mv -f "${live}.rb.$$" "$live"
    return 0
  fi
  return 1
}

sb_github_latest_tag() {
  local repo="$1" tag=""
  tag="$(curl -fsSLI --connect-timeout 10 --max-time 20 -o /dev/null -w '%{url_effective}' "https://github.com/${repo}/releases/latest" 2>/dev/null | sed -n 's#.*/tag/##p' || true)"
  if [[ -z "$tag" || "$tag" == *"/releases"* ]]; then
    tag="$(curl -fsSL --connect-timeout 10 --max-time 20 "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null | "$JQ_BIN" -r '.tag_name // empty' 2>/dev/null || true)"
  fi
  printf '%s' "$tag"
}

sb_validate_host() {
  local raw="${1:-}"
  [[ -n "$raw" && ${#raw} -le 253 && "$raw" =~ ^[A-Za-z0-9.:_-]+$ ]] || return 1
  [[ "$raw" != -* && "$raw" != .* && "$raw" != *. ]]
}

sb_detect_ip4() {
  local ip=""
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  if [[ -z "$ip" || "$ip" =~ ^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]; then
    ip="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl -4fsSL --connect-timeout 4 --max-time 6 https://api.ipify.org 2>/dev/null \
      || env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl -4fsSL --connect-timeout 4 --max-time 6 https://ifconfig.me/ip 2>/dev/null || true)"
  fi
  printf '%s' "${ip//[$'\r\n ']}"
}

sb_detect_ip6() {
  local ip=""
  ip="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  if [[ -z "$ip" || "$ip" =~ ^(fe80:|fc|fd) ]]; then
    ip="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl -6fsSL --connect-timeout 4 --max-time 6 https://api6.ipify.org 2>/dev/null || true)"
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

sb_rand_hex() { openssl rand -hex "${1:-8}"; }

sb_rand_port() {
  local exclude=" $* " p try=0
  while [[ $try -lt 60 ]]; do
    p=$(( (RANDOM % 40000) + 15000 ))
    if [[ "$exclude" != *" $p "* ]] && ! ss -tuln 2>/dev/null | grep -E "[:.]${p}[[:space:]]" >/dev/null; then
      echo "$p"; return 0
    fi
    try=$((try + 1))
  done
  echo $(( (RANDOM % 40000) + 15000 ))
}

sb_gen_self_signed_cert() {
  local cn="${1:-www.bing.com}" tmp_key tmp_crt
  sb_ensure_dirs
  tmp_key="$(mktemp "$SBOX_CERTS_DIR/.key.XXXXXX")"
  tmp_crt="$(mktemp "$SBOX_CERTS_DIR/.crt.XXXXXX")"
  openssl ecparam -genkey -name prime256v1 -out "$tmp_key" 2>/dev/null
  openssl req -new -x509 -days 3650 -key "$tmp_key" -out "$tmp_crt" -subj "/CN=${cn}" 2>/dev/null
  sb_atomic_write "$tmp_key" "$SBOX_CERTS_DIR/private.key" 600
  sb_atomic_write "$tmp_crt" "$SBOX_CERTS_DIR/cert.pem" 644
}

sb_gen_reality_keypair() { "$SING_BOX_BIN" generate reality-keypair; }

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

sb_total_mem_mb() { awk '/MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 1024; }

sb_sub_dir_current() {
  local tok
  tok="$(sb_get '.subscription.token')"
  [[ -n "$tok" ]] || return 1
  printf '%s/%s' "$SBOX_SUB_PUBLIC_DIR" "$tok"
}

# ==================== 防火墙检测、放行与旧端口安全回收 ====================
sb_firewall_type() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    echo "ufw"
  elif systemctl is-active --quiet firewalld 2>/dev/null && command -v firewall-cmd >/dev/null 2>&1; then
    echo "firewalld"
  elif systemctl is-active --quiet nftables 2>/dev/null || (command -v nft >/dev/null 2>&1 && [[ "$(nft list ruleset 2>/dev/null | wc -l)" -gt 5 ]]); then
    echo "nftables"
  elif command -v iptables >/dev/null 2>&1 && iptables -S INPUT 2>/dev/null | grep -qE -- '-P INPUT DROP|-j DROP|-j REJECT'; then
    echo "iptables"
  else
    echo "none"
  fi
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

# 收集当前必须对外放行的端口，每行输出 "port|proto|label"
_sb_collect_required_ports() {
  [[ -f "$SBOX_PROFILE" ]] || return 0
  local argo_on=0 p
  if [[ -f "$SBOX_PLUGINS_OFFICIAL/argo.sh" ]] && sb_plugin_is_enabled argo official && [[ -s "$SBOX_DATA_DIR/argo.json" ]]; then
    argo_on=1
  fi
  [[ "$(sb_get '.protocols.vless.enabled')" == "true" ]]  && printf '%s|tcp|VLESS\n'  "$(sb_get '.protocols.vless.port')"
  [[ "$(sb_get '.protocols.anytls.enabled')" == "true" ]] && printf '%s|tcp|AnyTLS\n' "$(sb_get '.protocols.anytls.port')"
  if [[ "$(sb_get '.protocols.vmess.enabled')" == "true" && "$argo_on" -eq 0 ]]; then
    printf '%s|tcp|VMess\n' "$(sb_get '.protocols.vmess.port')"
  fi
  [[ "$(sb_get '.protocols.hy2.enabled')" == "true" ]]    && printf '%s|udp|Hy2\n'    "$(sb_get '.protocols.hy2.port')"
  [[ "$(sb_get '.protocols.tuic5.enabled')" == "true" ]]  && printf '%s|udp|TUIC5\n'  "$(sb_get '.protocols.tuic5.port')"

  if [[ -f "$SBOX_PLUGINS_OFFICIAL/sub-httpd.sh" ]] && sb_plugin_is_enabled sub-httpd official && [[ -s "$SBOX_DATA_DIR/sub-httpd.json" ]]; then
    local sh_mode sh_port sh_tpid="" sh_active=0
    sh_mode="$(sb_json_get "$SBOX_DATA_DIR/sub-httpd.json" '.mode' 'daemon')"
    sh_port="$(sb_json_get "$SBOX_DATA_DIR/sub-httpd.json" '.port' '')"
    if [[ "$sh_mode" == "daemon" ]]; then
      sh_active=1
    elif [[ -f /run/sbox-sub-httpd-temp.pid ]]; then
      sh_tpid="$(cat /run/sbox-sub-httpd-temp.pid 2>/dev/null || true)"
      [[ -n "$sh_tpid" ]] && kill -0 "$sh_tpid" 2>/dev/null && sh_active=1
    fi
    if [[ "$sh_active" -eq 1 ]] && sb_valid_port "$sh_port"; then
      printf '%s|tcp|订阅直链\n' "$sh_port"
    fi
  fi

  if [[ -f "$SBOX_PLUGINS_OFFICIAL/caddy-sub.sh" ]] && sb_plugin_is_enabled caddy-sub official && [[ -s "$SBOX_DATA_DIR/caddy-sub.json" ]]; then
    if [[ "$(sb_json_get "$SBOX_DATA_DIR/caddy-sub.json" '.mode' '')" == "managed" ]]; then
      printf '80|tcp|Caddy-HTTP\n'
      printf '443|tcp|Caddy-HTTPS\n'
    fi
  fi
}

_sb_port_is_open() {
  local fw="$1" proto="$2" port="$3"
  case "$fw" in
    none) return 0 ;;
    ufw)
      ufw status 2>/dev/null | grep -E "^${port}(/${proto})?[[:space:]]+ALLOW" >/dev/null
      ;;
    firewalld)
      firewall-cmd --query-port="${port}/${proto}" >/dev/null 2>&1
      ;;
    iptables)
      iptables -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null
      ;;
    nftables)
      local line fam tbl chn had_chain=0
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        had_chain=1
        read -r fam tbl chn <<< "$line"
        _sb_nft_port_allowed "$fam" "$tbl" "$chn" "$proto" "$port" || return 1
      done < <(_sb_nft_drop_input_chains)
      [[ "$had_chain" -eq 1 ]] && return 0 || return 0
      ;;
  esac
}

_sb_port_is_listening() {
  local proto="$1" port="$2"
  if [[ "$proto" == "udp" ]]; then
    ss -uln 2>/dev/null | grep -E "[:.]${port}[[:space:]]" >/dev/null
  else
    ss -tln 2>/dev/null | grep -E "[:.]${port}[[:space:]]" >/dev/null
  fi
}

_sb_fw_record_port() {
  local proto="$1" port="$2" rec="$SBOX_DATA_DIR/fw-opened.txt"
  sb_valid_port "$port" || return 0
  [[ -d "$SBOX_DATA_DIR" ]] || return 0
  if ! grep -qxF "${port}|${proto}" "$rec" 2>/dev/null; then
    printf '%s|%s\n' "$port" "$proto" >> "$rec"
    chmod 600 "$rec" 2>/dev/null || true
  fi
}

_sb_fw_unrecord_port() {
  local proto="$1" port="$2" rec="$SBOX_DATA_DIR/fw-opened.txt" tmp
  [[ -f "$rec" ]] || return 0
  tmp="$(mktemp "$SBOX_DATA_DIR/.fwrec.XXXXXX")"
  grep -vxF "${port}|${proto}" "$rec" > "$tmp" || true
  sb_atomic_write "$tmp" "$rec" 600
}

# 生成独立 sbox-fw.service，在重启或 nftables 重载后自动补回本套件运行态规则（绝不改写 /etc/nftables.conf）
_sb_nft_sync_persist_service() {
  local rec="$SBOX_DATA_DIR/fw-opened.txt" helper="$SBOX_DATA_DIR/fw-restore.sh" unit="${SBOX_SYSTEMD_DIR}/sbox-fw.service"
  if [[ ! -s "$rec" ]]; then
    systemctl disable --now sbox-fw.service 2>/dev/null || true
    rm -f "$unit" "$helper"
    systemctl daemon-reload 2>/dev/null || true
    return 0
  fi
  local tmp_h tmp_u
  tmp_h="$(mktemp "$SBOX_DATA_DIR/.fw-restore.XXXXXX")"
  cat > "$tmp_h" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REC="${rec}"
[[ -s "\$REC" ]] || exit 0
command -v nft >/dev/null 2>&1 || exit 0
chains="\$(nft list ruleset 2>/dev/null | awk '
  /^table / { fam=\$2; tbl=\$3; gsub(/\{$/, "", tbl) }
  /^[[:space:]]*chain / { chn=\$2; gsub(/\{$/, "", chn) }
  /hook input/ && /policy drop/ { if (fam && tbl && chn) print fam, tbl, chn }
')"
[[ -n "\$chains" ]] || exit 0
while IFS='|' read -r port proto; do
  [[ "\$port" =~ ^[0-9]+$ && ( "\$proto" == "tcp" || "\$proto" == "udp" ) ]] || continue
  while IFS= read -r line; do
    [[ -n "\$line" ]] || continue
    read -r fam tbl chn <<< "\$line"
    if ! nft list chain "\$fam" "\$tbl" "\$chn" 2>/dev/null | grep -E "\${proto}[[:space:]]+dport[[:space:]]+(\{[^}]*\b\${port}\b|\${port}\b).*accept" >/dev/null; then
      nft add rule "\$fam" "\$tbl" "\$chn" "\$proto" dport "\$port" accept comment '"sbox-kit"' 2>/dev/null \
        || nft add rule "\$fam" "\$tbl" "\$chn" "\$proto" dport "\$port" accept 2>/dev/null || true
    fi
  done <<< "\$chains"
done < "\$REC"
EOF
  sb_atomic_write "$tmp_h" "$helper" 700
  tmp_u="$(mktemp /tmp/.sbox-fw-unit.XXXXXX)"
  cat > "$tmp_u" <<EOF
[Unit]
Description=Restore sbox-kit nftables runtime rules
After=nftables.service
Wants=nftables.service
PartOf=nftables.service

[Service]
Type=oneshot
ExecStart=/bin/bash ${helper}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
  sb_atomic_write "$tmp_u" "$unit" 644
  systemctl daemon-reload 2>/dev/null || true
  systemctl enable sbox-fw.service >/dev/null 2>&1 || true
}

# 收集卸载时需检查清理的本套件端口（去重输出 "port|proto"）
sb_collect_kit_firewall_ports() {
  local seen=" " line p proto lbl
  _add_kit_fp() {
    local fp="$1" fproto="$2"
    sb_valid_port "$fp" || return 0
    [[ "$fproto" == "tcp" || "$fproto" == "udp" ]] || return 0
    if [[ "$seen" != *" ${fp}|${fproto} "* ]]; then
      seen="${seen}${fp}|${fproto} "
      printf '%s|%s\n' "$fp" "$fproto"
    fi
  }
  while IFS='|' read -r p proto lbl; do
    [[ -n "$p" ]] && _add_kit_fp "$p" "$proto"
  done < <(_sb_collect_required_ports)
  if [[ -s "$SBOX_DATA_DIR/sub-httpd.json" ]]; then
    p="$(sb_json_get "$SBOX_DATA_DIR/sub-httpd.json" '.port' '')"
    [[ -n "$p" ]] && _add_kit_fp "$p" "tcp"
  fi
  if [[ -f "$SBOX_DATA_DIR/fw-opened.txt" ]]; then
    while IFS='|' read -r p proto; do
      [[ -n "$p" && -n "$proto" ]] && _add_kit_fp "$p" "$proto"
    done < "$SBOX_DATA_DIR/fw-opened.txt"
  fi
  unset -f _add_kit_fp
}

_sb_nft_in_persist_conf() {
  local proto="$1" port="$2" conf="/etc/nftables.conf"
  [[ -r "$conf" ]] || return 1
  grep -vE '^[[:space:]]*#' "$conf" \
    | grep -E "${proto}[[:space:]]+dport[[:space:]]+(\{[^}]*\b${port}\b|${port}\b)" >/dev/null
}

# 删除单条防火墙端口规则（返回 0=已删除，2=需手动清理，1=未删除）
_sb_fw_delete_port() {
  local fw="$1" proto="$2" port="$3" defer_reload="${4:-0}"
  case "$fw" in
    ufw)
      ufw delete allow "${port}/${proto}" >/dev/null 2>&1
      ;;
    firewalld)
      firewall-cmd --permanent --remove-port="${port}/${proto}" >/dev/null 2>&1 || return 1
      [[ "$defer_reload" == "1" ]] || firewall-cmd --reload >/dev/null 2>&1 || true
      return 0
      ;;
    iptables)
      local n=0 removed=0
      while [[ $n -lt 10 ]] && iptables -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; do
        iptables -D INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null && removed=1 || break
        n=$((n + 1))
      done
      if command -v ip6tables >/dev/null 2>&1; then
        n=0
        while [[ $n -lt 10 ]] && ip6tables -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; do
          ip6tables -D INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null && removed=1 || break
          n=$((n + 1))
        done
      fi
      [[ "$defer_reload" == "1" ]] || { command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true; }
      [[ "$removed" -eq 1 ]] && return 0 || return 1
      ;;
    nftables)
      local line fam tbl chn handles h closed=0 chain_closed=0 has_untagged_persist=0
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        read -r fam tbl chn <<< "$line"
        chain_closed=0
        # 优先精确删除带 sbox-kit 标记的运行态规则
        handles="$(nft -a list chain "$fam" "$tbl" "$chn" 2>/dev/null \
          | awk -v pr="$proto" -v pt="$port" '$1==pr && $2=="dport" && $3==pt && $4=="accept" && index($0, "comment \"sbox-kit\"")>0 {for(i=1;i<=NF;i++) if($i=="handle") print $(i+1)}' || true)"
        for h in $handles; do
          [[ "$h" =~ ^[0-9]+$ ]] || continue
          nft delete rule "$fam" "$tbl" "$chn" handle "$h" 2>/dev/null && { closed=1; chain_closed=1; }
        done
        if [[ "$chain_closed" -eq 0 ]]; then
          if _sb_nft_in_persist_conf "$proto" "$port"; then
            has_untagged_persist=1
          else
            handles="$(nft -a list chain "$fam" "$tbl" "$chn" 2>/dev/null \
              | awk -v pr="$proto" -v pt="$port" '$1==pr && $2=="dport" && $3==pt && $4=="accept" {for(i=1;i<=NF;i++) if($i=="handle") print $(i+1)}' || true)"
            for h in $handles; do
              [[ "$h" =~ ^[0-9]+$ ]] || continue
              nft delete rule "$fam" "$tbl" "$chn" handle "$h" 2>/dev/null && { closed=1; chain_closed=1; }
            done
          fi
        fi
      done < <(_sb_nft_drop_input_chains)
      [[ "$closed" -eq 1 ]] && return 0
      [[ "$has_untagged_persist" -eq 1 ]] && return 2
      return 2
      ;;
    *) return 1 ;;
  esac
}

# 输出本机防火墙中尚未放行的必须端口（每行 "port/proto(label)"）
sb_firewall_blocked_ports() {
  local fw line p proto lbl
  fw="$(sb_firewall_type)"
  [[ "$fw" != "none" ]] || return 0
  while IFS='|' read -r p proto lbl; do
    [[ -n "$p" ]] || continue
    if ! _sb_port_is_open "$fw" "$proto" "$p"; then
      printf '%s/%s(%s)\n' "$p" "$proto" "$lbl"
    fi
  done < <(_sb_collect_required_ports)
}

sb_firewall_hint() {
  local allow_prompt="${1:-0}"
  [[ -f "$SBOX_PROFILE" ]] || return 0

  local is_nat fw tcp_list=() udp_list=() fw_rules=() line p proto lbl
  is_nat="$(sb_get '.host.is_nat' 'false')"
  fw="$(sb_firewall_type)"

  while IFS='|' read -r p proto lbl; do
    [[ -n "$p" ]] || continue
    if [[ "$proto" == "tcp" ]]; then
      tcp_list+=("${p}(${lbl})")
    else
      udp_list+=("${p}(${lbl})")
    fi
    fw_rules+=("${p}/${proto}")
  done < <(_sb_collect_required_ports)

  local vmess_local=0 vmess_port=""
  if [[ "$(sb_get '.protocols.vmess.enabled')" == "true" && -f "$SBOX_PLUGINS_OFFICIAL/argo.sh" ]] \
     && sb_plugin_is_enabled argo official && [[ -s "$SBOX_DATA_DIR/argo.json" ]]; then
    vmess_local=1
    vmess_port="$(sb_get '.protocols.vmess.port')"
  fi
  [[ ${#fw_rules[@]} -gt 0 || "$vmess_local" -eq 1 ]] || return 0

  echo ""
  if [[ "$fw" != "none" ]]; then
    printf '%s!%s 端口放行提示（检测到本机已开启 %s 防火墙）：\n' "$YELLOW" "$R" "$fw"
  else
    printf '%s●%s 端口放行提示（本机未检测到拦截型防火墙；如使用云商安全组请在网页放行）：\n' "$CYAN" "$R"
  fi
  [[ "$is_nat" == "true" ]] && printf '  说明：当前为 NAT 小鸡模式，请在商家端口转发面板映射下列内网端口。\n'
  if [[ ${#tcp_list[@]} -gt 0 ]]; then
    local joined="${tcp_list[0]}" i
    for ((i = 1; i < ${#tcp_list[@]}; i++)); do joined="${joined}, ${tcp_list[$i]}"; done
    printf '    TCP 端口 : %s\n' "$joined"
  fi
  if [[ ${#udp_list[@]} -gt 0 ]]; then
    local joined="${udp_list[0]}" i
    for ((i = 1; i < ${#udp_list[@]}; i++)); do joined="${joined}, ${udp_list[$i]}"; done
    printf '    UDP 端口 : %s\n' "$joined"
  fi
  [[ "$vmess_local" -eq 1 ]] && printf '    备注     : VMess (127.0.0.1:%s) 仅本机供 Argo 使用，无需对外开放。\n' "$vmess_port"

  [[ "$allow_prompt" == "1" && ${#fw_rules[@]} -gt 0 && "$fw" != "none" ]] || return 0

  local blocked=()
  while IFS= read -r line; do [[ -n "$line" ]] && blocked+=("$line"); done < <(sb_firewall_blocked_ports)
  if [[ ${#blocked[@]} -eq 0 ]]; then
    sb_ok "以上必须端口均已在 ${fw} 中放行，无需重复操作。"
    return 0
  fi

  [[ -t 0 ]] || return 0
  printf '  %s说明：以下仅为本套件运行必须的节点与订阅端口（不动 SSH 及现有规则）；如不放行，客户端可能连不上节点或无法拉取订阅。%s\n' "$DIM" "$R"
  local yn=""
  read -r -p "是否一键放行以上未放行的必须端口 (${#blocked[@]} 个)? [y/N，回车跳过]: " yn || true
  if [[ ! "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
    sb_warn "未自动放行以上端口（已按选择跳过）；请确认已手动放行，否则节点与订阅可能无法连接！"
    return 0
  fi

  local r rp rproto
  case "$fw" in
    ufw)
      local added=()
      for r in "${fw_rules[@]}"; do
        rp="${r%/*}"; rproto="${r#*/}"
        if ! _sb_port_is_open "$fw" "$rproto" "$rp"; then
          ufw allow "$r" >/dev/null 2>&1 && { added+=("$r"); _sb_fw_record_port "$rproto" "$rp"; }
        fi
      done
      [[ ${#added[@]} -gt 0 ]] && sb_ok "已通过 UFW 永久放行: ${added[*]}"
      ;;
    firewalld)
      local added=()
      for r in "${fw_rules[@]}"; do
        rp="${r%/*}"; rproto="${r#*/}"
        if ! _sb_port_is_open "$fw" "$rproto" "$rp"; then
          firewall-cmd --permanent --add-port="$r" >/dev/null 2>&1 && { added+=("$r"); _sb_fw_record_port "$rproto" "$rp"; }
        fi
      done
      [[ ${#added[@]} -gt 0 ]] && { firewall-cmd --reload >/dev/null 2>&1 || true; sb_ok "已通过 firewalld 永久放行: ${added[*]}"; }
      ;;
    iptables)
      local added=() ok_add
      for r in "${fw_rules[@]}"; do
        rp="${r%/*}"; rproto="${r#*/}"
        ok_add=0
        if ! iptables -C INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null; then
          iptables -I INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null && ok_add=1
        fi
        if command -v ip6tables >/dev/null 2>&1 && ! ip6tables -C INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null; then
          ip6tables -I INPUT -p "$rproto" --dport "$rp" -j ACCEPT 2>/dev/null && ok_add=1
        fi
        [[ "$ok_add" -eq 1 ]] && { added+=("$r"); _sb_fw_record_port "$rproto" "$rp"; }
      done
      [[ ${#added[@]} -gt 0 ]] && { command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true; sb_ok "已通过 iptables 放行: ${added[*]}"; }
      ;;
    nftables)
      local added=() fam tbl chn
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        read -r fam tbl chn <<< "$line"
        for r in "${fw_rules[@]}"; do
          rp="${r%/*}"; rproto="${r#*/}"
          if ! _sb_nft_port_allowed "$fam" "$tbl" "$chn" "$rproto" "$rp"; then
            if nft add rule "$fam" "$tbl" "$chn" "$rproto" dport "$rp" accept comment '"sbox-kit"' 2>/dev/null \
               || nft add rule "$fam" "$tbl" "$chn" "$rproto" dport "$rp" accept 2>/dev/null; then
              added+=("$r")
              _sb_fw_record_port "$rproto" "$rp"
            fi
          fi
        done
      done < <(_sb_nft_drop_input_chains)
      if [[ ${#added[@]} -gt 0 ]]; then
        _sb_nft_sync_persist_service || true
        sb_ok "已在 nftables 放行并开启重启自动恢复（未改动 /etc/nftables.conf，卸载自动清除）: ${added[*]}"
      else
        sb_warn "未检测到可写入的 nftables drop 链，请手动检查规则。"
      fi
      ;;
  esac
}

# 安全回收已关闭/更换的旧端口（严禁触碰 22/80/443 或其他程序占用端口）
sb_firewall_close_port() {
  local proto="$1" port="$2" fw rc=0
  sb_valid_port "$port" || return 0
  case "$port" in 22|80|443) return 0 ;; esac
  fw="$(sb_firewall_type)"
  [[ "$fw" != "none" ]] || return 0
  if _sb_port_is_listening "$proto" "$port"; then
    sb_info "旧端口 ${port}/${proto} 当前仍有其他程序监听，已保留防火墙规则。"
    return 0
  fi
  if ! _sb_port_is_open "$fw" "$proto" "$port"; then
    return 0
  fi
  [[ -t 0 ]] || return 0
  local yn=""
  read -r -p "旧端口 ${port}/${proto} 已释放，是否顺手在 ${fw} 中关闭它? [y/N]: " yn || return 0
  if [[ ! "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
    sb_info "已保留旧端口 ${port}/${proto} 的防火墙规则。"
    return 0
  fi
  _sb_fw_delete_port "$fw" "$proto" "$port" 0 || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    _sb_fw_unrecord_port "$proto" "$port"
    [[ "$fw" == "nftables" ]] && (_sb_nft_sync_persist_service || true)
    sb_ok "已从 ${fw} 关闭 ${port}/${proto}"
  elif [[ "$rc" -eq 2 ]]; then
    sb_info "旧端口 ${port}/${proto} 位于手写集合或 /etc/nftables.conf 中，为保安全未自动删改，请按需手动清理。"
  fi
}

# 彻底卸载时批量安全清理本套件放行的端口（死守 22/80/443 与其他程序占用端口）
sb_firewall_close_ports_batch() {
  local fw item p proto candidates=() kept_busy=() disp_list=()
  fw="$(sb_firewall_type)"
  [[ "$fw" != "none" && $# -gt 0 ]] || return 0
  for item in "$@"; do
    IFS='|' read -r p proto <<< "$item"
    sb_valid_port "$p" || continue
    case "$p" in 22|80|443) continue ;; esac
    if _sb_port_is_listening "$proto" "$p"; then
      kept_busy+=("${p}/${proto}")
      continue
    fi
    if _sb_port_is_open "$fw" "$proto" "$p"; then
      candidates+=("${p}|${proto}")
      disp_list+=("${p}/${proto}")
    fi
  done
  if [[ ${#kept_busy[@]} -gt 0 ]]; then
    sb_info "以下端口仍有其他程序监听，已安全保留防火墙规则: ${kept_busy[*]}"
  fi
  [[ ${#candidates[@]} -gt 0 ]] || return 0
  echo ""
  local note=""
  [[ "$fw" == "nftables" ]] && note="，仅清理运行态规则，绝不改写 /etc/nftables.conf"
  sb_info "检测到以下本套件端口仍在 ${fw} 中放行（已排除 22/80/443 及其他程序占用端口${note}）："
  printf '    %s\n' "${disp_list[*]}"
  [[ -t 0 ]] || { sb_info "非交互模式未自动清理防火墙，请按需回收: ${disp_list[*]}"; return 0; }
  local yn=""
  read -r -p "是否同步清理以上 ${#candidates[@]} 个端口的防火墙放行规则? [y/N]: " yn || return 0
  if [[ ! "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
    sb_info "已按选择保留以上端口规则；如需清理请手动回收: ${disp_list[*]}"
    return 0
  fi
  local closed=() manual=() rc
  for item in "${candidates[@]}"; do
    IFS='|' read -r p proto <<< "$item"
    rc=0
    _sb_fw_delete_port "$fw" "$proto" "$p" 1 || rc=$?
    if [[ "$rc" -eq 0 ]]; then
      closed+=("${p}/${proto}")
    else
      manual+=("${p}/${proto}")
    fi
  done
  if [[ ${#closed[@]} -gt 0 ]]; then
    [[ "$fw" == "firewalld" ]] && { firewall-cmd --reload >/dev/null 2>&1 || true; }
    [[ "$fw" == "iptables" ]] && { command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true; }
    sb_ok "已从 ${fw} 清理端口: ${closed[*]}"
  fi
  if [[ ${#manual[@]} -gt 0 ]]; then
    sb_info "以下端口位于手写集合或 /etc/nftables.conf 中，为保安全未自动删改，请按需手动清理: ${manual[*]}"
  fi
}

# 轻量本机 IP 综合体检（公网 IP + 国家 + Google 送中 + ChatGPT/AI 可达性）
sb_check_host_ip() {
  local fam="$1" label="$2"
  local curl_clean=(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY curl "$fam")
  local tr cur_ip loc g204 term_geo ai_code
  tr="$("${curl_clean[@]}" -fsSL --connect-timeout 4 --max-time 6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
  if [[ -z "$tr" ]]; then
    printf '  %-6s : %s无可用公网连通性%s\n' "$label" "$DIM" "$R"
    return 0
  fi
  cur_ip="$(printf '%s\n' "$tr" | awk -F= '$1=="ip"{print $2}')"
  loc="$(printf '%s\n' "$tr" | awk -F= '$1=="loc"{print $2}')"
  g204="$("${curl_clean[@]}" -s -o /dev/null -w '%{http_code}' --connect-timeout 4 --max-time 6 https://www.google.com/generate_204 2>/dev/null || echo 000)"
  term_geo="$("${curl_clean[@]}" -sIL --connect-timeout 4 --max-time 6 https://www.google.com 2>/dev/null | grep -iE '^location:|hkredirect' | head -n 1 || true)"
  ai_code="$("${curl_clean[@]}" -s -o /dev/null -w '%{http_code}' --connect-timeout 4 --max-time 6 https://api.openai.com/v1/models 2>/dev/null || echo 000)"

  local g_txt="${GREEN}正常${R}"
  if echo "$term_geo" | grep -qiE 'google\.com\.hk|google\.cn|hkredirect'; then
    g_txt="${YELLOW}疑似送中(HK)${R}"
  elif [[ "$g204" != "204" ]]; then
    g_txt="${RED}异常(${g204})${R}"
  fi
  local ai_txt="${DIM}受限(${ai_code})${R}"
  [[ "$ai_code" == "401" || "$ai_code" == "200" ]] && ai_txt="${GREEN}可直连${R}"

  printf '  %-6s : %s (%s)  ·  Google: %s  ·  OpenAI: %s\n' "$label" "${cur_ip:-?}" "${loc:-?}" "$g_txt" "$ai_txt"
}
