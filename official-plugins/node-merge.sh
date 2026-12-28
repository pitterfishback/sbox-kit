#!/usr/bin/env bash
# official-plugins/node-merge.sh - 外部节点聚合插件（现 sb2 通用版：优选 IP / 显隐 / 批量连通性实测）
PLUGIN_API="1"
PLUGIN_ID="node-merge"
PLUGIN_NAME="节点聚合"
PLUGIN_DESC="把其他服务器（如落地机/伪家宽）的节点合并进本机订阅统一管理，支持一键换外部优选地址、显隐开关与批量测速。"
PLUGIN_KEY="e"

EXTRA_JSON="${SBOX_DATA_DIR}/extra-nodes.json"

_nm_ensure_file() {
  if [[ ! -f "$EXTRA_JSON" ]]; then
    local tmp
    tmp="$(mktemp "$SBOX_DATA_DIR/.extra.XXXXXX")"
    cat > "$tmp" <<'EOF'
{
  "enabled": true,
  "argo_default_host": "",
  "argo_server": "",
  "nodes": []
}
EOF
    sb_atomic_write "$tmp" "$EXTRA_JSON" 600
  fi
}

_nm_get() {
  _nm_ensure_file
  "$JQ_BIN" -r "($1) // empty" "$EXTRA_JSON" 2>/dev/null || printf '%s' "${2:-}"
}

_nm_set() {
  _nm_ensure_file
  local tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.extra.XXXXXX")"
  if "$JQ_BIN" "$@" "$EXTRA_JSON" > "$tmp" && "$JQ_BIN" empty "$tmp" 2>/dev/null; then
    sb_atomic_write "$tmp" "$EXTRA_JSON" 600
  else
    rm -f "$tmp"
    sb_err "更新 extra-nodes.json 失败"
    return 1
  fi
}

plugin_status() {
  _nm_ensure_file
  local en cnt
  en="$(_nm_get '.enabled' 'true')"
  cnt="$("$JQ_BIN" '(.nodes // []) | length' "$EXTRA_JSON" 2>/dev/null || echo 0)"
  if [[ "$en" == "true" ]]; then
    printf '%s已启 %s 个外部节点%s\n' "$GREEN" "$cnt" "$R"
  else
    printf '%s已隐藏 (%s 个外部节点)%s\n' "$YELLOW" "$cnt" "$R"
  fi
}

plugin_install() {
  _nm_ensure_file
  sb_info "外部节点配置文件位于: $EXTRA_JSON (600)"
}

plugin_uninstall() {
  local force="${1:-0}"
  if [[ "$force" == "1" ]]; then
    rm -f "$EXTRA_JSON"
    return 0
  fi
  if [[ -f "$EXTRA_JSON" ]]; then
    local yn=""
    read -r -p "是否一并删除外部节点数据文件 ${EXTRA_JSON}? [y/N]: " yn || true
    if [[ "$yn" =~ ^[Yy]$ ]]; then
      rm -f "$EXTRA_JSON"
      sb_ok "已删除外部节点数据文件"
    else
      sb_info "已保留数据文件 ${EXTRA_JSON}（日后重装可直接复用）"
    fi
  fi
}

