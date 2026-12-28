#!/usr/bin/env bash
# sbox-kit core/lib/plugin.sh - 统一插件加载器（official 与 custom 100% 同源标准）

_sb_plugin_reset() {
  PLUGIN_API=""
  PLUGIN_ID=""
  PLUGIN_REG_ID=""
  PLUGIN_NAME=""
  PLUGIN_DESC=""
  PLUGIN_KEY=""
  unset -f plugin_install plugin_uninstall plugin_enable plugin_disable \
           plugin_patch_config plugin_patch_sub \
           plugin_menu plugin_upgrade plugin_status 2>/dev/null || true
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

# 解析插件最终生效快捷键：优先读 profile.json 中用户自定义覆盖 (.plugins.keys.<id>)，其次用插件默认 PLUGIN_KEY
sb_plugin_effective_key() {
  local pid="$1" default_key="${2:-}"
  local override
  override="$("$JQ_BIN" -r --arg id "$pid" 'if (.plugins.keys // {}) | has($id) then .plugins.keys[$id] else "__UNSET__" end' "$SBOX_PROFILE" 2>/dev/null || echo "__UNSET__")"
  if [[ "$override" == "__UNSET__" ]]; then
    printf '%s' "$default_key" | tr '[:upper:]' '[:lower:]'
  else
    printf '%s' "$override" | tr '[:upper:]' '[:lower:]'
  fi
}

# 收集主菜单已启插件快捷项：输出格式 "KEY|ID|NAME|STATUS|FILE"
sb_plugins_menu_entries() {
  local f used_keys=" " key st
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    _sb_plugin_load "$f"
    if declare -F plugin_menu >/dev/null 2>&1; then
      key="$(sb_plugin_effective_key "$PLUGIN_REG_ID" "$PLUGIN_KEY")"
      if [[ "$key" =~ ^[a-z]{1,2}$ && "$used_keys" != *" $key "* ]]; then
        used_keys="${used_keys}${key} "
        st=""
        if declare -F plugin_status >/dev/null 2>&1; then
          st="$(plugin_status 2>/dev/null | head -n 1 || true)"
        fi
        printf '%s|%s|%s|%s|%s\n' "$key" "$PLUGIN_REG_ID" "$PLUGIN_NAME" "${st:-$PLUGIN_DESC}" "$f"
      fi
    fi
  done < <(sb_plugins_list_enabled)
  _sb_plugin_reset
}

sb_plugin_set_key_menu() {
  local pid="$1" def_key="${2:-}"
  local cur_key
  cur_key="$(sb_plugin_effective_key "$pid" "$def_key")"
  printf '  当前主菜单快捷键: %s  (默认: %s)\n' "${cur_key:-无/隐藏}" "${def_key:-无}"
  local nk=""
  read -r -p "输入新的 1~2 位字母快捷键 [a-z / aa-zz]（输入 - 隐藏，输入 reset 恢复默认，回车取消）: " nk || return 0
  nk="$(_sb_trim "$nk" | tr '[:upper:]' '[:lower:]')"
  [[ -n "$nk" ]] || return 0
  if [[ "$nk" == "reset" ]]; then
    sb_set --arg id "$pid" '.plugins.keys = ((.plugins.keys // {}) | del(.[$id]))'
    sb_ok "已恢复 [${pid}] 默认快捷键 (${def_key:-无})"
    return 0
  fi
  if [[ "$nk" == "-" || "$nk" == "none" ]]; then
    sb_set --arg id "$pid" '.plugins.keys = ((.plugins.keys // {}) + {($id): ""})'
    sb_ok "已将 [${pid}] 从主菜单快捷区隐藏（插件仍保持运行）"
    return 0
  fi
  if [[ ! "$nk" =~ ^[a-z]{1,2}$ ]]; then
    sb_err "快捷键必须为 1~2 位英文字母 (如 a / sp / jp)"
    return 1
  fi
  # 检查是否与其它已启插件撞键
  local line k id nm st f
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    IFS='|' read -r k id nm st f <<< "$line"
    if [[ "$k" == "$nk" && "$id" != "$pid" ]]; then
      sb_err "快捷键 [${nk}] 已被插件 [${nm} (${id})] 占用，请换一个字母！"
      return 1
    fi
  done < <(sb_plugins_menu_entries)
  sb_set --arg id "$pid" --arg k "$nk" '.plugins.keys = ((.plugins.keys // {}) + {($id): $k})'
  sb_ok "已将 [${pid}] 主菜单快捷键修改为 [${nk}]（升级插件不覆盖）"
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
  sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) + [$id] | unique)'
  _sb_plugin_load "$dst"
  if declare -F plugin_install >/dev/null 2>&1; then
    if ! plugin_install; then
      _sb_plugin_reset
      sb_warn "插件 [${id}] 初始化未完成，可在插件菜单中继续配置。"
      return 1
    fi
  fi
  _sb_plugin_reset
  sb_ok "已安装并启用推荐插件: $id"
}

