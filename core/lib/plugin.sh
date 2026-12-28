#!/usr/bin/env bash
# sbox-kit core/lib/plugin.sh - 统一插件加载器（official 与 custom 100% 同源标准）

_sb_plugin_reset() {
  PLUGIN_API=""
  PLUGIN_ID=""
  PLUGIN_NAME=""
  PLUGIN_DESC=""
  PLUGIN_KEY=""
  unset -f plugin_install plugin_uninstall plugin_patch_config plugin_patch_sub \
           plugin_menu plugin_upgrade plugin_status 2>/dev/null || true
}

_sb_plugin_load() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  _sb_plugin_reset
  # shellcheck disable=SC1090
  source "$file"
  [[ -n "$PLUGIN_ID" ]] || PLUGIN_ID="$(basename "$file" .sh)"
  [[ -n "$PLUGIN_NAME" ]] || PLUGIN_NAME="$PLUGIN_ID"
  return 0
}

sb_plugin_is_enabled() {
  local pid="$1"
  local kind="$2" # official | custom
  if [[ "$kind" == "official" ]]; then
    "$JQ_BIN" -e --arg id "$pid" '(.plugins.enabled // []) | index($id) != null' "$SBOX_PROFILE" >/dev/null 2>&1
  else
    # custom 插件默认放进目录即启用，除非显式在 plugins.disabled 中禁用
    ! "$JQ_BIN" -e --arg id "$pid" '(.plugins.disabled // []) | index($id) != null' "$SBOX_PROFILE" >/dev/null 2>&1
  fi
}

# 列出所有已安装且处于启用状态的插件路径（先 official 后 custom）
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
  if [[ -f "$SBOX_PLUGINS_OFFICIAL/${id}.sh" ]]; then
    printf '%s' "$SBOX_PLUGINS_OFFICIAL/${id}.sh"
    return 0
  fi
  if [[ -f "$SBOX_PLUGINS_CUSTOM/${id}.sh" ]]; then
    printf '%s' "$SBOX_PLUGINS_CUSTOM/${id}.sh"
    return 0
  fi
  return 1
}

sb_plugins_patch_config() {
  local cfg_file="$1"
  local f
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    _sb_plugin_load "$f"
    if declare -F plugin_patch_config >/dev/null 2>&1; then
      plugin_patch_config "$cfg_file"
    fi
  done < <(sb_plugins_list_enabled)
  _sb_plugin_reset
}

sb_plugins_patch_sub() {
  local work_dir="$1"
  local f
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    _sb_plugin_load "$f"
    if declare -F plugin_patch_sub >/dev/null 2>&1; then
      plugin_patch_sub "$work_dir"
    fi
  done < <(sb_plugins_list_enabled)
  _sb_plugin_reset
}

sb_plugins_run_upgrades() {
  local f
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    _sb_plugin_load "$f"
    if declare -F plugin_upgrade >/dev/null 2>&1; then
      echo ""
      sb_info "检查插件 [${PLUGIN_NAME}] 内核更新..."
      plugin_upgrade || sb_warn "插件 [${PLUGIN_NAME}] 更新步骤未完成"
    fi
  done < <(sb_plugins_list_enabled)
  _sb_plugin_reset
}

# 收集主菜单已启插件快捷项：输出格式 "KEY|ID|NAME|STATUS|FILE"
sb_plugins_menu_entries() {
  local f used_keys=" " key st
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    _sb_plugin_load "$f"
    if [[ -n "$PLUGIN_KEY" ]] && declare -F plugin_menu >/dev/null 2>&1; then
      key="$(printf '%s' "$PLUGIN_KEY" | tr '[:upper:]' '[:lower:]')"
      if [[ "$key" =~ ^[a-z]$ && "$used_keys" != *" $key "* ]]; then
        used_keys="${used_keys}${key} "
        st=""
        if declare -F plugin_status >/dev/null 2>&1; then
          st="$(plugin_status 2>/dev/null | head -n 1 || true)"
        fi
        printf '%s|%s|%s|%s|%s\n' "$key" "$PLUGIN_ID" "$PLUGIN_NAME" "${st:-$PLUGIN_DESC}" "$f"
      fi
    fi
  done < <(sb_plugins_list_enabled)
  _sb_plugin_reset
}

sb_plugin_run_menu_by_file() {
  local file="$1"
  shift || true
  _sb_plugin_load "$file"
  if declare -F plugin_menu >/dev/null 2>&1; then
    plugin_menu "$@"
  else
    sb_warn "插件 [$PLUGIN_NAME] 为后台型插件，无交互菜单。"
  fi
  _sb_plugin_reset
}

sb_plugin_install_official() {
  local id="$1"
  local dst="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
  sb_ensure_dirs
  if [[ -f "$SBOX_OFFICIAL_SRC/${id}.sh" ]]; then
    cp -f "$SBOX_OFFICIAL_SRC/${id}.sh" "$dst"
    chmod 700 "$dst"
  else
    sb_download "${SBOX_REPO_RAW}/official-plugins/${id}.sh" "$dst" || return 1
    chmod 700 "$dst"
  fi
  sb_set ".plugins.enabled = ((.plugins.enabled // []) + [\"$id\"] | unique)"
  _sb_plugin_load "$dst"
  if declare -F plugin_install >/dev/null 2>&1; then
    plugin_install
  fi
  _sb_plugin_reset
  sb_ok "已安装并启用官方插件: $id"
}

sb_plugin_uninstall_official() {
  local id="$1"
  local dst="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
  if [[ -f "$dst" ]]; then
    _sb_plugin_load "$dst"
    if declare -F plugin_uninstall >/dev/null 2>&1; then
      plugin_uninstall || true
    fi
    _sb_plugin_reset
    rm -f "$dst"
  fi
  sb_set ".plugins.enabled = ((.plugins.enabled // []) - [\"$id\"])"
  sb_ok "已卸载官方插件: $id"
}

