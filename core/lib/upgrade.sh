#!/usr/bin/env bash
# sbox-kit core/lib/upgrade.sh - 统一升级管理（sing-box 正式/预览版 + 本脚本自更新 + 插件内核）

sb_singbox_current_ver() {
  if [[ -x "$SING_BOX_BIN" ]]; then
    "$SING_BOX_BIN" version 2>/dev/null | awk '/sing-box version/{print $3; exit}'
  else
    echo "未安装"
  fi
}

sb_singbox_latest_prerelease() {
  curl -fsSL --connect-timeout 8 --max-time 15 "https://api.github.com/repos/SagerNet/sing-box/releases?per_page=10" 2>/dev/null \
    | "$JQ_BIN" -r '[.[] | select(.prerelease == true)][0].tag_name // empty' 2>/dev/null || true
}

sb_remote_script_ver() {
  curl -fsSL --connect-timeout 8 --max-time 12 "${SBOX_REPO_RAW}/core/lib/common.sh" 2>/dev/null \
    | awk -F'"' '/^SBOX_VERSION=/{print $2; exit}' || true
}

sb_install_singbox_version() {
  local ver="${1#v}" arch url tmpdir new_bin
  arch="$(sb_arch)" || return 1
  url="https://github.com/SagerNet/sing-box/releases/download/v${ver}/sing-box-${ver}-linux-${arch}.tar.gz"
  tmpdir="$(mktemp -d /tmp/.sbox-up-sb.XXXXXX)"
  trap "rm -rf '${tmpdir}'; trap - RETURN" RETURN

  sb_info "下载官方 sing-box v${ver} (${arch})..."
  sb_download "$url" "$tmpdir/sb.tar.gz" || return 1
  tar -xzf "$tmpdir/sb.tar.gz" -C "$tmpdir" || { sb_err "解压 sing-box 失败"; return 1; }
  new_bin="$(find "$tmpdir" -maxdepth 2 -type f -name 'sing-box' | head -n 1)"
  [[ -n "$new_bin" && -f "$new_bin" ]] || { sb_err "压缩包内未找到 sing-box"; return 1; }
  chmod 755 "$new_bin"
  "$new_bin" version >/dev/null 2>&1 || { sb_err "下载的 sing-box 无法执行"; return 1; }

  if [[ -f "$SBOX_CONFIG" ]] && ! "$new_bin" check -c "$SBOX_CONFIG" >/dev/null 2>&1; then
    sb_err "新版本 v${ver} 与当前配置不兼容，已自动取消替换！"
    "$new_bin" check -c "$SBOX_CONFIG" >&2 || true
    return 1
  fi

  sb_backup_and_swap "$SING_BOX_BIN" "$new_bin"
  if systemctl list-unit-files sing-box.service 2>/dev/null | grep -q '^sing-box\.service'; then
    systemctl restart sing-box.service || true
    sleep 2
    if systemctl is-active --quiet sing-box.service 2>/dev/null; then
      sb_ok "sing-box 已安全升级至 v${ver} 并正常运行"
    else
      sb_err "新版本启动异常，正在秒级回滚至旧版本..."
      sb_rollback_bin "$SING_BOX_BIN" && systemctl restart sing-box.service || true
      sb_warn "已回滚至旧版 sing-box ($(sb_singbox_current_ver))"
      return 1
    fi
  else
    sb_ok "sing-box v${ver} 已安装就绪"
  fi
}