sb_plugin_uninstall_official() {
  local id="$1"
  local force="${2:-0}"
  local dst="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
  if [[ -f "$dst" ]]; then
    _sb_plugin_load "$dst"
    if declare -F plugin_uninstall >/dev/null 2>&1; then
      plugin_uninstall "$force" || true
    fi
    _sb_plugin_reset
    rm -f "$dst"
  fi
  sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) - [$id]) | .plugins.keys = ((.plugins.keys // {}) | del(.[$id]))'
  sb_ok "已卸载推荐插件: $id"
  if [[ "$force" != "1" ]]; then
    sb_info "清理提醒：如该插件运行期间曾手动装过额外系统包，可按需运行 apt autoremove 清理不再需要的残留包。"
  fi
}

_sb_official_detail() {
  case "$1" in
    sub-httpd)
      echo "无域名/无网页服务器时提供整份订阅链接与二维码（内置极轻量 busybox httpd，支持常驻端口自动提示放行，或 5 分钟临时直链用完自动关停）。"
      ;;
    argo)
      echo "通过 Cloudflare Argo 隧道提供 443 加密节点，支持一键更换本机优选 IP 或优选域名，开启后自动把 VMess 收口为仅本机内部使用，避免明文暴露。"
      ;;
    vwarp)
      echo "在本机启动 Vwarp 本地代理端口（默认 127.0.0.1:40000），可一键切换日本/美国等多国免费赛风出口或 WARP 出口，配合快捷分流解锁网站。"
      ;;
    route-preset)
      echo "一键勾选将 AI（OpenAI/Claude/Gemini）、流媒体（Netflix/Disney+/TikTok）、Google 防送中、屏蔽 BT 或自定义域名分流至本地代理或 IPv4，免手写规则。"
      ;;
    bbr-tune)
      echo "通过独立 sysctl 文件安全开启 BBR + FQ / FQ_CODEL 队列算法，提升跨国 TCP/UDP 传输速度，不改写系统原有 sysctl.conf，卸载即无痕还原。"
      ;;
    *)
      echo "推荐扩展插件"
      ;;
  esac
}

_sb_print_plugin_card() {
  local pid="$1" pname="$2" kind="$3" state_badge="$4" desc="$5" key_info="$6" fpath="${7:-}"
  [[ -n "$desc" ]] || desc="用户自编写插件（暂无功能说明）"
  echo ""
  printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"
  printf '  插件名称 : %s (%s)   [%s · %s]\n' "$pname" "$pid" "$kind" "$state_badge"
  printf '  功能说明 : %s\n' "$desc"
  printf '  快捷入口 : %s\n' "$key_info"
  [[ -n "$fpath" ]] && printf '  脚本位置 : %s\n' "$fpath"
  printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"
}

sb_plugin_toggle() {
  local id="$1"
  local kind="$2"
  local pf="" action=""
  if [[ "$kind" == "official" ]]; then
    pf="$SBOX_PLUGINS_OFFICIAL/${id}.sh"
    if sb_plugin_is_enabled "$id" official; then
      sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) - [$id])'
      action="disable"
      sb_ok "已禁用推荐插件: $id"
    else
      sb_set --arg id "$id" '.plugins.enabled = ((.plugins.enabled // []) + [$id] | unique)'
      action="enable"
      sb_ok "已启用推荐插件: $id"
    fi
  else
    pf="$SBOX_PLUGINS_CUSTOM/${id}.sh"
    if sb_plugin_is_enabled "$id" custom; then
      sb_set --arg id "$id" '.plugins.disabled = ((.plugins.disabled // []) + [$id] | unique)'
      action="disable"
      sb_ok "已禁用自定义插件: $id"
    else
      sb_set --arg id "$id" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
      action="enable"
      sb_ok "已启用自定义插件: $id"
    fi
  fi
  if [[ -f "$pf" ]]; then
    _sb_plugin_load "$pf"
    if [[ "$action" == "disable" ]] && declare -F plugin_disable >/dev/null 2>&1; then
      plugin_disable || true
    elif [[ "$action" == "enable" ]] && declare -F plugin_enable >/dev/null 2>&1; then
      plugin_enable || true
    fi
    _sb_plugin_reset
  fi
}