sb_plugin_toggle() {
  local id="$1"
  local kind="$2"
  if [[ "$kind" == "official" ]]; then
    if sb_plugin_is_enabled "$id" official; then
      sb_set ".plugins.enabled = ((.plugins.enabled // []) - [\"$id\"])"
      sb_ok "已禁用官方插件: $id"
    else
      sb_set ".plugins.enabled = ((.plugins.enabled // []) + [\"$id\"] | unique)"
      sb_ok "已启用官方插件: $id"
    fi
  else
    if sb_plugin_is_enabled "$id" custom; then
      sb_set ".plugins.disabled = ((.plugins.disabled // []) + [\"$id\"] | unique)"
      sb_ok "已禁用自定义插件: $id"
    else
      sb_set ".plugins.disabled = ((.plugins.disabled // []) - [\"$id\"])"
      sb_ok "已启用自定义插件: $id"
    fi
  fi
}

sb_plugin_manager_menu() {
  local official_catalog=("argo:Argo 隧道与优选 IP" "node-merge:外部节点聚合 (sb2)" "vwarp:赛风 / WARP 出口服务")
  while true; do
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                    🧩 插件管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  %s【官方插件】%s (%s)\n' "$BOLD" "$R" "$SBOX_PLUGINS_OFFICIAL"
    local idx=1 item pid pdesc st
    for item in "${official_catalog[@]}"; do
      pid="${item%%:*}"; pdesc="${item#*:}"
      if [[ -f "$SBOX_PLUGINS_OFFICIAL/${pid}.sh" ]]; then
        if sb_plugin_is_enabled "$pid" official; then
          st="${GREEN}已启用${R}"
        else
          st="${YELLOW}已安装(停用)${R}"
        fi
      else
        st="${DIM}未安装${R}"
      fi
      printf '    [%d] %-12s %-24s %s\n' "$idx" "$pid" "$pdesc" "$st"
      idx=$((idx + 1))
    done

    echo ""
    printf '  %s【自定义插件】%s (%s)\n' "$BOLD" "$R" "$SBOX_PLUGINS_CUSTOM"
    local custom_files=() f
    shopt -s nullglob
    for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do
      custom_files+=("$f")
    done
    shopt -u nullglob
    if [[ ${#custom_files[@]} -eq 0 ]]; then
      printf '    %s(暂无；将符合 PLUGINS.md 的 .sh 放入此目录即自动识别)%s\n' "$DIM" "$R"
    else
      local cidx=1
      for f in "${custom_files[@]}"; do
        _sb_plugin_load "$f"
        if sb_plugin_is_enabled "$PLUGIN_ID" custom; then
          st="${GREEN}已启用${R}"
        else
          st="${YELLOW}已禁用${R}"
        fi
        printf '    [c%d] %-16s %-22s %s\n' "$cidx" "$PLUGIN_ID" "$PLUGIN_NAME" "$st"
        cidx=$((cidx + 1))
      done
      _sb_plugin_reset
    fi

    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  输入编号管理官方插件 [1-%d] / 切自定义插件 [c1..] / [0] 返回\n' "${#official_catalog[@]}"
    local sel=""
    read -r -p "请选择: " sel || return 0
    [[ "$sel" == "0" || -z "$sel" ]] && return 0

    if [[ "$sel" =~ ^[1-9]$ && "$sel" -le "${#official_catalog[@]}" ]]; then
      item="${official_catalog[$((sel - 1))]}"
      pid="${item%%:*}"
      if [[ ! -f "$SBOX_PLUGINS_OFFICIAL/${pid}.sh" ]]; then
        read -r -p "确认安装官方插件 [${pid}]? [Y/n]: " yn || continue
        [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]] && sb_plugin_install_official "$pid" && sb_sync_all
      else
        printf '  [1] 进入插件菜单  [2] 启用/禁用  [3] 彻底卸载  [0] 取消\n'
        local act=""
        read -r -p "操作: " act || continue
        case "$act" in
          1) sb_plugin_run_menu_by_file "$SBOX_PLUGINS_OFFICIAL/${pid}.sh" ;;
          2) sb_plugin_toggle "$pid" official && sb_sync_all ;;
          3) read -r -p "确认卸载 [${pid}]? [y/N]: " yn && [[ "$yn" =~ ^[Yy]$ ]] && sb_plugin_uninstall_official "$pid" && sb_sync_all ;;
        esac
      fi
    elif [[ "$sel" =~ ^[Cc]([0-9]+)$ ]]; then
      local ci="${BASH_REMATCH[1]}"
      if [[ "$ci" -ge 1 && "$ci" -le "${#custom_files[@]}" ]]; then
        f="${custom_files[$((ci - 1))]}"
        _sb_plugin_load "$f"
        local cid="$PLUGIN_ID" has_menu=0
        declare -F plugin_menu >/dev/null 2>&1 && has_menu=1
        _sb_plugin_reset
        if [[ "$has_menu" -eq 1 ]]; then
          printf '  [1] 打开插件菜单  [2] 启用/禁用  [0] 取消\n'
          local act=""
          read -r -p "操作: " act || continue
          case "$act" in
            1) sb_plugin_run_menu_by_file "$f" ;;
            2) sb_plugin_toggle "$cid" custom && sb_sync_all ;;
          esac
        else
          sb_plugin_toggle "$cid" custom && sb_sync_all
        fi
      fi
    else
      sb_warn "无效输入。"
    fi
  done
}
