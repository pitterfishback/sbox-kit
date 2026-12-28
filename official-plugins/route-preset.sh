#!/usr/bin/env bash
# official-plugins/route-preset.sh - 常用服务端快捷分流插件（AI / 流媒体 / 防送中 / 禁BT / 自定义域名）
PLUGIN_API="1"
PLUGIN_ID="route-preset"
PLUGIN_NAME="快捷分流"
PLUGIN_DESC="一键开关 AI、流媒体、Google 防送中、屏蔽 BT 或自定义域名导流至本地代理（如赛风 :40000）或 IPv4，免手写规则。"
PLUGIN_KEY="r"

RP_META="${SBOX_DATA_DIR}/route-preset.json"

_rp_default_socks_port() {
  if [[ -f "${SBOX_DATA_DIR}/vwarp.json" ]]; then
    local vp
    vp="$("$JQ_BIN" -r '.port // empty' "${SBOX_DATA_DIR}/vwarp.json" 2>/dev/null || true)"
    if [[ -n "$vp" ]] && sb_valid_port "$vp"; then
      printf '%s' "$vp"
      return 0
    fi
  fi
  printf '40000'
}

_rp_ensure_meta() {
  if [[ ! -f "$RP_META" ]]; then
    local sp tmp
    sp="$(_rp_default_socks_port)"
    tmp="$(mktemp "$SBOX_DATA_DIR/.rp.XXXXXX")"
    "$JQ_BIN" -n --argjson sp "$sp" '{
      socks_host: "127.0.0.1",
      socks_port: $sp,
      ai_mode: "off",
      stream_mode: "off",
      google_v4: false,
      block_bt: false,
      custom_socks_domains: []
    }' > "$tmp"
    sb_atomic_write "$tmp" "$RP_META" 600
  fi
}

_rp_get() {
  _rp_ensure_meta
  "$JQ_BIN" -r "($1) // empty" "$RP_META" 2>/dev/null || printf '%s' "${2:-}"
}

_rp_set() {
  _rp_ensure_meta
  local tmp
  tmp="$(mktemp "$SBOX_DATA_DIR/.rp.XXXXXX")"
  if "$JQ_BIN" "$@" "$RP_META" > "$tmp" && "$JQ_BIN" empty "$tmp" 2>/dev/null; then
    sb_atomic_write "$tmp" "$RP_META" 600
  else
    rm -f "$tmp"
    sb_err "更新 route-preset.json 失败"
    return 1
  fi
}

_rp_mode_badge() {
  case "$1" in
    socks)     printf '%s走本地代理%s' "$GREEN" "$R" ;;
    ipv4_only) printf '%s强制 IPv4%s' "$CYAN" "$R" ;;
    *)         printf '%s关闭%s' "$DIM" "$R" ;;
  esac
}

_rp_check_socks_alive() {
  local shost sport
  shost="$(_rp_get '.socks_host' '127.0.0.1')"
  sport="$(_rp_get '.socks_port' '40000')"
  if ! ss -tln 2>/dev/null | grep -E "[:.]${sport}[[:space:]]" >/dev/null; then
    sb_warn "提醒：当前未检测到 ${shost}:${sport} 在监听，请确保已安装并运行「赛风 / WARP」插件或其他本地 SOCKS5 代理！"
  fi
}