_sb_validate_plugin_file() {
  local f="$1"
  [[ -s "$f" ]] || { sb_err "插件文件为空"; return 1; }
  if ! bash -n "$f" 2>/dev/null; then
    sb_err "插件 Bash 语法校验未通过："
    bash -n "$f" >&2 || true
    return 1
  fi
  if ! grep -qE '^\s*PLUGIN_(ID|API|NAME)=' "$f"; then
    sb_warn "未检测到 PLUGIN_ID / PLUGIN_API 声明（仍允许导入，但建议按 PLUGINS.md 规范编写）"
  fi
  return 0
}

sb_plugin_add_custom_menu() {
  echo ""
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '                 ➕ 新增自定义插件\n'
  printf '%s========================================================%s\n' "$CYAN" "$R"
  printf '  [1] 通过网址 URL 一键拉取安装 (.sh 原始链接)\n'
  printf '  [2] 从本机文件路径导入 (如 /tmp/route-xx.sh)\n'
  printf '  [3] 一键生成空白标准插件模板 (分流 / 订阅 / 工具菜单)\n'
  printf '  [4] 一键封装第三方脚本 / 外部命令为工具插件 (如测速脚本)\n'
  printf '  [0] 返回\n'
  local mode=""
  read -r -p "请选择新增方式 [0-4, 回车返回]: " mode || return 0
  mode="$(_sb_trim "$mode")"
  case "$mode" in
    1)
      local url="" pname="" custom_nm="" tmpf=""
      read -r -p "请输入插件 .sh 的完整下载链接 (https://...): " url || return 0
      url="$(_sb_trim "$url")"
      [[ "$url" =~ ^https?:// ]] || { sb_err "链接必须以 http:// 或 https:// 开头"; return 1; }
      pname="$(basename "${url%%\?*}" .sh)"
      read -r -p "保存的插件英文名 (回车默认 ${pname}): " custom_nm || return 0
      custom_nm="$(_sb_trim "$custom_nm")"
      [[ -n "$custom_nm" ]] && pname="$custom_nm"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "插件名仅允许字母、数字、横杠和下划线"; return 1; }
      tmpf="$(mktemp /tmp/.sbox-pl-dl.XXXXXX)"
      if sb_download "$url" "$tmpf" && _sb_validate_plugin_file "$tmpf"; then
        sb_atomic_write "$tmpf" "$SBOX_PLUGINS_CUSTOM/${pname}.sh" 700
        sb_set --arg id "$pname" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
        sb_ok "已安装自定义插件: ${SBOX_PLUGINS_CUSTOM}/${pname}.sh"
        sb_sync_all || true
      else
        rm -f "$tmpf"
      fi
      ;;
    2)
      local src="" pname="" custom_nm="" tmpf=""
      read -r -p "请输入本机插件脚本路径 (如 /tmp/my-route.sh): " src || return 0
      src="$(_sb_trim "$src")"
      [[ -f "$src" ]] || { sb_err "文件不存在: $src"; return 1; }
      pname="$(basename "$src" .sh)"
      read -r -p "保存的插件英文名 (回车默认 ${pname}): " custom_nm || return 0
      custom_nm="$(_sb_trim "$custom_nm")"
      [[ -n "$custom_nm" ]] && pname="$custom_nm"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "插件名仅允许字母、数字、横杠和下划线"; return 1; }
      tmpf="$(mktemp /tmp/.sbox-pl-cp.XXXXXX)"
      cp -f "$src" "$tmpf"
      if _sb_validate_plugin_file "$tmpf"; then
        sb_atomic_write "$tmpf" "$SBOX_PLUGINS_CUSTOM/${pname}.sh" 700
        sb_set --arg id "$pname" '.plugins.disabled = ((.plugins.disabled // []) - [$id])'
        sb_ok "已导入自定义插件: ${SBOX_PLUGINS_CUSTOM}/${pname}.sh"
        sb_sync_all || true
      else
        rm -f "$tmpf"
      fi
      ;;
    3)
      local pname="" title="" esc_title="" tkind="" pkey="" dst=""
      read -r -p "新插件英文标识 (如 route-openai / sub-myrules / tool-exit): " pname || return 0
      pname="$(_sb_trim "$pname")"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "仅允许字母、数字、横杠和下划线"; return 1; }
      dst="$SBOX_PLUGINS_CUSTOM/${pname}.sh"
      [[ ! -f "$dst" ]] || { sb_err "插件已存在: $dst"; return 1; }
      read -r -p "插件中文名称 (回车默认 ${pname}): " title || return 0
      title="$(_sb_trim "$title")"
      title="${title:-$pname}"
      esc_title="${title//\'/\'\\\'\'}"
      printf '  模板类型: [1] 服务端分流插件  [2] 客户端订阅插件  [3] 主菜单工具插件\n'
      read -r -p "选择模板 [1-3，默认 1]: " tkind || return 0
      tkind="$(_sb_trim "$tkind")"
      tkind="${tkind:-1}"
      if [[ "$tkind" == "3" ]]; then
        read -r -p "主菜单 1~2 位字母快捷键 (如 w / sp，留空仅在插件管理中进入): " pkey || return 0
        pkey="$(_sb_trim "$pkey" | tr '[:upper:]' '[:lower:]')"
        [[ -z "$pkey" || "$pkey" =~ ^[a-z]{1,2}$ ]] || { sb_warn "快捷键无效，已留空"; pkey=""; }
      fi
      case "$tkind" in
        1)
          cat > "$dst" <<EOF
