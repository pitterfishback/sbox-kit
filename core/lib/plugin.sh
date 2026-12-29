#!/usr/bin/env bash
# sbox-kit core/lib/plugin.sh - 统一插件加载器、单层直达界面底座与两列数字插件管理

_SBOX_OFFICIAL_CATALOG=(
  "sub-httpd:订阅直链:无域名时提供整份订阅链接与二维码（常驻或 5 分钟临时）"
  "argo:Argo 隧道:提供 443 加密节点与优选 IP，自动将 VMess 收口仅本机使用"
  "vwarp:赛风/WARP:启动多国免费赛风或 WARP 本地代理端口（127.0.0.1:40000）"
  "route-preset:快捷分流:一键勾选 AI / 流媒体 / 谷歌分流 / 禁 BT / 自定义域名分流"
  "bbr-tune:BBR 加速:独立 sysctl 文件开启 BBR + FQ / FQ_CODEL，卸载无痕还原"
  "caddy-sub:域名托管:Caddy 自动 HTTPS 订阅托管，若 80/443 已占则仅给配置片段"
)

_SBOX_CUR_PL_KIND=""
_SBOX_CUR_PL_ID=""
_SBOX_CUR_PL_FILE=""

_sb_plugin_reset() {
  PLUGIN_API=""; PLUGIN_ID=""; PLUGIN_REG_ID=""; PLUGIN_NAME=""; PLUGIN_DESC=""; PLUGIN_KEY=""
  unset -f plugin_install plugin_uninstall plugin_enable plugin_disable \
           plugin_patch_config plugin_patch_sub plugin_menu plugin_upgrade plugin_status 2>/dev/null || true
}

_sb_plugin_load() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  _sb_plugin_reset
  # shellcheck disable=SC1090
  source "$file"
  PLUGIN_REG_ID="$(basename "$file" .sh)"
  [[ -n "$PLUGIN_ID" ]] || PLUGIN_ID="$PLUGIN_REG_ID"
  [[ -n "$PLUGIN_NAME" ]] || PLUGIN_NAME="$PLUGIN_ID"
  return 0
}

sb_plugin_is_enabled() {
  local pid="$1" kind="$2"
  if [[ "$kind" == "official" ]]; then
    "$JQ_BIN" -e --arg id "$pid" '(.plugins.enabled // []) | index($id) != null' "$SBOX_PROFILE" >/dev/null 2>&1
  else
    ! "$JQ_BIN" -e --arg id "$pid" '(.plugins.disabled // []) | index($id) != null' "$SBOX_PROFILE" >/dev/null 2>&1
  fi
}

