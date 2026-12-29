#!/usr/bin/env bash
# sbox-kit core/lib/plugin.sh - 纯净通用插件加载器（API v1，无内置推荐目录耦合）

_SBOX_CUR_PL_KIND=""
_SBOX_CUR_PL_ID=""
_SBOX_CUR_PL_FILE=""

_sb_plugin_reset() {
  PLUGIN_API=""; PLUGIN_ID=""; PLUGIN_REG_ID=""; PLUGIN_NAME=""; PLUGIN_DESC=""; PLUGIN_KEY=""
  unset -f plugin_install plugin_uninstall plugin_enable plugin_disable \
           plugin_patch_config plugin_patch_sub plugin_menu plugin_upgrade \
           plugin_status plugin_ports plugin_health 2>/dev/null || true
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

_sb_collect_all_installed_plugins() {
  local f
  shopt -s nullglob
  for f in "$SBOX_PLUGINS_OFFICIAL"/*.sh; do printf 'official|%s|%s\n' "$(basename "$f" .sh)" "$f"; done
  for f in "$SBOX_PLUGINS_CUSTOM"/*.sh;   do printf 'custom|%s|%s\n'   "$(basename "$f" .sh)" "$f"; done
  shopt -u nullglob
}

sb_plugins_list_enabled() {
  local line kind pid pf
  while IFS='|' read -r kind pid pf; do
    [[ -n "$pf" ]] || continue
    sb_plugin_is_enabled "$pid" "$kind" && printf '%s\n' "$pf"
  done < <(_sb_collect_all_installed_plugins)
}

sb_plugin_find_by_id() {
  local id="$1"
  [[ -f "$SBOX_PLUGINS_CUSTOM/${id}.sh" ]]   && { printf '%s' "$SBOX_PLUGINS_CUSTOM/${id}.sh"; return 0; }
  [[ -f "$SBOX_PLUGINS_OFFICIAL/${id}.sh" ]] && { printf '%s' "$SBOX_PLUGINS_OFFICIAL/${id}.sh"; return 0; }
  return 1
}

# 全部插件钩子在子 Shell 内隔离执行，绝不污染当前插件界面上下文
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

sb_plugins_collect_ports() {
  (
    local f
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      _sb_plugin_load "$f"
      if declare -F plugin_ports >/dev/null 2>&1; then plugin_ports 2>/dev/null || true; fi
    done < <(sb_plugins_list_enabled)
  )
}

sb_plugins_run_health() {
  (
    local f found=0 st
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      found=1
      _sb_plugin_load "$f"
      st="已启用"
      if declare -F plugin_status >/dev/null 2>&1; then
        st="$(plugin_status 2>/dev/null | head -n 1 || echo '已启用')"
      fi
      printf '  ● %-12s : %s\n' "$PLUGIN_NAME" "$st"
      if declare -F plugin_health >/dev/null 2>&1; then
        plugin_health 2>/dev/null || true
      fi
    done < <(sb_plugins_list_enabled)
    [[ "$found" -eq 1 ]] || sb_info "本机当前未启用任何插件。"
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
  local extra_line="${1:-}" st_badge key_tip title_w pad
  sb_plugin_is_enabled "$_SBOX_CUR_PL_ID" "$_SBOX_CUR_PL_KIND" \
    && st_badge="${GREEN}已启用${R}" || st_badge="${YELLOW}已停用${R}"
  [[ -n "${PLUGIN_KEY:-}" ]] && key_tip="主面板盲敲 [${PLUGIN_KEY}]  |  " || key_tip=""
  title_w="$(_sb_display_width "$PLUGIN_NAME")"
  pad=$(( (56 - title_w) / 2 )); [[ "$pad" -lt 2 ]] && pad=2

  echo ""
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '%*s%s%s%s\n' "$pad" "" "$BOLD" "$PLUGIN_NAME" "$R"
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '  %s状态 : %s%s\n' "$DIM" "$R$st_badge" "$R"
  printf '  %s说明 : %s%s\n' "$DIM" "${PLUGIN_DESC:-用户自编写插件（暂无功能说明）}" "$R"
  printf '  %s位置 : %s%s%s\n' "$DIM" "$key_tip" "$_SBOX_CUR_PL_FILE" "$R"
  [[ -n "$extra_line" ]] && printf '  %s\n' "$extra_line"
  printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
}

sb_plugin_footer_render() {
  local no_sep="${1:-0}" st_txt
  sb_plugin_is_enabled "$_SBOX_CUR_PL_ID" "$_SBOX_CUR_PL_KIND" && st_txt="当前已启用，点此停用" || st_txt="当前已停用，点此启用"
  [[ "$no_sep" != "1" ]] && printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
  sb_menu_row "6" "$CYAN" "编辑源码"  "用编辑器修改此插件脚本" 12
  sb_menu_row "7" "$CYAN" "启用/停用" "$st_txt" 12
  sb_menu_row "9" "$RED"  "卸载插件"  "卸载并清理该插件文件与服务" 12
  sb_menu_row "0" "$CYAN" "返回"      "" 12
}

# 处理公共底栏动作：0=继续留在页面；99=已卸载退出；1=非底栏按键
sb_plugin_footer_handle() {
  local sel="$1"
  case "$sel" in
    6)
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
      _sb_plugin_load "$_SBOX_CUR_PL_FILE"
      return 0
      ;;
    9)
      local yn=""
      read -r -p "确认彻底卸载插件 [${PLUGIN_NAME}]? [y/N]: " yn || return 0
      [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] || return 0
      declare -F plugin_uninstall >/dev/null 2>&1 && (plugin_uninstall || true)
      rm -f "$_SBOX_CUR_PL_FILE"
      if [[ "$_SBOX_CUR_PL_KIND" == "official" ]]; then
        sb_set --arg id "$_SBOX_CUR_PL_ID" '.plugins.enabled = ((.plugins.enabled // []) - [$id])'
      else
        sb_set --arg id "$_SBOX_CUR_PL_ID" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
      fi
      sb_ok "已卸载插件: $_SBOX_CUR_PL_ID"
      sb_sync_all || true
      return 99
      ;;
    *) return 1 ;;
  esac
}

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

sb_plugin_toggle() {
  local id="$1" kind="${2:-}" pf="" action=""
  if [[ -z "$kind" ]]; then
    if [[ -f "$SBOX_PLUGINS_CUSTOM/${id}.sh" ]]; then kind="custom"
    elif [[ -f "$SBOX_PLUGINS_OFFICIAL/${id}.sh" ]]; then kind="official"
    else return 1; fi
  fi
  if [[ "$kind" == "official" ]]; then
    pf="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
    if sb_plugin_is_enabled "$id" official; then
      sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) - [$id])'
      action="disable"; sb_ok "已停用插件: $id"
    else
      sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) + [$id] | unique)'
      action="enable"; sb_ok "已启用插件: $id"
    fi
  else
    pf="$SBOX_PLUGINS_CUSTOM/${id}.sh"
    if sb_plugin_is_enabled "$id" custom; then
      sb_set --arg id "$id" '.plugins.disabled = ((.plugins.disabled // []) + [$id] | unique)'
      action="disable"; sb_ok "已停用插件: $id"
    else
      sb_set --arg id "$id" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
      action="enable"; sb_ok "已启用插件: $id"
    fi
  fi
  if [[ -f "$pf" ]]; then
    (
      _sb_plugin_load "$pf"
      if [[ "$action" == "disable" ]] && declare -F plugin_disable >/dev/null 2>&1; then plugin_disable || true; fi
      if [[ "$action" == "enable"  ]] && declare -F plugin_enable  >/dev/null 2>&1; then plugin_enable  || true; fi
    )
  fi
}

_sb_validate_plugin_file() {
  local f="$1"
  [[ -s "$f" ]] || { sb_err "插件文件为空"; return 1; }
  bash -n "$f" 2>/dev/null || { sb_err "插件 Bash 语法校验未通过："; bash -n "$f" >&2 || true; return 1; }
  return 0
}

_sb_finish_install_plugin() {
  local tmpf="$1" pname="$2" dst
  dst="$SBOX_PLUGINS_CUSTOM/${pname}.sh"
  sb_ensure_dirs
  sb_atomic_write "$tmpf" "$dst" 700
  sb_set --arg id "$pname" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
  (
    _sb_plugin_load "$dst"
    if declare -F plugin_install >/dev/null 2>&1; then
      plugin_install || sb_warn "插件 [${pname}] 初始化未完成，可稍后进入插件页继续配置。"
    fi
  )
  sb_ok "已安装插件: ${pname}"
  if declare -F sb_sync_all >/dev/null 2>&1; then
    sb_sync_all || true
  else
    sb_render_subscriptions || true
  fi
}

sb_plugin_add_menu() {
  echo ""
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '                    ➕ 添加插件\n'
  printf '%s========================================================%s\n' "$CYAN" "$R"
  sb_menu_row "1" "$CYAN" "链接安装" "粘贴 GitHub 等 .sh 原始链接一键安装" 12
  sb_menu_row "2" "$CYAN" "本地导入" "从本机路径导入（如 /tmp/my-plugin.sh）" 12
  sb_menu_row "3" "$CYAN" "封装脚本" "将第三方测速/解锁等外部命令封装为插件" 12
  sb_menu_row "0" "$CYAN" "返回"     "" 12
  local mode=""
  read -r -p "请选择 [0-3，回车返回]: " mode || return 0
  case "$(_sb_trim "$mode")" in
    1)
      local url="" pname="" custom_nm="" tmpf=""
      read -r -p "插件 .sh 链接 (https://...): " url || return 0
      url="$(_sb_trim "$url")"
      [[ "$url" =~ ^https?:// ]] || { sb_err "链接必须以 http:// 或 https:// 开头"; return 1; }
      pname="$(basename "${url%%\?*}" .sh)"
      read -r -p "保存的英文名 (回车默认 ${pname}): " custom_nm || return 0
      custom_nm="$(_sb_trim "$custom_nm")"; [[ -n "$custom_nm" ]] && pname="$custom_nm"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "仅允许字母、数字、横杠和下划线"; return 1; }
      tmpf="$(mktemp /tmp/.sbox-pl.XXXXXX)"
      if sb_download "$url" "$tmpf" && _sb_validate_plugin_file "$tmpf"; then
        _sb_finish_install_plugin "$tmpf" "$pname"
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
        _sb_finish_install_plugin "$tmpf" "$pname"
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

# 渲染两列紧凑子项数组（元素格式 "编号|显示文案"）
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

_sb_pm_list_installed_detail() {
  while true; do
    local rows=() line kind pid pf st i=1
    while IFS= read -r line; do [[ -n "$line" ]] && rows+=("$line"); done < <(_sb_collect_all_installed_plugins)
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                   📦 已安装插件\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    if [[ ${#rows[@]} -eq 0 ]]; then
      printf '  %s(暂无已安装插件，返回选 [2] 添加插件即可粘贴链接安装)%s\n' "$DIM" "$R"
    else
      for line in "${rows[@]}"; do
        IFS='|' read -r kind pid pf <<< "$line"
        _sb_plugin_load "$pf"
        sb_plugin_is_enabled "$pid" "$kind" && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
        sb_menu_row "$i" "$CYAN" "$PLUGIN_NAME" "${st} · ${DIM}${PLUGIN_DESC:-用户自编写插件（暂无功能说明）}${R}" 12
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
  done
}

# ---- [4] 插件管理（极简纯净：已安装插件 + 添加插件 + 插件说明）----
sb_plugin_manager_menu() {
  while true; do
    local inst_rows=() inst_items=() line kind pid pf st i=1
    while IFS= read -r line; do [[ -n "$line" ]] && inst_rows+=("$line"); done < <(_sb_collect_all_installed_plugins)
    for line in "${inst_rows[@]}"; do
      [[ $i -gt 9 ]] && break
      IFS='|' read -r kind pid pf <<< "$line"
      _sb_plugin_load "$pf"
      sb_plugin_is_enabled "$pid" "$kind" && st="${GREEN}已启${R}" || st="${YELLOW}停用${R}"
      inst_items+=("$((10 + i))|${PLUGIN_NAME}(${st})")
      i=$((i + 1))
    done
    _sb_plugin_reset

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                    🧩 插件管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    if [[ ${#inst_rows[@]} -gt 0 ]]; then
      sb_menu_row "1" "$CYAN" "已安装插件" "查看详情与全部列表（共 ${#inst_rows[@]} 个，可直输 11~$((10 + ${#inst_items[@]}))）" 12
      _sb_print_two_cols "${inst_items[@]}"
    else
      sb_menu_row "1" "$CYAN" "已安装插件" "暂无已安装插件" 12
      printf '      %s(选 [2] 粘贴 GitHub .sh 链接或本地脚本即可添加)%s\n' "$DIM" "$R"
    fi
    echo ""
    sb_menu_row "2" "$CYAN" "添加插件"   "粘贴 GitHub .sh 链接 / 本地导入 / 封装命令" 12
    sb_menu_row "3" "$CYAN" "插件说明"   "查看扩展插件仓库地址与 API 规范" 12
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    sb_menu_row "0" "$CYAN" "返回"       "" 12
    printf '%s========================================================%s\n' "$CYAN" "$R"

    local sel=""
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    [[ -z "$sel" || "$sel" == "0" ]] && return 0
    case "$sel" in
      1) _sb_pm_list_installed_detail ;;
      2) sb_plugin_add_menu || true ;;
      3)
        echo ""
        sb_info "sbox-kit 核心保持纯净无捆绑插件，所有扩展插件均遵循 API v1："
        printf '  扩展插件目录 : %s/tree/main/official-plugins\n' "$SBOX_REPO_URL"
        printf '  插件开发规范 : %s/blob/main/PLUGINS.md\n' "$SBOX_REPO_URL"
        printf '  安装方式     : 复制任意插件的 Raw .sh 链接 → 本页选 [2] → [1] 粘贴即可\n'
        printf '  本机存放目录 : %s（核心升级绝不会覆盖）\n' "$SBOX_PLUGINS_CUSTOM"
        _sb_pause
        ;;
      1[1-9])
        local idx=$(( ${sel#1} - 1 ))
        if [[ "$idx" -ge 0 && "$idx" -lt "${#inst_rows[@]}" ]]; then
          IFS='|' read -r kind pid pf <<< "${inst_rows[$idx]}"
          sb_plugin_run_menu_by_file "$pf"
        else
          sb_warn "未找到对应插件: $sel"
        fi
        ;;
      *) sb_warn "无效输入: $sel" ;;
    esac
  done
}