#!/usr/bin/env bash
PLUGIN_API="1"
PLUGIN_ID="${pname}"
PLUGIN_NAME='${esc_title}'
PLUGIN_DESC="自定义服务端分流规则"
PLUGIN_KEY=""

plugin_patch_config() {
  local cfg="\$1"
  local tmp="\${cfg}.${pname}.\$\$"
  # 示例：往 route.rules 前置指定域名分流（按需修改）
  "\$JQ_BIN" '
    .route.rules = ([.route.rules[0]] + [{ domain_suffix: ["example.com"], outbound: "direct" }] + .route.rules[1:])
  ' "\$cfg" > "\$tmp" && mv "\$tmp" "\$cfg"
}
EOF
          ;;
        2)
          cat > "$dst" <<EOF
#!/usr/bin/env bash
PLUGIN_API="1"
PLUGIN_ID="${pname}"
PLUGIN_NAME='${esc_title}'
PLUGIN_DESC="自定义订阅节点或规则"
PLUGIN_KEY=""

plugin_patch_sub() {
  local work="\$1"
  # 可用 jq 修改 \$work/nodes.json，或直接输出完整的 \$work/clmi.yaml
  :
}
EOF
          ;;
        *)
          cat > "$dst" <<EOF
#!/usr/bin/env bash
PLUGIN_API="1"
PLUGIN_ID="${pname}"
PLUGIN_NAME='${esc_title}'
PLUGIN_DESC="自定义快捷工具插件"
PLUGIN_KEY="${pkey}"

plugin_status() {
  echo "就绪"
}

plugin_menu() {
  sb_info "欢迎使用自定义工具插件: \${PLUGIN_NAME}"
  # 在此处调用你的自定义脚本或交互逻辑
}
EOF
          ;;
      esac
      chmod 700 "$dst"
      sb_ok "已创建模板插件: $dst"
      local ed="${EDITOR:-$(command -v nano 2>/dev/null || command -v vi 2>/dev/null || true)}"
      if [[ -n "$ed" ]]; then
        read -r -p "是否立即用 ${ed} 打开编辑? [Y/n]: " yn || return 0
        if [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]]; then
          "$ed" "$dst" || true
          if _sb_validate_plugin_file "$dst"; then
            sb_sync_all || true
          else
            sb_warn "语法校验未通过，请修复后再运行 sb --sync"
          fi
        fi
      fi
      ;;
    4)
      local pname="" title="" esc_title="" pkey="" cmd_str="" dst=""
      read -r -p "插件英文标识 (如 tool-speedtest): " pname || return 0
      pname="$(_sb_trim "$pname")"
      [[ "$pname" =~ ^[A-Za-z0-9_-]+$ ]] || { sb_err "仅允许字母、数字、横杠和下划线"; return 1; }
      dst="$SBOX_PLUGINS_CUSTOM/${pname}.sh"
      [[ ! -f "$dst" ]] || { sb_err "插件已存在: $dst"; return 1; }
      read -r -p "插件中文名称 (如 网络测速): " title || return 0
      title="$(_sb_trim "$title")"
      title="${title:-$pname}"
      esc_title="${title//\'/\'\\\'\'}"
      read -r -p "主菜单 1~2 位字母快捷键 (如 sp，直接回车则只在插件管理内运行): " pkey || return 0
      pkey="$(_sb_trim "$pkey" | tr '[:upper:]' '[:lower:]')"
      [[ -z "$pkey" || "$pkey" =~ ^[a-z]{1,2}$ ]] || { sb_warn "快捷键需为 1~2 位字母，已留空"; pkey=""; }
      read -r -p "请输入要执行的完整命令 (如 bash <(curl -fsSL https://...)): " cmd_str || return 0
      cmd_str="$(_sb_trim "$cmd_str")"
      [[ -n "$cmd_str" ]] || { sb_err "命令不能为空"; return 1; }

      # 使用单引号安全写入执行命令与标题，避免生成期变量提前展开或注入
      local escaped_cmd
      escaped_cmd="${cmd_str//\'/\'\\\'\'}"
      cat > "$dst" <<EOF