# 将启用的外部节点（并同步替换其中 Argo 优选地址）追加进 nodes.json，打上 _extra: true 标签
plugin_patch_sub() {
  local work="$1"
  [[ -f "$EXTRA_JSON" && -f "$work/nodes.json" ]] || return 0
  local en
  en="$(_nm_get '.enabled' 'true')"
  [[ "$en" == "true" ]] || return 0

  local tmp="$work/nodes.merge.json"
  "$JQ_BIN" --slurpfile ex "$EXTRA_JSON" '
    . as $orig |
    ($ex[0]) as $e |
    ($e.argo_server // "") as $asrv |
    (($e.nodes // []) | map(
      . + {_extra: true}
      | if ($asrv != "" and .type == "vmess" and (.tls // false) == true) then .server = $asrv else . end
    )) as $extra_nodes |
    $orig + $extra_nodes
  ' "$work/nodes.json" > "$tmp" && mv "$tmp" "$work/nodes.json"
}

_nm_set_argo_server() {
  local nv
  nv="$(_sb_trim "${1:-}")"
  sb_validate_host "$nv" || { sb_err "无效的 IP 或域名: $nv"; return 1; }
  _nm_set --arg s "$nv" '.argo_server = $s' || return 1
  sb_render_subscriptions || true
  sb_ok "外部节点 Argo 优选地址已更新为: ${nv}（订阅已自动刷新）"
}

_nm_test_nodes() {
  _nm_ensure_file
  local tmp_nodes
  tmp_nodes="$(mktemp /tmp/.nm-probe.XXXXXX)"
  "$JQ_BIN" '
    (.argo_server // "") as $asrv |
    (.nodes // []) | map(
      if ($asrv != "" and .type == "vmess" and (.tls // false) == true) then .server = $asrv else . end
    )
  ' "$EXTRA_JSON" > "$tmp_nodes"
  echo ""
  sb_info "正在并发实测全部外部节点连通性与出口 IP..."
  sb_probe_nodes_json "$tmp_nodes" 10821 || true
  rm -f "$tmp_nodes"
}

plugin_menu() {
  _nm_ensure_file
  # 兼容 sb2 --test 与 sb2 <优选IP|域名> 一行直达
  if [[ "${1:-}" == "--test" ]]; then
    _nm_test_nodes
    return $?
  fi
  if [[ -n "${1:-}" && "${1:-}" != -* ]]; then
    _nm_set_argo_server "$1"
    return $?
  fi

  while true; do
    local en cnt srv def
    en="$(_nm_get '.enabled' 'true')"
    cnt="$("$JQ_BIN" '(.nodes // []) | length' "$EXTRA_JSON" 2>/dev/null || echo 0)"
    srv="$(_nm_get '.argo_server' '未设置')"
    def="$(_nm_get '.argo_default_host' '未设置')"
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '              🏡 外部节点聚合 & 优选管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  挂载状态   : %s\n' "$([[ "$en" == "true" ]] && echo "${GREEN}已启用 (${cnt} 节点)${R}" || echo "${YELLOW}已隐藏 (${cnt} 节点)${R}")"
    printf '  Argo 优选  : %s  %s(默认: %s)%s\n' "$srv" "$DIM" "$def" "$R"
    printf '  数据文件   : %s\n' "$EXTRA_JSON"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  [1] 更换外部 Argo 优选 IP / 域名（自动刷订阅）\n'
    printf '  [2] 恢复默认域名 (%s)\n' "$def"
    printf '  [3] 实测全部 %s 个外部节点连通性与出口 IP\n' "$cnt"
    printf '  [4] %s外部节点（自动刷新订阅）\n' "$([[ "$en" == "true" ]] && echo '暂时隐藏' || echo '重新开启')"
    printf '  [5] 查看已挂载外部节点列表\n'
    printf '  [0] 返回\n'
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"

    local sel=""
    read -r -p "请选择 [0-5, 回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        local nv=""
        read -r -p "输入新的优选 IP 或域名（留空取消）: " nv || continue
        nv="$(_sb_trim "$nv")"
        if [[ -n "$nv" ]]; then
          _nm_set_argo_server "$nv" || true
        fi
        ;;
      2)
        if [[ -n "$def" && "$def" != "未设置" ]]; then
          _nm_set_argo_server "$def" || true
        else
          sb_warn "未设置默认域名"
        fi
        ;;
      3)
        _nm_test_nodes || true
        _sb_pause
        ;;
      4)
        local nxt="false"
        [[ "$en" != "true" ]] && nxt="true"
        _nm_set --argjson v "$nxt" '.enabled = $v'
        sb_render_subscriptions || true
        sb_ok "已切换为: $([[ "$nxt" == "true" ]] && echo '启用' || echo '隐藏')外部节点"
        ;;
      5)
        echo ""
        "$JQ_BIN" -r '.nodes[] | "  - \(.name)  [\(.type)]  \(.server):\(.port)"' "$EXTRA_JSON" 2>/dev/null || true
        _sb_pause
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