# 本脚本无损自更新（先下载校验全部脚本语法，绝不碰 profile.json、data 与自定义插件）
sb_self_upgrade() {
  local tmpdir f rel
  tmpdir="$(mktemp -d /tmp/.sbox-selfup.XXXXXX)"
  trap "rm -rf '${tmpdir}'; trap - RETURN" RETURN

  sb_info "正在从仓库拉取最新 sbox-kit 核心与推荐插件脚本..."
  mkdir -p "$tmpdir/bin" "$tmpdir/lib" "$tmpdir/official-plugins-cache"
  sb_download "${SBOX_REPO_RAW}/core/bin/sbox-kit" "$tmpdir/bin/sbox-kit" || return 1
  for f in common.sh plugin.sh config.sh sub.sh upgrade.sh; do
    sb_download "${SBOX_REPO_RAW}/core/lib/${f}" "$tmpdir/lib/${f}" || return 1
  done
  for f in sub-httpd.sh argo.sh vwarp.sh route-preset.sh bbr-tune.sh caddy-sub.sh; do
    sb_download "${SBOX_REPO_RAW}/official-plugins/${f}" "$tmpdir/official-plugins-cache/${f}" || true
  done

  for f in "$tmpdir/bin/sbox-kit" "$tmpdir/lib"/*.sh "$tmpdir/official-plugins-cache"/*.sh; do
    [[ -f "$f" ]] || continue
    if ! bash -n "$f" 2>/dev/null; then
      sb_err "下载脚本语法校验失败 ($(basename "$f"))，已中止更新！"
      return 1
    fi
  done

  cp -f "$tmpdir/bin/sbox-kit" "$SBOX_CORE_DIR/bin/sbox-kit" && chmod 755 "$SBOX_CORE_DIR/bin/sbox-kit"
  cp -f "$tmpdir/lib"/*.sh "$SBOX_CORE_DIR/lib/" && chmod 644 "$SBOX_CORE_DIR/lib"/*.sh
  cp -f "$tmpdir/official-plugins-cache"/*.sh "$SBOX_CORE_DIR/official-plugins-cache/" 2>/dev/null || true

  # 仅刷新已安装的推荐插件脚本，绝不触碰 plugins/custom 与数据文件
  local pf bn
  shopt -s nullglob
  for pf in "$SBOX_PLUGINS_OFFICIAL"/*.sh; do
    bn="$(basename "$pf")"
    if [[ -f "$SBOX_CORE_DIR/official-plugins-cache/$bn" ]]; then
      cp -f "$SBOX_CORE_DIR/official-plugins-cache/$bn" "$pf" && chmod 700 "$pf"
    fi
  done
  shopt -u nullglob
  sb_ok "sbox-kit 脚本已更新完成（配置与自定义插件均保留），请重新输入 sb 生效最新界面！"
}

_sb_singbox_upgrade_submenu() {
  local cur_sb="$1" lat_sb="$2" pre_sb="$3"
  local has_bak=0
  [[ -f "$SBOX_BAK_DIR/sing-box.bak" ]] && has_bak=1
  while true; do
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                   sing-box 升级\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  当前版本 : %s\n' "$cur_sb"
    printf '  最新正式 : %s  |  最新预览 : %s\n' "${lat_sb:-查询失败}" "${pre_sb:-无}"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    sb_menu_row "1" "$CYAN" "最新正式版" "升级到稳定正式版 (${lat_sb:-查询失败})" 14
    sb_menu_row "2" "$CYAN" "最新预览版" "尝鲜最新 beta/alpha 版 (${pre_sb:-无})" 14
    sb_menu_row "3" "$CYAN" "指定版本"   "手动输入版本号（支持升/降级，如 1.11.0）" 14
    [[ "$has_bak" -eq 1 ]] && sb_menu_row "4" "$YELLOW" "回退上一版" "一键恢复上次升级前的本地备份内核" 14
    sb_menu_row "0" "$CYAN" "返回"       "" 14
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    local sub="" target="" yn=""
    read -r -p "请选择 [回车返回]: " sub || return 0
    case "$(_sb_trim "$sub")" in
      1)
        [[ -n "$lat_sb" ]] && (sb_install_singbox_version "$lat_sb" || true) || sb_err "未获取到最新正式版"
        _sb_pause; return 0
        ;;
      2)
        [[ -n "$pre_sb" ]] && (sb_install_singbox_version "$pre_sb" || true) || sb_err "未获取到最新预览版"
        _sb_pause; return 0
        ;;
      3)
        read -r -p "输入目标版本号（如 1.11.0，留空取消）: " target || continue
        target="$(_sb_trim "$target")"
        if [[ -n "$target" ]]; then
          sb_install_singbox_version "$target" || true
          _sb_pause; return 0
        fi
        ;;
      4)
        [[ "$has_bak" -eq 1 ]] || { sb_warn "暂无可回退的本地备份内核"; continue; }
        read -r -p "确认回退到上次升级前的 sing-box 备份版本? [y/N]: " yn || continue
        if [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
          if sb_rollback_bin "$SING_BOX_BIN"; then
            systemctl restart sing-box.service || true; sleep 1
            sb_ok "已回退 sing-box 至 $(sb_singbox_current_ver)"
          else
            sb_err "回退失败，备份文件不可用。"
          fi
          _sb_pause; return 0
        fi
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}

sb_upgrade_menu() {
  while true; do
    sb_info "正在检测最新版本（sing-box / 本套件 / 插件）..."
    local cur_sb lat_tag lat_sb pre_tag pre_sb rem_kit
    cur_sb="$(sb_singbox_current_ver)"
    lat_tag="$(sb_github_latest_tag 'SagerNet/sing-box')"
    lat_sb="${lat_tag#v}"
    pre_tag="$(sb_singbox_latest_prerelease)"
    pre_sb="${pre_tag#v}"
    rem_kit="$(sb_remote_script_ver)"

    local sb_upd="" kit_line=""
    [[ -n "$lat_sb" && "$cur_sb" != "$lat_sb" ]] && sb_upd=" ${YELLOW}(有更新!)${R}"
    if [[ -n "$rem_kit" && "$SBOX_VERSION" != "$rem_kit" ]]; then
      kit_line="当前: v${SBOX_VERSION}  |  最新: v${rem_kit} ${YELLOW}(有更新!)${R}"
    elif [[ -n "$rem_kit" ]]; then
      kit_line="当前: v${SBOX_VERSION}  |  最新: v${rem_kit} (已是最新)"
    else
      kit_line="当前: v${SBOX_VERSION}  |  最新: 暂未获取到（仓库未公开或网络受限）"
    fi

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                   ⬆️  升级管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    sb_menu_row "1" "$CYAN" "sing-box 升级" "升级、尝鲜预览版、指定或回退内核版本" 15
    printf '      %s当前: %s  |  最新正式: %s%s%s  |  预览尝鲜: %s%s\n' \
      "$DIM" "$cur_sb" "${lat_sb:-查询失败}" "$R" "$sb_upd" "${pre_sb:-无}" "$R"
    echo ""
    sb_menu_row "2" "$CYAN" "本套件升级"    "更新 sbox-kit 核心与推荐插件（不动配置与自定义插件）" 15
    printf '      %s%s%s\n' "$DIM" "$kit_line" "$R"
    echo ""
    sb_menu_row "3" "$CYAN" "插件内核升级"  "检查并带回滚升级已装插件依赖（cloudflared / vwarp 等）" 15
    sb_menu_row "4" "$CYAN" "全部一键升级"  "按低内存串行依次升级全部组件（每步清缓存防爆内存）" 15
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    sb_menu_row "0" "$CYAN" "返回" "" 15
    printf '%s========================================================%s\n' "$CYAN" "$R"

    local sel=""
    read -r -p "请选择 [0-4，回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1) _sb_singbox_upgrade_submenu "$cur_sb" "$lat_sb" "$pre_sb" ;;
      2) sb_self_upgrade || true; _sb_pause ;;
      3) sb_plugins_run_upgrades || true; _sb_pause ;;
      4)
        # 严格低内存串行：每项升级自带 temp 目录清理，绝不并发占用双份 RAM/tmp
        if [[ -n "$lat_sb" && "$cur_sb" != "$lat_sb" ]]; then
          sb_install_singbox_version "$lat_sb" || true
        elif [[ -n "$lat_sb" ]]; then
          sb_ok "sing-box 已是最新 (${cur_sb})"
        fi
        sb_plugins_run_upgrades || true
        if [[ -n "$rem_kit" && "$SBOX_VERSION" != "$rem_kit" ]]; then
          sb_self_upgrade || true
        elif [[ -n "$rem_kit" ]]; then
          sb_ok "sbox-kit 套件已是最新 (v${SBOX_VERSION})"
        fi
        _sb_pause
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