#!/usr/bin/env bash
PLUGIN_API="1"
PLUGIN_ID="${pname}"
PLUGIN_NAME='${esc_title}'
PLUGIN_DESC="外部命令 / 第三方工具封装插件"
PLUGIN_KEY="${pkey}"

plugin_status() {
  echo "外部工具 (按需运行)"
}

plugin_menu() {
  local run_cmd='${escaped_cmd}'
  echo ""
  sb_info "即将运行外部工具 [\${PLUGIN_NAME}]："
  printf '  %s%s%s\n' "\$DIM" "\$run_cmd" "\$R"
  local yn=""
  read -r -p "确认开始运行? [Y/n]: " yn || return 0
  if [[ -z "\$yn" || "\$yn" =~ ^[Yy]\$ ]]; then
    bash -c "\$run_cmd" || sb_warn "命令执行退出码非 0"
    _sb_pause
  fi
}
EOF
      chmod 700 "$dst"
      if _sb_validate_plugin_file "$dst"; then
        sb_ok "已封装工具插件: $dst"
        if [[ -n "$pkey" ]]; then
          sb_info "下次回到主菜单直接敲 [${pkey}] 即可一键运行！"
        else
          sb_info "以后在 [4] 插件管理中选中本插件即可一键运行。"
        fi
      fi
      ;;
    0|"") return 0 ;;
    *) sb_warn "无效输入" ;;
  esac
}

_SBOX_OFFICIAL_CATALOG=(
  "sub-httpd:内置订阅直链服务"
  "argo:Argo 隧道与优选管理"
  "vwarp:赛风出口 / 可选 WARP"
  "route-preset:AI 与流媒体快捷分流"
  "bbr-tune:BBR + FQ 网络加速"
)