plugin_status() {
  _rp_ensure_meta
  local ai st gv bt cnt parts=()
  ai="$(_rp_get '.ai_mode' 'off')"
  st="$(_rp_get '.stream_mode' 'off')"
  gv="$(_rp_get '.google_v4' 'false')"
  bt="$(_rp_get '.block_bt' 'false')"
  cnt="$("$JQ_BIN" '(.custom_socks_domains // []) | length' "$RP_META" 2>/dev/null || echo 0)"
  [[ "$ai" != "off" ]] && parts+=("AI:$([[ "$ai" == "socks" ]] && echo '代理' || echo 'V4')")
  [[ "$st" != "off" ]] && parts+=("流媒体:$([[ "$st" == "socks" ]] && echo '代理' || echo 'V4')")
  [[ "$gv" == "true" ]] && parts+=("防送中")
  [[ "$bt" == "true" ]] && parts+=("禁BT")
  [[ "$cnt" -gt 0 ]] && parts+=("自定${cnt}域")
  if [[ ${#parts[@]} -eq 0 ]]; then
    printf '未开启规则 (按 r 配置)\n'
  else
    local out="${parts[0]}" i
    for ((i = 1; i < ${#parts[@]}; i++)); do out="${out} · ${parts[$i]}"; done
    printf '%s\n' "$out"
  fi
}

plugin_install() {
  _rp_ensure_meta
  sb_info "快捷分流插件已就绪，进入主菜单按 [r] 即可一键开关 AI / 流媒体 / 防送中 / 屏蔽 BT 规则。"
}

plugin_uninstall() {
  local force="${1:-0}"
  if [[ "$force" == "1" ]]; then
    rm -f "$RP_META"
    return 0
  fi
  if [[ -f "$RP_META" ]]; then
    local yn=""
    read -r -p "是否一并删除快捷分流配置文件 ${RP_META}? [y/N]: " yn || true
    if [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]]; then
      rm -f "$RP_META"
      sb_ok "已删除快捷分流配置"
    else
      sb_info "已保留配置文件 ${RP_META}（日后重装可复用）"
    fi
  fi
}

# 将用户勾选的快捷分流规则幂等注入 config.json（全用 sing-box 1.11+ 现代规则动作）
plugin_patch_config() {
  local cfg="$1"
  [[ -f "$RP_META" ]] || return 0

  local tmp="${cfg}.rp.$$"
  "$JQ_BIN" --slurpfile rpfile "$RP_META" '
    ($rpfile[0]) as $rp |
    ($rp.socks_host // "127.0.0.1") as $sh |
    (($rp.socks_port // 40000) | tonumber) as $sp |
    ($rp.ai_mode // "off") as $ai |
    ($rp.stream_mode // "off") as $st |
    ($rp.google_v4 // false) as $gv |
    ($rp.block_bt // false) as $bt |
    ($rp.custom_socks_domains // []) as $cd |

    ["openai.com","chatgpt.com","oaistatic.com","oaiusercontent.com",
     "anthropic.com","claude.ai","gemini.google.com",
     "generativelanguage.googleapis.com","aistudio.google.com",
     "perplexity.ai","x.ai","grok.com"] as $ai_doms |

    ["netflix.com","nflxvideo.net","nflximg.net","nflxso.net",
     "disneyplus.com","disney-plus.net","hulu.com","hbomax.com","max.com",
     "primevideo.com","tiktokv.com","tiktokcdn.com",
     "bahamut.com.tw","gamer.com.tw","abema.tv","dmm.co.jp"] as $st_doms |

    ["google.com","googleapis.com","gstatic.com","googleusercontent.com",
     "youtube.com","googlevideo.com","ytimg.com","ggpht.com"] as $g_doms |

    (
      (if $bt then [{ protocol: "bittorrent", action: "reject" }] else [] end)
      + (if $gv then [{ domain_suffix: $g_doms, action: "resolve", strategy: "ipv4_only" }] else [] end)
      + (if $ai == "socks" then [{ domain_suffix: $ai_doms, outbound: "preset-socks" }]
         elif $ai == "ipv4_only" then [{ domain_suffix: $ai_doms, action: "resolve", strategy: "ipv4_only" }]
         else [] end)
      + (if $st == "socks" then [{ domain_suffix: $st_doms, outbound: "preset-socks" }]
         elif $st == "ipv4_only" then [{ domain_suffix: $st_doms, action: "resolve", strategy: "ipv4_only" }]
         else [] end)
      + (if ($cd | length) > 0 then [{ domain_suffix: $cd, outbound: "preset-socks" }] else [] end)
    ) as $new_rules |

    (($ai == "socks") or ($st == "socks") or (($cd | length) > 0)) as $need_socks |

    (if $need_socks then
      .outbounds = ([.outbounds[] | select(.tag != "preset-socks")] + [{
        type: "socks",
        tag: "preset-socks",
        server: $sh,
        server_port: $sp,
        version: "5"
      }])
    else
      .outbounds = [.outbounds[] | select(.tag != "preset-socks")]
    end) |

    (if ($new_rules | length) > 0 then
      .route.rules = (
        [.route.rules[0]]
        + $new_rules
        + [.route.rules[1:][] | select((.outbound // "") != "preset-socks")]
      )
    else . end)
  ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}

_rp_pick_tri_mode() {
  local title="$1" key="$2"
  printf '  %s 目标出口：\n' "$title"
  printf '    [1] 走本地代理 (%s:%s)\n' "$(_rp_get '.socks_host' '127.0.0.1')" "$(_rp_get '.socks_port' '40000')"
  printf '    [2] 强制 IPv4 直连 (防 IPv6 不可用/送中)\n'
  printf '    [3] 关闭该项分流\n'
  local m="" val=""
  read -r -p "  请选择 [1-3，回车取消]: " m || return 0
  m="$(_sb_trim "$m")"
  case "$m" in
    1) val="socks" ;;
    2) val="ipv4_only" ;;
    3) val="off" ;;
    "") return 0 ;;
    *) sb_warn "无效选择"; return 0 ;;
  esac
  _rp_set --arg k "$key" --arg v "$val" '.[$k] = $v'
  sb_apply_config || true
  [[ "$val" == "socks" ]] && _rp_check_socks_alive
}

plugin_menu() {
  _rp_ensure_meta
  while true; do
    local shost sport ai st gv bt cnt
    shost="$(_rp_get '.socks_host' '127.0.0.1')"
    sport="$(_rp_get '.socks_port' '40000')"
    ai="$(_rp_get '.ai_mode' 'off')"
    st="$(_rp_get '.stream_mode' 'off')"
    gv="$(_rp_get '.google_v4' 'false')"
    bt="$(_rp_get '.block_bt' 'false')"
    cnt="$("$JQ_BIN" '(.custom_socks_domains // []) | length' "$RP_META" 2>/dev/null || echo 0)"

    echo ""
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '                   🧭 快捷分流管理\n'
    printf '%s========================================================%s\n' "$CYAN" "$R"
    printf '  本地代理出口 : %s:%s\n' "$shost" "$sport"
    printf '  [1] AI 网站分流       (OpenAI/Claude/Gemini) : %s\n' "$(_rp_mode_badge "$ai")"
    printf '  [2] 流媒体分流        (Netflix/Disney+/TikTok): %s\n' "$(_rp_mode_badge "$st")"
    printf '  [3] Google 防送中     (Google/YouTube 强 V4) : %s\n' "$([[ "$gv" == "true" ]] && echo "${GREEN}已开启${R}" || echo "${DIM}关闭${R}")"
    printf '  [4] 屏蔽 BT 流量      (防商家 DMCA 投诉)     : %s\n' "$([[ "$bt" == "true" ]] && echo "${GREEN}已开启${R}" || echo "${DIM}关闭${R}")"
    printf '  [5] 自定义代理域名    (当前已添 %s 个域名)   \n' "$cnt"
    printf '  [6] 修改本地 SOCKS5 代理地址与端口\n'
    printf '  [0] 返回\n'
    printf '%s--------------------------------------------------------%s\n' "$DIM" "$R"
    local sel=""
    read -r -p "请选择 [0-6, 回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1) _rp_pick_tri_mode "AI 网站" "ai_mode" ;;
      2) _rp_pick_tri_mode "流媒体" "stream_mode" ;;
      3)
        local nxt="true"
        [[ "$gv" == "true" ]] && nxt="false"
        _rp_set --argjson v "$nxt" '.google_v4 = $v'
        sb_apply_config || true
        ;;
      4)
        local nxt="true"
        [[ "$bt" == "true" ]] && nxt="false"
        _rp_set --argjson v "$nxt" '.block_bt = $v'
        sb_apply_config || true
        ;;
      5)
        echo ""
        printf '  当前自定义走本地代理的域名后缀：\n'
        if [[ "$cnt" -eq 0 ]]; then
          printf '    %s(暂无)%s\n' "$DIM" "$R"
        else
          "$JQ_BIN" -r '.custom_socks_domains[] | "    - " + .' "$RP_META"
        fi
        printf '  [1] 添加域名（多个用空格隔开，如 example.jp dmm.co.jp）\n'
        printf '  [2] 删除单个域名   [3] 清空全部   [0] 返回\n'
        local sub="" doms="" d=""
        read -r -p "  请选择 [0-3]: " sub || continue
        sub="$(_sb_trim "$sub")"
        case "$sub" in
          1)
            read -r -p "  输入域名后缀（空格隔开）: " doms || continue
            local added_any=0
            for d in $doms; do
              d="$(_sb_trim "$d" | tr '[:upper:]' '[:lower:]')"
              if sb_validate_host "$d"; then
                _rp_set --arg d "$d" '.custom_socks_domains = ((.custom_socks_domains // []) + [$d] | unique)'
                added_any=1
              else
                sb_warn "跳过无效域名: $d"
              fi
            done
            if [[ "$added_any" -eq 1 ]]; then
              sb_apply_config || true
              _rp_check_socks_alive
            fi
            ;;
          2)
            read -r -p "  输入要删除的域名: " d || continue
            d="$(_sb_trim "$d" | tr '[:upper:]' '[:lower:]')"
            [[ -n "$d" ]] || continue
            _rp_set --arg d "$d" '.custom_socks_domains = ((.custom_socks_domains // []) - [$d])'
            sb_apply_config || true
            ;;
          3)
            _rp_set '.custom_socks_domains = []'
            sb_apply_config || true
            sb_ok "已清空自定义代理域名"
            ;;
        esac
        ;;
      6)
        local nh="" np=""
        read -r -p "本地代理主机 (当前 ${shost}，回车不改): " nh || continue
        nh="$(_sb_trim "$nh")"
        read -r -p "本地代理端口 (当前 ${sport}，回车不改): " np || continue
        np="$(_sb_trim "$np")"
        if [[ -n "$nh" ]]; then
          sb_validate_host "$nh" || { sb_err "主机地址无效"; continue; }
          _rp_set --arg h "$nh" '.socks_host = $h'
        fi
        if [[ -n "$np" ]]; then
          sb_valid_port "$np" || { sb_err "端口无效 (需 1~65535)"; continue; }
          _rp_set --argjson p "$np" '.socks_port = $p'
        fi
        sb_apply_config || true
        ;;
      0|"") return 0 ;;
      *) sb_warn "无效输入" ;;
    esac
  done
}