sb_plugins_list_enabled() {
  local f pid
  shopt -s nullglob
  for f in "$SBOX_PLUGINS_OFFICIAL"/*.sh; do
    pid="$(basename "$f" .sh)"
    sb_plugin_is_enabled "$pid" official && printf '%s\n' "$f"
  done
  for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do
    pid="$(basename "$f" .sh)"
    sb_plugin_is_enabled "$pid" custom && printf '%s\n' "$f"
  done
  shopt -u nullglob
}

sb_plugin_find_by_id() {
  local id="$1"
  [[ -f "$SBOX_PLUGINS_OFFICIAL/${id}.sh" ]] && { printf '%s' "$SBOX_PLUGINS_OFFICIAL/${id}.sh"; return 0; }
  [[ -f "$SBOX_PLUGINS_CUSTOM/${id}.sh" ]]   && { printf '%s' "$SBOX_PLUGINS_CUSTOM/${id}.sh"; return 0; }
  return 1
}

sb_plugins_patch_config() {
  local cfg_file="$1"
  (
    local f
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      _sb_plugin_load "$f"
      if declare -F plugin_patch_config >/dev/null 2>&1; then plugin_patch_config "$cfg_file"; fi
    done < <(sb_plugins_list_enabled)
  )
}

sb_plugins_patch_sub() {
  local work_dir="$1"
  (
    local f
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      _sb_plugin_load "$f"
      if declare -F plugin_patch_sub >/dev/null 2>&1; then plugin_patch_sub "$work_dir"; fi
    done < <(sb_plugins_list_enabled)
  )
}

sb_plugins_run_upgrades() {
  (
    local f found=0
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      _sb_plugin_load "$f"
      if declare -F plugin_upgrade >/dev/null 2>&1; then
        found=1
        echo ""
        sb_info "检查插件 [${PLUGIN_NAME}] 内核更新..."
        plugin_upgrade || sb_warn "插件 [${PLUGIN_NAME}] 更新步骤未完成"
      fi
    done < <(sb_plugins_list_enabled)
    [[ "$found" -eq 1 ]] || sb_info "当前已启插件均无独立外部内核需要升级。"
  )
}

# 收集主面板隐式盲敲快捷键：输出 "KEY|ID|NAME|FILE"
sb_plugins_menu_entries() {
  (
    local f used_keys=" " key
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      _sb_plugin_load "$f"
      if declare -F plugin_menu >/dev/null 2>&1; then
        key="$(printf '%s' "$PLUGIN_KEY" | tr '[:upper:]' '[:lower:]')"
        if [[ "$key" =~ ^[a-z]{1,2}$ && "$used_keys" != *" $key "* ]]; then
          used_keys="${used_keys}${key} "
          printf '%s|%s|%s|%s\n' "$key" "$PLUGIN_REG_ID" "$PLUGIN_NAME" "$f"
        fi
      fi
    done < <(sb_plugins_list_enabled)
  )
}

# ==================== 单层直达插件公共头尾（所有插件共用） ====================
sb_plugin_header() {
  local extra_line="${1:-}" st_badge kind_lbl key_tip title_w pad
  [[ "$_SBOX_CUR_PL_KIND" == "official" ]] && kind_lbl="推荐插件" || kind_lbl="自定义插件"
  sb_plugin_is_enabled "$_SBOX_CUR_PL_ID" "$_SBOX_CUR_PL_KIND" \
    && st_badge="${GREEN}已启用${R}" || st_badge="${YELLOW}已停用${R}"
  [[ -n "${PLUGIN_KEY:-}" ]] && key_tip="主面板盲敲 [${PLUGIN_KEY}]  |  " || key_tip=""
  title_w="$(_sb_display_width "$PLUGIN_NAME")"
  pad=$(( (56 - title_w) / 2 )); [[ "$pad" -lt 2 ]] && pad=2

  echo ""
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '%*s%s%s%s\n' "$pad" "" "$BOLD" "$PLUGIN_NAME" "$R"
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '  %s类型 : %s · %s%s\n' "$DIM" "$kind_lbl" "$R$st_badge" "$R"
  printf '  %s说明 : %s%s\n' "$DIM" "${PLUGIN_DESC:-用户自定义插件}" "$R"
  printf '  %s位置 : %s%s%s\n' "$DIM" "$key_tip" "$_SBOX_CUR_PL_FILE" "$R"
  [[ -n "$extra_line" ]] && printf '  %s\n' "$extra_line"
  printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
}

sb_plugin_footer_render() {
  local no_sep="${1:-0}" st_txt
  sb_plugin_is_enabled "$_SBOX_CUR_PL_ID" "$_SBOX_CUR_PL_KIND" && st_txt="当前已启用，点此停用" || st_txt="当前已停用，点此启用"
  [[ "$no_sep" != "1" ]] && printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
  [[ "$_SBOX_CUR_PL_KIND" == "custom" ]] && sb_menu_row "6" "$CYAN" "编辑源码" "用编辑器修改此插件脚本" 12
  sb_menu_row "7" "$CYAN" "启用/停用" "$st_txt" 12
  sb_menu_row "9" "$RED"  "卸载插件"  "卸载并清理该插件文件与服务" 12
  sb_menu_row "0" "$CYAN" "返回"      "" 12
}

# 处理公共底栏动作：返回 0 表示已处理继续留在页面；返回 99 表示已卸载应退出页面；返回 1 表示非底栏按键
sb_plugin_footer_handle() {
  local sel="$1"
  case "$sel" in
    6)
      [[ "$_SBOX_CUR_PL_KIND" == "custom" ]] || return 1
      local ed="${EDITOR:-$(command -v nano 2>/dev/null || command -v vi 2>/dev/null || true)}"
      if [[ -n "$ed" ]]; then
        "$ed" "$_SBOX_CUR_PL_FILE" || true
        _sb_validate_plugin_file "$_SBOX_CUR_PL_FILE" && (sb_sync_all || true)
      else
        sb_warn "未找到 nano/vi，文件位于: $_SBOX_CUR_PL_FILE"
      fi
      return 0
      ;;
    7)
      sb_plugin_toggle "$_SBOX_CUR_PL_ID" "$_SBOX_CUR_PL_KIND" && (sb_sync_all || true)
      # 重新加载当前插件，防止 toggle 中 _sb_plugin_reset 清掉上下文
      _sb_plugin_load "$_SBOX_CUR_PL_FILE"
      return 0
      ;;
    9)
      local yn=""
      read -r -p "确认彻底卸载插件 [${PLUGIN_NAME}]? [y/N]: " yn || return 0
      [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || return 0
      if [[ "$_SBOX_CUR_PL_KIND" == "official" ]]; then
        sb_plugin_uninstall_official "$_SBOX_CUR_PL_ID" || true
      else
        declare -F plugin_uninstall >/dev/null 2>&1 && (plugin_uninstall || true)
        rm -f "$_SBOX_CUR_PL_FILE"
        sb_set --arg id "$_SBOX_CUR_PL_ID" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
        sb_ok "已卸载自定义插件: $_SBOX_CUR_PL_ID"
      fi
      sb_sync_all || true
      return 99
      ;;
    *) return 1 ;;
  esac
}

# 一步直达插件整合页（交互型直接进 plugin_menu，后台型自动展示统一启停/编辑/卸载页）
sb_plugin_run_menu_by_file() {
  local file="$1"
  shift || true
  [[ -f "$file" ]] || { sb_err "插件不存在: $file"; return 1; }
  local kind="custom"
  [[ "$file" == "$SBOX_PLUGINS_OFFICIAL/"* ]] && kind="official"
  _SBOX_CUR_PL_KIND="$kind"
  _SBOX_CUR_PL_ID="$(basename "$file" .sh)"
  _SBOX_CUR_PL_FILE="$file"

  _sb_plugin_load "$file"
  if declare -F plugin_menu >/dev/null 2>&1; then
    plugin_menu "$@" || true
  else
    while true; do
      sb_plugin_header "运行形态 : 后台自动生效（无额外功能参数）"
      sb_plugin_footer_render 1
      local sel="" rc=0
      read -r -p "请选择 [回车返回]: " sel || break
      sel="$(_sb_trim "$sel")"
      [[ -z "$sel" || "$sel" == "0" ]] && break
      sb_plugin_footer_handle "$sel" || rc=$?
      [[ "$rc" -eq 99 ]] && break
      [[ "$rc" -eq 1 ]] && sb_warn "无效输入: $sel"
    done
  fi
  _sb_plugin_reset
  _SBOX_CUR_PL_KIND=""; _SBOX_CUR_PL_ID=""; _SBOX_CUR_PL_FILE=""
}

sb_plugin_install_official() {
  local id="$1"
  local dst="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
  sb_ensure_dirs
  if [[ -f "$SBOX_OFFICIAL_SRC/${id}.sh" ]]; then
    cp -f "$SBOX_OFFICIAL_SRC/${id}.sh" "$dst"
  else
    sb_download "${SBOX_REPO_RAW}/official-plugins/${id}.sh" "$dst" || return 1
  fi
  chmod 700 "$dst"
  sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) + [$id] | unique)'
  _sb_plugin_load "$dst"
  if declare -F plugin_install >/dev/null 2>&1; then
    if ! plugin_install; then
      _sb_plugin_reset
      sb_warn "插件 [${id}] 初始化未完成，可在插件管理中继续配置。"
      return 1
    fi
  fi
  _sb_plugin_reset
  sb_ok "已安装并启用推荐插件: $id"
}

sb_plugin_uninstall_official() {
  local id="$1" force="${2:-0}"
  local dst="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
  if [[ -f "$dst" ]]; then
    _sb_plugin_load "$dst"
    declare -F plugin_uninstall >/dev/null 2>&1 && (plugin_uninstall "$force" || true)
    _sb_plugin_reset
    rm -f "$dst"
  fi
  sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) - [$id])'
  sb_ok "已卸载推荐插件: $id"
}

sb_plugin_toggle() {
  local id="$1" kind="$2" pf="" action=""
  if [[ "$kind" == "official" ]]; then
    pf="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
    if sb_plugin_is_enabled "$id" official; then
      sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) - [$id])'
      action="disable"; sb_ok "已停用推荐插件: $id"
    else
      sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) + [$id] | unique)'
      action="enable"; sb_ok "已启用推荐插件: $id"
    fi
  else
    pf="$SBOX_PLUGINS_CUSTOM/${id}.sh"
    if sb_plugin_is_enabled "$id" custom; then
      sb_set --arg id "$id" '.plugins.disabled = ((.plugins.disabled // []) + [$id] | unique)'
      action="disable"; sb_ok "已停用自定义插件: $id"
    else
      sb_set --arg id "$id" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
      action="enable"; sb_ok "已启用自定义插件: $id"
    fi
  fi
  if [[ -f "$pf" ]]; then
    _sb_plugin_load "$pf"
    [[ "$action" == "disable" ]] && declare -F plugin_disable >/dev/null 2>&1 && (plugin_disable || true)
    [[ "$action" == "enable"  ]] && declare -F plugin_enable  >/dev/null 2>&1 && (plugin_enable  || true)
    _sb_plugin_reset
  fi
}

_sb_validate_plugin_file() {
  local f="$1"
  [[ -s "$f" ]] || { sb_err "插件文件为空"; return 1; }
  bash -n "$f" 2>/dev/null || { sb_err "插件 Bash 语法校验未通过："; bash -n "$f" >&2 || true; return 1; }
  return 0
}

sb_plugin_add_custom_menu() {
  echo ""
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '                 ➕ 新增自定义插件\n'
  printf '%s========================================================%s\n' "$CYAN" "$R"
  sb_menu_row "1" "$CYAN" "网址拉取"   "输入 .sh 原始链接一键下载安装" 12
  sb_menu_row "2" "$CYAN" "本地导入"   "从本机路径导入（如 /tmp/route-xx.sh）" 12
  sb_menu_row "3" "$CYAN" "封装脚本"   "将第三方测速/解锁等外部命令封装为插件" 12
  sb_menu_row "0" "$CYAN" "返回"       "" 12
  local mode=""
  read -r -p "请选择 [0-3，回车返回]: " mode || return 0
  case "$(_sb_trim "$mode")" in
    1)
      local url="" pname="" custom_nm="" tmpf=""
      read -r -p "插件 .sh 下载链接 (https://...): " url || return 0
      url="$(_sb_trim "$url")"
      [[ "$url" =~ ^https?:// ]] || { sb_err "链接必须以 http:// 或 https:// 开头"; return 1; }
      pname="$(basename "${url%%\?*}" .sh)"
      read -r -p "保存的英文名 (回车默认 ${pname}): " custom_nm || return 0
      custom_nm="$(_sb_trim "$custom_nm")"; [[ -n "$custom_nm" ]] && pname="$custom_nm"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "仅允许字母、数字、横杠和下划线"; return 1; }
      tmpf="$(mktemp /tmp/.sbox-pl.XXXXXX)"
      if sb_download "$url" "$tmpf" && _sb_validate_plugin_file "$tmpf"; then
        sb_atomic_write "$tmpf" "$SBOX_PLUGINS_CUSTOM/${pname}.sh" 700
        sb_set --arg id "$pname" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
        sb_ok "已安装自定义插件: ${pname}"
        sb_sync_all || true
      else
        rm -f "$tmpf"
      fi
      ;;
    2)
      local src="" pname="" custom_nm="" tmpf=""
      read -r -p "本机插件脚本路径: " src || return 0
      src="$(_sb_trim "$src")"
      [[ -f "$src" ]] || { sb_err "文件不存在: $src"; return 1; }
      pname="$(basename "$src" .sh)"
      read -r -p "保存的英文名 (回车默认 ${pname}): " custom_nm || return 0
      custom_nm="$(_sb_trim "$custom_nm")"; [[ -n "$custom_nm" ]] && pname="$custom_nm"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "仅允许字母、数字、横杠和下划线"; return 1; }
      tmpf="$(mktemp /tmp/.sbox-pl.XXXXXX)"
      cp -f "$src" "$tmpf"
      if _sb_validate_plugin_file "$tmpf"; then
        sb_atomic_write "$tmpf" "$SBOX_PLUGINS_CUSTOM/${pname}.sh" 700
        sb_set --arg id "$pname" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
        sb_ok "已导入自定义插件: ${pname}"
        sb_sync_all || true
      else
        rm -f "$tmpf"
      fi
      ;;
    3)
      local pname="" title="" esc_title="" cmd_str="" esc_cmd="" dst=""
      read -r -p "插件英文名 (如 tool-speedtest): " pname || return 0
      pname="$(_sb_trim "$pname")"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "仅允许字母、数字、横杠和下划线"; return 1; }
      dst="$SBOX_PLUGINS_CUSTOM/${pname}.sh"
      [[ ! -f "$dst" ]] || { sb_err "插件已存在: $dst"; return 1; }
      read -r -p "插件中文名 (回车默认 ${pname}): " title || return 0
      title="$(_sb_trim "$title")"; title="${title:-$pname}"
      read -r -p "要执行的完整命令 (如 bash <(curl -fsSL https://...)): " cmd_str || return 0
      cmd_str="$(_sb_trim "$cmd_str")"
      [[ -n "$cmd_str" ]] || { sb_err "命令不能为空"; return 1; }
      esc_title="${title//\'/\'\\\'\'}"
      esc_cmd="${cmd_str//\'/\'\\\'\'}"
      cat > "$dst" <<EOF
#!/usr/bin/env bash
PLUGIN_API="1"
PLUGIN_ID="${pname}"
PLUGIN_NAME='${esc_title}'
PLUGIN_DESC="第三方外部工具封装插件"
PLUGIN_KEY=""

plugin_menu() {
  local run_cmd='${esc_cmd}'
  while true; do
    sb_plugin_header "执行命令 : \${DIM}\${run_cmd}\${R}"
    sb_menu_row "1" "\$GREEN" "运行工具" "立即执行上方外部命令" 12
    sb_plugin_footer_render
    local sel="" rc=0
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="\$(_sb_trim "\$sel")"
    case "\$sel" in
      1) bash -c "\$run_cmd" || sb_warn "退出码非 0"; _sb_pause ;;
      0|"") return 0 ;;
      *) sb_plugin_footer_handle "\$sel" || rc=\$?; [[ "\$rc" -eq 99 ]] && return 0; [[ "\$rc" -eq 1 ]] && sb_warn "无效输入" ;;
    esac
  done
}
EOF
      chmod 700 "$dst"
      _sb_validate_plugin_file "$dst" && sb_ok "已封装插件: ${title}（在 [4] 插件管理即可直接运行）"
      ;;
    0|"") return 0 ;;
    *) sb_warn "无效输入" ;;
  esac
}

# 渲染两列紧凑子项数组（元素格式 "编号|显示文案"，每行 2 项对齐）
_sb_print_two_cols() {
  local items=("$@") n=${#items[@]} i=0
  while [[ $i -lt $n ]]; do
    local k1="${items[$i]%%|*}" t1="${items[$i]#*|}"
    local plain1 dw1 sp1
    plain1="$(printf '%s' "$t1" | sed -E 's/\x1b\[[0-9;]*m//g')"
    dw1="$(_sb_display_width "[$k1] $plain1")"
    sp1=$((28 - dw1)); [[ "$sp1" -lt 2 ]] && sp1=2
    if [[ $((i + 1)) -lt $n ]]; then
      local k2="${items[$((i+1))]%%|*}" t2="${items[$((i+1))]#*|}"
      printf '      %s[%s]%s %s%*s%s[%s]%s %s\n' "$CYAN" "$k1" "$R" "$t1" "$sp1" "" "$CYAN" "$k2" "$R" "$t2"
    else
      printf '      %s[%s]%s %s\n' "$CYAN" "$k1" "$R" "$t1"
    fi
    i=$((i + 2))
  done
}

_sb_collect_all_installed_plugins() {
  local f
  shopt -s nullglob
  for f in "$SBOX_PLUGINS_OFFICIAL"/*.sh; do printf 'official|%s|%s\n' "$(basename "$f" .sh)" "$f"; done
  for f in "$SBOX_PLUGINS_CUSTOM"/*.sh;   do printf 'custom|%s|%s\n'   "$(basename "$f" .sh)" "$f"; done
  shopt -u nullglob
}

_sb_open_official_by_idx() {
  local idx="$1"
  [[ "$idx" -ge 1 && "$idx" -le "${#_SBOX_OFFICIAL_CATALOG[@]}" ]] || { sb_warn "无效编号"; return 0; }
  local entry="${_SBOX_OFFICIAL_CATALOG[$((idx - 1))]}"
  local pid="${entry%%:*}" rest="${entry#*:}"
  local pnm="${rest%%:*}" pdesc="${rest#*:}"
  local pf="$SBOX_PLUGINS_OFFICIAL/${pid}.sh"

  if [[ -f "$pf" ]]; then
    sb_plugin_run_menu_by_file "$pf"
  else
    echo ""
    printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"
    printf '  %s%s%s (%s)  %s[未安装]%s\n' "$BOLD" "$pnm" "$R" "$pid" "$DIM" "$R"
    printf '  %s功能说明 : %s%s\n' "$DIM" "$pdesc" "$R"
    printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"
    local yn=""
    read -r -p "确认安装「${pnm}」插件? [Y/n]: " yn || return 0
    if [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
      if sb_plugin_install_official "$pid"; then
        sb_sync_all || true
        sb_plugin_run_menu_by_file "$pf"
      fi
    fi
  fi
}

_sb_pm_expand_category() {
  local cat_id="$1"
  while true; do
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    if [[ "$cat_id" == "1" ]]; then
      printf '                   ✨ 全部推荐插件\n'
      printf '%s========================================================%s\n' "$CYAN" "$R"
      local i=1 entry pid rest pnm pdesc st
      for entry in "${_SBOX_OFFICIAL_CATALOG[@]}"; do
        pid="${entry%%:*}"; rest="${entry#*:}"; pnm="${rest%%:*}"; pdesc="${rest#*:}"
        if [[ -f "$SBOX_PLUGINS_OFFICIAL/${pid}.sh" ]]; then
          sb_plugin_is_enabled "$pid" official && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
        else
          st="${DIM}未装${R}"
        fi
        sb_menu_row "$i" "$CYAN" "$pnm" "${st} · ${DIM}${pdesc}${R}" 12
        i=$((i + 1))
      done
      printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
      sb_menu_row "0" "$CYAN" "返回" "" 12
      local sel=""
      read -r -p "请选择 [0-${#_SBOX_OFFICIAL_CATALOG[@]}，回车返回]: " sel || return 0
      sel="$(_sb_trim "$sel")"
      [[ -z "$sel" || "$sel" == "0" ]] && return 0
      [[ "$sel" =~ ^[0-9]+$ ]] && _sb_open_official_by_idx "$sel" || sb_warn "无效输入"
    elif [[ "$cat_id" == "2" ]]; then
      local cfiles=() f
      shopt -s nullglob; for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do cfiles+=("$f"); done; shopt -u nullglob
      printf '                  🛠️  全部自定义插件\n'
      printf '%s========================================================%s\n' "$CYAN" "$R"
      sb_menu_row "1" "$GREEN" "新增插件" "网址拉取 / 本地导入 / 封装外部脚本" 12
      local i=2 st
      for f in "${cfiles[@]}"; do
        _sb_plugin_load "$f"
        sb_plugin_is_enabled "$PLUGIN_REG_ID" custom && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
        sb_menu_row "$i" "$CYAN" "$PLUGIN_NAME" "${st} · ${DIM}${PLUGIN_DESC:-自定义插件}${R}" 12
        i=$((i + 1))
      done
      _sb_plugin_reset
      printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
      sb_menu_row "0" "$CYAN" "返回" "" 12
      local sel=""
      read -r -p "请选择 [0-$(( ${#cfiles[@]} + 1 ))，回车返回]: " sel || return 0
      sel="$(_sb_trim "$sel")"
      [[ -z "$sel" || "$sel" == "0" ]] && return 0
      if [[ "$sel" == "1" ]]; then
        sb_plugin_add_custom_menu || true
      elif [[ "$sel" =~ ^[0-9]+$ && "$sel" -ge 2 && "$sel" -le $(( ${#cfiles[@]} + 1 )) ]]; then
        sb_plugin_run_menu_by_file "${cfiles[$((sel - 2))]}"
      else
        sb_warn "无效输入"
      fi
    else
      local rows=() line kind pid pf st tag_lbl
      while IFS= read -r line; do [[ -n "$line" ]] && rows+=("$line"); done < <(_sb_collect_all_installed_plugins)
      printf '                  📦 全部已安装插件\n'
      printf '%s========================================================%s\n' "$CYAN" "$R"
      if [[ ${#rows[@]} -eq 0 ]]; then
        printf '  %s(暂未安装任何插件)%s\n' "$DIM" "$R"
      else
        local i=1
        for line in "${rows[@]}"; do
          IFS='|' read -r kind pid pf <<< "$line"
          _sb_plugin_load "$pf"
          sb_plugin_is_enabled "$pid" "$kind" && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
          [[ "$kind" == "official" ]] && tag_lbl="推荐" || tag_lbl="自定义"
          sb_menu_row "$i" "$CYAN" "$PLUGIN_NAME" "${st} ${DIM}[${tag_lbl}] ${PLUGIN_DESC}${R}" 12
          i=$((i + 1))
        done
        _sb_plugin_reset
      fi
      printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
      sb_menu_row "0" "$CYAN" "返回" "" 12
      local sel=""
      read -r -p "请选择 [0-${#rows[@]}，回车返回]: " sel || return 0
      sel="$(_sb_trim "$sel")"
      [[ -z "$sel" || "$sel" == "0" ]] && return 0
      if [[ "$sel" =~ ^[0-9]+$ && "$sel" -ge 1 && "$sel" -le "${#rows[@]}" ]]; then
        IFS='|' read -r kind pid pf <<< "${rows[$((sel - 1))]}"
        sb_plugin_run_menu_by_file "$pf"
      else
        sb_warn "无效输入"
      fi
    fi
  done
}

# ---- [4] 插件管理总览：一屏直览两列数字 [11..15] / [20,21..] / [31..]，直接输两位数直达 ----
sb_plugin_manager_menu() {
  while true; do
    local off_items=() cust_items=() inst_items=()
    local cfiles=() inst_rows=() f line kind pid pf

    # 1. 推荐插件两列清单
    local i=1 entry rest pnm st
    for entry in "${_SBOX_OFFICIAL_CATALOG[@]}"; do
      pid="${entry%%:*}"; rest="${entry#*:}"; pnm="${rest%%:*}"
      if [[ -f "$SBOX_PLUGINS_OFFICIAL/${pid}.sh" ]]; then
        sb_plugin_is_enabled "$pid" official && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
      else
        st="${DIM}未装${R}"
      fi
      off_items+=("$((10 + i))|${pnm}(${st})")
      i=$((i + 1))
    done

    # 2. 自定义插件两列清单
    shopt -s nullglob
    for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do cfiles+=("$f"); done
    shopt -u nullglob
    cust_items+=("20|${GREEN}+ 新增自定义插件${R}")
    i=1
    for f in "${cfiles[@]}"; do
      [[ $i -gt 5 ]] && break
      _sb_plugin_load "$f"
      sb_plugin_is_enabled "$PLUGIN_REG_ID" custom && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
      cust_items+=("$((20 + i))|${PLUGIN_NAME}(${st})")
      i=$((i + 1))
    done

    # 3. 全部已安装插件两列清单
    while IFS= read -r line; do [[ -n "$line" ]] && inst_rows+=("$line"); done < <(_sb_collect_all_installed_plugins)
    i=1
    for line in "${inst_rows[@]}"; do
      [[ $i -gt 6 ]] && break
      IFS='|' read -r kind pid pf <<< "$line"
      _sb_plugin_load "$pf"
      sb_plugin_is_enabled "$pid" "$kind" && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
      inst_items+=("$((30 + i))|${PLUGIN_NAME}(${st})")
      i=$((i + 1))
    done
    _sb_plugin_reset

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                    🧩 插件管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    sb_menu_row "1" "$CYAN" "推荐插件"   "查看全部推荐插件详情（共 ${#_SBOX_OFFICIAL_CATALOG[@]} 个）" 12
    _sb_print_two_cols "${off_items[@]}"
    echo ""
    sb_menu_row "2" "$CYAN" "自定义插件" "管理本机自定义插件（已装 ${#cfiles[@]} 个）" 12
    _sb_print_two_cols "${cust_items[@]}"
    echo ""
    sb_menu_row "3" "$CYAN" "已安装插件" "集中查看全部已装插件（共 ${#inst_rows[@]} 个）" 12
    if [[ ${#inst_items[@]} -gt 0 ]]; then
      _sb_print_two_cols "${inst_items[@]}"
    else
      printf '      %s(暂未安装插件，直接输 11~15 安装推荐插件或 20 新增)%s\n' "$DIM" "$R"
    fi
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    sb_menu_row "0" "$CYAN" "返回" "输 1/2/3 展开全部，或直接输两位数直达插件" 12
    printf '%s========================================================%s\n' "$CYAN" "$R"

    local sel=""
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    [[ -z "$sel" || "$sel" == "0" ]] && return 0
    case "$sel" in
      1|2|3) _sb_pm_expand_category "$sel" ;;
      1[1-9]) _sb_open_official_by_idx "${sel#1}" ;;
      20) sb_plugin_add_custom_menu || true ;;
      2[1-9])
        local ci=$(( ${sel#2} - 1 ))
        if [[ "$ci" -ge 0 && "$ci" -lt "${#cfiles[@]}" ]]; then
          sb_plugin_run_menu_by_file "${cfiles[$ci]}"
        else
          sb_warn "未找到对应自定义插件: $sel"
        fi
        ;;
      3[1-9])
        local ii=$(( ${sel#3} - 1 ))
        if [[ "$ii" -ge 0 && "$ii" -lt "${#inst_rows[@]}" ]]; then
          IFS='|' read -r kind pid pf <<< "${inst_rows[$ii]}"
          sb_plugin_run_menu_by_file "$pf"
        else
          sb_warn "未找到对应已安装插件: $sel"
        fi
        ;;
      *) sb_warn "无效输入: $sel" ;;
    esac
  done
}