# 统一管理单个已安装插件（推荐/自定义共用一套体验，交互型插件回车默认直接打开菜单）
_sb_manage_installed_plugin() {
  local kind="$1" pid="$2" pf="$3"
  [[ -f "$pf" ]] || { sb_warn "插件文件不存在: $pf"; return 0; }

  _sb_plugin_load "$pf"
  local pnm="$PLUGIN_NAME" pdesc="$PLUGIN_DESC" def_k="$PLUGIN_KEY" has_menu=0
  declare -F plugin_menu >/dev/null 2>&1 && has_menu=1
  _sb_plugin_reset

  local eff_k st_b key_desc kind_label
  eff_k="$(sb_plugin_effective_key "$pid" "$def_k")"
  if [[ "$kind" == "official" ]]; then
    kind_label="推荐插件"
    [[ -n "$pdesc" ]] || pdesc="$(_sb_official_detail "$pid")"
  else
    kind_label="自定义插件"
  fi
  sb_plugin_is_enabled "$pid" "$kind" && st_b="${GREEN}已启用${R}" || st_b="${YELLOW}已停用${R}"
  if [[ "$has_menu" -eq 1 ]]; then
    [[ -n "$eff_k" ]] && key_desc="支持在主面板盲敲 [${eff_k}] 一步直达" || key_desc="在插件管理内打开（可设置盲敲快捷键）"
  else
    key_desc="后台自动生效插件（无交互菜单）"
  fi

  _sb_print_plugin_card "$pid" "$pnm" "$kind_label" "$st_b" "$pdesc" "$key_desc" "$pf"

  local op="" act=""
  if [[ "$kind" == "official" ]]; then
    printf '  [1] 进入插件菜单(默认)  [2] 启用/禁用  [3] 自定义快捷键  [4] 一键卸载  [0] 返回\n'
    read -r -p "请选择 [0-4，回车默认进入菜单]: " act || return 0
    act="$(_sb_trim "$act")"
    [[ -z "$act" ]] && act="1"
    case "$act" in
      1) op="menu" ;; 2) op="toggle" ;; 3) op="key" ;; 4) op="uninstall" ;; 0) return 0 ;;
      *) sb_warn "无效输入"; return 0 ;;
    esac
  elif [[ "$has_menu" -eq 1 ]]; then
    printf '  [1] 进入插件菜单(默认)  [2] 启用/禁用  [3] 自定义快捷键  [4] 编辑源码  [5] 一键卸载  [0] 返回\n'
    read -r -p "请选择 [0-5，回车默认进入菜单]: " act || return 0
    act="$(_sb_trim "$act")"
    [[ -z "$act" ]] && act="1"
    case "$act" in
      1) op="menu" ;; 2) op="toggle" ;; 3) op="key" ;; 4) op="edit" ;; 5) op="uninstall" ;; 0) return 0 ;;
      *) sb_warn "无效输入"; return 0 ;;
    esac
  else
    printf '  [1] 启用/禁用  [2] 编辑源码  [3] 一键卸载  [0] 返回\n'
    read -r -p "请选择 [0-3，回车返回]: " act || return 0
    act="$(_sb_trim "$act")"
    [[ -z "$act" || "$act" == "0" ]] && return 0
    case "$act" in
      1) op="toggle" ;; 2) op="edit" ;; 3) op="uninstall" ;;
      *) sb_warn "无效输入"; return 0 ;;
    esac
  fi

  case "$op" in
    menu) sb_plugin_run_menu_by_file "$pf" || true ;;
    toggle) sb_plugin_toggle "$pid" "$kind" && (sb_sync_all || true) ;;
    key) sb_plugin_set_key_menu "$pid" "$def_k" || true ;;
    edit)
      local ed="${EDITOR:-$(command -v nano 2>/dev/null || command -v vi 2>/dev/null || true)}"
      if [[ -n "$ed" ]]; then
        "$ed" "$pf" || true
        if _sb_validate_plugin_file "$pf"; then
          sb_sync_all || true
        fi
      else
        sb_warn "未找到 nano/vi 编辑器，文件位于: $pf"
      fi
      ;;
    uninstall)
      local yn=""
      if [[ "$kind" == "official" ]]; then
        read -r -p "确认一键卸载推荐插件 [${pid}]? [y/N]: " yn || return 0
        if [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
          sb_plugin_uninstall_official "$pid" || true
          sb_sync_all || true
        fi
      else
        read -r -p "确认一键卸载并删除自定义插件 [${pid}]? [y/N]: " yn || return 0
        if [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
          _sb_plugin_load "$pf"
          declare -F plugin_uninstall >/dev/null 2>&1 && (plugin_uninstall || true)
          _sb_plugin_reset
          rm -f "$pf"
          sb_set --arg id "$pid" '.plugins.disabled = ((.plugins.disabled // []) - [$id]) | .plugins.keys = ((.plugins.keys // {}) | del(.[$id]))'
          sb_ok "已卸载并删除自定义插件: ${pid}"
          sb_info "清理提醒：若该插件曾自行安装过额外系统包，可按需运行 apt autoremove 清理不再需要的残留包。"
          sb_sync_all || true
        fi
      fi
      ;;
  esac
}

_sb_pm_handle_official_index() {
  local idx="$1"
  if [[ "$idx" -lt 1 || "$idx" -gt "${#_SBOX_OFFICIAL_CATALOG[@]}" ]]; then
    sb_warn "无效编号"
    return 0
  fi
  local item="${_SBOX_OFFICIAL_CATALOG[$((idx - 1))]}"
  local pid="${item%%:*}" pdesc="${item#*:}"
  local pf="$SBOX_PLUGINS_OFFICIAL/${pid}.sh"
  if [[ -f "$pf" ]]; then
    _sb_manage_installed_plugin official "$pid" "$pf"
  else
    _sb_print_plugin_card "$pid" "$pdesc" "推荐插件" "${DIM}未安装${R}" "$(_sb_official_detail "$pid")" "安装后可在 [4] 插件管理中打开"
    local yn=""
    read -r -p "确认安装推荐插件 [${pid}]? [Y/n]: " yn || return 0
    if [[ -z "$yn" || "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
      if sb_plugin_install_official "$pid"; then
        sb_sync_all || true
      fi
    fi
  fi
}

# ---- [4] -> [1] 推荐插件（纯数字 1..5） ----
_sb_pm_recommended_menu() {
  while true; do
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                   ✨ 推荐插件\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    local idx=1 item pid pdesc st extra_st dw sp
    for item in "${_SBOX_OFFICIAL_CATALOG[@]}"; do
      pid="${item%%:*}"; pdesc="${item#*:}"
      extra_st=""
      if [[ -f "$SBOX_PLUGINS_OFFICIAL/${pid}.sh" ]]; then
        if sb_plugin_is_enabled "$pid" official; then
          _sb_plugin_load "$SBOX_PLUGINS_OFFICIAL/${pid}.sh"
          declare -F plugin_status >/dev/null 2>&1 && extra_st="$(plugin_status 2>/dev/null | head -n 1 || true)"
          _sb_plugin_reset
          [[ -n "$extra_st" ]] && st="${GREEN}已启用${R} · ${extra_st}" || st="${GREEN}已启用${R}"
        else
          st="${YELLOW}已安装(停用)${R}"
        fi
      else
        st="${DIM}未安装${R}"
      fi
      dw="$(_sb_display_width "$pdesc")"
      sp=$((22 - dw)); [[ "$sp" -lt 2 ]] && sp=2
      printf '  %s[%d]%s %-13s %s%s%s%*s%s\n' "$CYAN" "$idx" "$R" "$pid" "$DIM" "$pdesc" "$R" "$sp" "" "$st"
      idx=$((idx + 1))
    done
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  %s[0]%s 返回\n' "$CYAN" "$R"
    local sel=""
    read -r -p "请选择 [0-${#_SBOX_OFFICIAL_CATALOG[@]}，回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    [[ -z "$sel" || "$sel" == "0" ]] && return 0
    if [[ "$sel" =~ ^[0-9]+$ && "$sel" -ge 1 && "$sel" -le "${#_SBOX_OFFICIAL_CATALOG[@]}" ]]; then
      _sb_pm_handle_official_index "$sel"
    else
      sb_warn "无效编号: $sel"
    fi
  done
}

# ---- [4] -> [2] 自定义插件（纯数字：[1] 新增插件，[2].. 已装自定义插件） ----
_sb_pm_custom_menu() {
  while true; do
    local custom_files=() f
    shopt -s nullglob
    for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do
      custom_files+=("$f")
    done
    shopt -u nullglob

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                  🛠️  自定义插件\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  %s[1]%s 新增插件      %s网址拉取 / 本地导入 / 生成模板 / 封装外部脚本%s\n' "$GREEN" "$R" "$DIM" "$R"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  %s【本机自定义插件】%s %s(%s)%s\n' "$BOLD" "$R" "$DIM" "$SBOX_PLUGINS_CUSTOM" "$R"
    if [[ ${#custom_files[@]} -eq 0 ]]; then
      printf '    %s(暂无自定义插件，输入 1 即可新增)%s\n' "$DIM" "$R"
    else
      local idx=2 st extra_st dw sp
      for f in "${custom_files[@]}"; do
        _sb_plugin_load "$f"
        extra_st=""
        if sb_plugin_is_enabled "$PLUGIN_REG_ID" custom; then
          declare -F plugin_status >/dev/null 2>&1 && extra_st="$(plugin_status 2>/dev/null | head -n 1 || true)"
          [[ -n "$extra_st" ]] && st="${GREEN}已启用${R} · ${extra_st}" || st="${GREEN}已启用${R}"
        else
          st="${YELLOW}已停用${R}"
        fi
        dw="$(_sb_display_width "$PLUGIN_NAME")"
        sp=$((20 - dw)); [[ "$sp" -lt 2 ]] && sp=2
        printf '  %s[%d]%s %s%*s%s%s%s  %s\n' "$CYAN" "$idx" "$R" "$PLUGIN_NAME" "$sp" "" "$DIM" "($PLUGIN_REG_ID)" "$R" "$st"
        idx=$((idx + 1))
      done
      _sb_plugin_reset
    fi
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  %s[0]%s 返回\n' "$CYAN" "$R"
    local max_sel=$(( ${#custom_files[@]} + 1 ))
    local sel=""
    read -r -p "请选择 [0-${max_sel}，回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    [[ -z "$sel" || "$sel" == "0" ]] && return 0
    if [[ "$sel" == "1" ]]; then
      sb_plugin_add_custom_menu || true
    elif [[ "$sel" =~ ^[0-9]+$ && "$sel" -ge 2 && "$sel" -le "$max_sel" ]]; then
      local cf="${custom_files[$((sel - 2))]}"
      _sb_manage_installed_plugin custom "$(basename "$cf" .sh)" "$cf"
    else
      sb_warn "无效编号: $sel"
    fi
  done
}

# 收集本机全部已安装插件（先推荐后自定义），每行 "kind|id|file"
_sb_collect_all_installed_plugins() {
  local f
  shopt -s nullglob
  for f in "$SBOX_PLUGINS_OFFICIAL"/*.sh; do
    printf 'official|%s|%s\n' "$(basename "$f" .sh)" "$f"
  done
  for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do
    printf 'custom|%s|%s\n' "$(basename "$f" .sh)" "$f"
  done
  shopt -u nullglob
}

# ---- [4] -> [3] 已安装插件（集中展示全部已装推荐 + 自定义插件，纯数字 1..N） ----
_sb_pm_installed_menu() {
  while true; do
    local rows=() line
    while IFS= read -r line; do
      [[ -n "$line" ]] && rows+=("$line")
    done < <(_sb_collect_all_installed_plugins)

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                  📦 已安装插件\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    if [[ ${#rows[@]} -eq 0 ]]; then
      printf '  %s(本机暂未安装任何插件，可返回选 [1] 推荐插件 或 [2] 自定义插件 新增)%s\n' "$DIM" "$R"
    else
      local idx=1 kind pid pf st extra_st tag_lbl dw sp
      for line in "${rows[@]}"; do
        IFS='|' read -r kind pid pf <<< "$line"
        _sb_plugin_load "$pf"
        extra_st=""
        if sb_plugin_is_enabled "$pid" "$kind"; then
          declare -F plugin_status >/dev/null 2>&1 && extra_st="$(plugin_status 2>/dev/null | head -n 1 || true)"
          [[ -n "$extra_st" ]] && st="${GREEN}已启用${R} · ${extra_st}" || st="${GREEN}已启用${R}"
        else
          st="${YELLOW}已停用${R}"
        fi
        [[ "$kind" == "official" ]] && tag_lbl="推荐" || tag_lbl="自定义"
        dw="$(_sb_display_width "$PLUGIN_NAME")"
        sp=$((16 - dw)); [[ "$sp" -lt 2 ]] && sp=2
        printf '  %s[%d]%s %s%*s%s[%s]%s  %s\n' "$CYAN" "$idx" "$R" "$PLUGIN_NAME" "$sp" "" "$DIM" "$tag_lbl" "$R" "$st"
        idx=$((idx + 1))
      done
      _sb_plugin_reset
    fi
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  %s[0]%s 返回\n' "$CYAN" "$R"
    local sel=""
    read -r -p "请选择 [0-${#rows[@]}，回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    [[ -z "$sel" || "$sel" == "0" ]] && return 0
    if [[ "$sel" =~ ^[0-9]+$ && "$sel" -ge 1 && "$sel" -le "${#rows[@]}" ]]; then
      local kind pid pf
      IFS='|' read -r kind pid pf <<< "${rows[$((sel - 1))]}"
      _sb_manage_installed_plugin "$kind" "$pid" "$pf"
    else
      sb_warn "无效编号: $sel"
    fi
  done
}

# ---- [4] 插件管理总入口（纯数字 1/2/3，同时支持 11..15 / 21.. / 31.. 快捷直跳） ----
sb_plugin_manager_menu() {
  while true; do
    local off_total="${#_SBOX_OFFICIAL_CATALOG[@]}" off_inst=0 cust_inst=0 f
    shopt -s nullglob
    for f in "$SBOX_PLUGINS_OFFICIAL"/*.sh; do off_inst=$((off_inst + 1)); done
    for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do cust_inst=$((cust_inst + 1)); done
    shopt -u nullglob
    local all_inst=$((off_inst + cust_inst))

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                    🧩 插件管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    _sb_menu_row "1" "$CYAN" "推荐插件"   "浏览与安装推荐插件（共 ${off_total} 个 · 已装 ${off_inst} 个）" 1
    _sb_menu_row "2" "$CYAN" "自定义插件" "新增或管理自定义插件（已装 ${cust_inst} 个）" 1
    _sb_menu_row "3" "$CYAN" "已安装插件" "集中管理本机全部已装插件（共 ${all_inst} 个）" 1
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    _sb_menu_row "0" "$CYAN" "返回" "" 1
    printf '%s========================================================%s\n' "$CYAN" "$R"

    local sel=""
    read -r -p "请选择 [0-3，回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    [[ -z "$sel" || "$sel" == "0" ]] && return 0

    case "$sel" in
      1) _sb_pm_recommended_menu ;;
      2) _sb_pm_custom_menu ;;
      3) _sb_pm_installed_menu ;;
      1[1-9])
        _sb_pm_handle_official_index "${sel#1}"
        ;;
      21)
        sb_plugin_add_custom_menu || true
        ;;
      2[2-9])
        local cfiles=() cf_idx=$(( ${sel#2} - 2 ))
        shopt -s nullglob
        for f in "$SBOX_PLUGINS_CUSTOM"/*.sh; do cfiles+=("$f"); done
        shopt -u nullglob
        if [[ "$cf_idx" -ge 0 && "$cf_idx" -lt "${#cfiles[@]}" ]]; then
          _sb_manage_installed_plugin custom "$(basename "${cfiles[$cf_idx]}" .sh)" "${cfiles[$cf_idx]}"
        else
          sb_warn "未找到对应自定义插件: $sel"
        fi
        ;;
      3[1-9])
        local irows=() iline i_idx=$(( ${sel#3} - 1 ))
        while IFS= read -r iline; do [[ -n "$iline" ]] && irows+=("$iline"); done < <(_sb_collect_all_installed_plugins)
        if [[ "$i_idx" -ge 0 && "$i_idx" -lt "${#irows[@]}" ]]; then
          local kind pid pf
          IFS='|' read -r kind pid pf <<< "${irows[$i_idx]}"
          _sb_manage_installed_plugin "$kind" "$pid" "$pf"
        else
          sb_warn "未找到对应已安装插件: $sel"
        fi
        ;;
      *) sb_warn "无效输入: $sel" ;;
    esac
  done
}
