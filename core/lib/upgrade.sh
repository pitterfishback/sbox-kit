#!/usr/bin/env bash
# sbox-kit core/lib/upgrade.sh - 核心 sing-box 与所有已启插件统一安全校验回滚升级

sb_singbox_current_ver() {
  if [[ -x "$SING_BOX_BIN" ]]; then
    "$SING_BOX_BIN" version 2>/dev/null | awk '/sing-box version/{print $3; exit}'
  else
    echo "未安装"
  fi
}

sb_install_singbox_version() {
  local ver="$1"
  ver="${ver#v}"
  local arch url tmpdir tarf new_bin
  arch="$(sb_arch)" || return 1
  url="https://github.com/SagerNet/sing-box/releases/download/v${ver}/sing-box-${ver}-linux-${arch}.tar.gz"
  tmpdir="$(mktemp -d /tmp/.sbox-up-sb.XXXXXX)"
  trap "rm -rf '${tmpdir}'; trap - RETURN" RETURN

  sb_info "下载官方 sing-box v${ver} (${arch})..."
  sb_download "$url" "$tmpdir/sb.tar.gz" || return 1
  tar -xzf "$tmpdir/sb.tar.gz" -C "$tmpdir" || { sb_err "解压 sing-box 失败"; return 1; }
  new_bin="$(find "$tmpdir" -maxdepth 2 -type f -name 'sing-box' | head -n 1)"
  [[ -n "$new_bin" && -f "$new_bin" ]] || { sb_err "压缩包内未找到 sing-box 程序文件"; return 1; }
  chmod 755 "$new_bin"

  if ! "$new_bin" version >/dev/null 2>&1; then
    sb_err "下载的 sing-box 无法执行，已中止！"
    return 1
  fi

  # 如存在现役配置，升级前必先用新内核预检配置兼容性
  if [[ -f "$SBOX_CONFIG" ]]; then
    if ! "$new_bin" check -c "$SBOX_CONFIG" >/dev/null 2>&1; then
      sb_err "新版本 v${ver} 与现役 config.json 不兼容，已自动取消替换！"
      "$new_bin" check -c "$SBOX_CONFIG" >&2 || true
      return 1
    fi
  fi

  sb_backup_and_swap "$SING_BOX_BIN" "$new_bin"

  if systemctl list-unit-files sing-box.service 2>/dev/null | grep -q '^sing-box\.service'; then
    systemctl restart sing-box.service || true
    sleep 2
    if systemctl is-active --quiet sing-box.service 2>/dev/null; then
      sb_ok "sing-box 已安全升级至 v${ver} 并正常运行！"
    else
      sb_err "新版本启动异常，正在秒级回滚至旧版本..."
      if sb_rollback_bin "$SING_BOX_BIN"; then
        systemctl restart sing-box.service || true
        sb_warn "已回滚至旧版 sing-box ($(sb_singbox_current_ver))！"
      fi
      return 1
    fi
  else
    sb_ok "sing-box v${ver} 已安装就绪"
  fi
}

sb_upgrade_menu() {
  while true; do
    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '               ⬆️  内核与插件安全升级\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"

    local cur_ver lat_tag lat_ver
    cur_ver="$(sb_singbox_current_ver)"
    sb_info "正在查询 GitHub 官方最新版本..."
    lat_tag="$(sb_github_latest_tag 'SagerNet/sing-box')"
    lat_ver="${lat_tag#v}"

    printf '  sing-box 当前版本 : %s\n' "$cur_ver"
    printf '  sing-box 最新正式 : %s\n' "${lat_ver:-查询失败}"
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    printf '  [1] 升级/重装 sing-box 最新正式版 (%s)\n' "${lat_ver:-?}"
    printf '  [2] 指定版本号升级或降级 sing-box\n'
    printf '  [3] 检查并升级所有已启插件内核 (cloudflared / vwarp 等)\n'
    printf '  [4] 全部一起检查升级\n'
    printf '  [0] 返回\n'
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"

    local sel=""
    read -r -p "请选择 [0-4, 回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1)
        if [[ -n "$lat_ver" ]]; then
          sb_install_singbox_version "$lat_ver" || true
        else
          sb_err "未获取到最新版本号，请检查网络后重试。"
        fi
        _sb_pause
        ;;
      2)
        local target=""
        read -r -p "请输入目标版本号（如 1.14.11，留空取消）: " target || continue
        target="$(_sb_trim "$target")"
        if [[ -n "$target" ]]; then
          sb_install_singbox_version "$target" || true
          _sb_pause
        fi
        ;;
      3)
        sb_plugins_run_upgrades || true
        _sb_pause
        ;;
      4)
        if [[ -n "$lat_ver" && "$cur_ver" != "$lat_ver" ]]; then
          sb_install_singbox_version "$lat_ver" || true
        elif [[ -n "$lat_ver" ]]; then
          sb_ok "sing-box 已是最新 (${cur_ver})"
        else
          sb_warn "未获取到 sing-box 最新版本号，跳过内核检查"
        fi
        sb_plugins_run_upgrades || true
        _sb_pause
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
