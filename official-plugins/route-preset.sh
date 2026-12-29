#!/usr/bin/env bash
# official-plugins/route-preset.sh - 常用服务端快捷分流插件（AI / 流媒体 / 防送中 / 禁BT / 自定义域名）
PLUGIN_API="1"
PLUGIN_ID="route-preset"
PLUGIN_NAME="快捷分流"
PLUGIN_DESC="一键开关 AI、流媒体、谷歌分流（强走 IPv4）、屏蔽 BT 或自定义域名导流至本地代理（如赛风 :40000）。"
PLUGIN_KEY="r"

RP_META="${SBOX_DATA_DIR}/route-preset.json"

_rp_ensure_meta() {
  if [[ ! -f "$RP_META" ]]; then
    local sp tmp
    sp="$(sb_json_get "${SBOX_DATA_DIR}/vwarp.json" '.port' '40000')"
    sb_valid_port "$sp" || sp=40000
    tmp="$(mktemp "$SBOX_DATA_DIR/.rp.XXXXXX")"
    "$JQ_BIN" -n --argjson sp "$sp" '{socks_host:"127.0.0.1",socks_port:$sp,ai_mode:"off",stream_mode:"off",google_v4:false,block_bt:false,custom_socks_domains:[]}' > "$tmp"
    sb_atomic_write "$tmp" "$RP_META" 600
  fi
}

_rp_get() { _rp_ensure_meta; sb_json_get "$RP_META" "$1" "${2:-}"; }
_rp_set() { _rp_ensure_meta; sb_json_set "$RP_META" "$@"; }

_rp_mode_badge() {
  case "$1" in
    socks)     printf '%s走本地代理%s' "$GREEN" "$R" ;;
    ipv4_only) printf '%s强制 IPv4%s' "$CYAN" "$R" ;;
    *)         printf '%s关闭%s' "$DIM" "$R" ;;
  esac
}

_rp_check_socks_alive() {
  local shost sport
  shost="$(_rp_get '.socks_host' '127.0.0.1')"; sport="$(_rp_get '.socks_port' '40000')"
  if ! ss -tln 2>/dev/null | grep -E "[:.]${sport}[[:space:]]" >/dev/null; then
    sb_warn "未检测到 ${shost}:${sport} 在监听，请先在 [4] 插件管理启用「赛风/WARP」或其他本地代理！"
  fi
}

plugin_status() {
  _rp_ensure_meta
  local ai st gv bt cnt parts=()
  ai="$(_rp_get '.ai_mode' 'off')"; st="$(_rp_get '.stream_mode' 'off')"
  gv="$(_rp_get '.google_v4' 'false')"; bt="$(_rp_get '.block_bt' 'false')"
  cnt="$("$JQ_BIN" '(.custom_socks_domains // []) | length' "$RP_META" 2>/dev/null || echo 0)"
  [[ "$ai" != "off" ]] && parts+=("AI:$([[ "$ai" == "socks" ]] && echo 代理 || echo V4)")
  [[ "$st" != "off" ]] && parts+=("流媒体:$([[ "$st" == "socks" ]] && echo 代理 || echo V4)")
  [[ "$gv" == "true" ]] && parts+=("谷歌V4")
  [[ "$bt" == "true" ]] && parts+=("禁BT")
  [[ "$cnt" -gt 0 ]] && parts+=("自定${cnt}域")
  if [[ ${#parts[@]} -eq 0 ]]; then
    printf '未开启规则\n'
  else
    local out="${parts[0]}" i
    for ((i = 1; i < ${#parts[@]}; i++)); do out="${out} · ${parts[$i]}"; done
    printf '%s\n' "$out"
  fi
}

plugin_install() { _rp_ensure_meta; }

plugin_uninstall() {
  local force="${1:-0}"
  [[ "$force" == "1" ]] && { rm -f "$RP_META"; return 0; }
  if [[ -f "$RP_META" ]]; then
    local yn=""
    read -r -p "是否一并删除快捷分流配置 ${RP_META}? [y/N]: " yn || true
    [[ "$(_sb_trim "$yn")" =~ ^[Yy]$ ]] && rm -f "$RP_META"
  fi
}

plugin_patch_config() {
  local cfg="$1"
  [[ -f "$RP_META" ]] || return 0
  local tmp="${cfg}.rp.$$"
  "$JQ_BIN" --slurpfile rpfile "$RP_META" '
    ($rpfile[0]) as $rp |
    ($rp.socks_host // "127.0.0.1") as $sh | (($rp.socks_port // 40000) | tonumber) as $sp |
    ($rp.ai_mode // "off") as $ai | ($rp.stream_mode // "off") as $st |
    ($rp.google_v4 // false) as $gv | ($rp.block_bt // false) as $bt |
    ($rp.custom_socks_domains // []) as $cd |

    ["openai.com","chatgpt.com","oaistatic.com","oaiusercontent.com","anthropic.com","claude.ai",
     "gemini.google.com","generativelanguage.googleapis.com","aistudio.google.com","perplexity.ai","x.ai","grok.com"] as $ai_doms |
    ["netflix.com","nflxvideo.net","nflximg.net","nflxso.net","disneyplus.com","disney-plus.net","hulu.com",
     "hbomax.com","max.com","primevideo.com","tiktokv.com","tiktokcdn.com","bahamut.com.tw","gamer.com.tw","abema.tv","dmm.co.jp"] as $st_doms |
    ["google.com","googleapis.com","gstatic.com","googleusercontent.com","youtube.com","googlevideo.com","ytimg.com","ggpht.com"] as $g_doms |

    (
      (if $bt then [{ protocol: "bittorrent", action: "reject" }] else [] end)
      + (if $gv then [{ domain_suffix: $g_doms, action: "resolve", strategy: "ipv4_only" }] else [] end)
      + (if $ai == "socks" then [{ domain_suffix: $ai_doms, outbound: "preset-socks" }]
         elif $ai == "ipv4_only" then [{ domain_suffix: $ai_doms, action: "resolve", strategy: "ipv4_only" }] else [] end)
      + (if $st == "socks" then [{ domain_suffix: $st_doms, outbound: "preset-socks" }]
         elif $st == "ipv4_only" then [{ domain_suffix: $st_doms, action: "resolve", strategy: "ipv4_only" }] else [] end)
      + (if ($cd | length) > 0 then [{ domain_suffix: $cd, outbound: "preset-socks" }] else [] end)
    ) as $new_rules |
    (($ai == "socks") or ($st == "socks") or (($cd | length) > 0)) as $need_socks |

    (if $need_socks then
      .outbounds = ([.outbounds[] | select(.tag != "preset-socks")] + [{type:"socks",tag:"preset-socks",server:$sh,server_port:$sp,version:"5"}])
    else
      .outbounds = [.outbounds[] | select(.tag != "preset-socks")]
    end) |
    (if ($new_rules | length) > 0 then
      .route.rules = ([.route.rules[0]] + $new_rules + [.route.rules[1:][] | select((.outbound // "") != "preset-socks")])
    else . end)
  ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}

_rp_pick_tri_mode() {
  local title="$1" key="$2" m="" val=""
  printf '  %s 分流方式：\n' "$title"
  printf '    %s[1]%s 走本地代理  %s（需先在 [4] 插件管理 启用「赛风/WARP」）%s\n' "$CYAN" "$R" "$DIM" "$R"
  printf '    %s[2]%s 强制 IPv4   %s（本机直出 IPv4，适合 IPv6 被限/送中时用）%s\n' "$CYAN" "$R" "$DIM" "$R"
  printf '    %s[3]%s 关闭\n' "$CYAN" "$R"
  read -r -p "  请选择 [1-3，回车取消]: " m || return 0
  case "$(_sb_trim "$m")" in
    1) val="socks" ;; 2) val="ipv4_only" ;; 3) val="off" ;; *) return 0 ;;
  esac
  _rp_set --arg k "$key" --arg v "$val" '.[$k] = $v'
  sb_apply_config || true
  [[ "$val" == "socks" ]] && _rp_check_socks_alive
}

plugin_menu() {
  _rp_ensure_meta
  while true; do
    local shost sport ai st gv bt cnt
    shost="$(_rp_get '.socks_host' '127.0.0.1')"; sport="$(_rp_get '.socks_port' '40000')"
    ai="$(_rp_get '.ai_mode' 'off')"; st="$(_rp_get '.stream_mode' 'off')"
    gv="$(_rp_get '.google_v4' 'false')"; bt="$(_rp_get '.block_bt' 'false')"
    cnt="$("$JQ_BIN" '(.custom_socks_domains // []) | length' "$RP_META" 2>/dev/null || echo 0)"

    sb_plugin_header "本地出口 : ${shost}:${sport}  |  已启规则: $(plugin_status)"
    sb_menu_row "1" "$CYAN" "AI 分流"    "$(_rp_mode_badge "$ai") ${DIM}(OpenAI / Claude / Gemini / Grok)${R}" 12
    sb_menu_row "2" "$CYAN" "流媒体分流" "$(_rp_mode_badge "$st") ${DIM}(Netflix / Disney+ / TikTok / 巴哈)${R}" 12
    sb_menu_row "3" "$CYAN" "谷歌分流"   "$([[ "$gv" == "true" ]] && echo "${GREEN}已开启${R}" || echo "${DIM}关闭${R}") ${DIM}(Google / YouTube 强走 IPv4)${R}" 12
    sb_menu_row "4" "$CYAN" "屏蔽 BT"    "$([[ "$bt" == "true" ]] && echo "${GREEN}已开启${R}" || echo "${DIM}关闭${R}") ${DIM}(阻断 BT 防商家 DMCA 封机)${R}" 12
    sb_menu_row "5" "$CYAN" "自定义域名" "已添 ${cnt} 个域名走本地代理（增删 / 改出口端口）" 12
    sb_plugin_footer_render

    local sel="" rc=0
    read -r -p "请选择 [回车返回]: " sel || return 0
    sel="$(_sb_trim "$sel")"
    case "$sel" in
      1) _rp_pick_tri_mode "AI 网站" "ai_mode" ;;
      2) _rp_pick_tri_mode "流媒体" "stream_mode" ;;
      3) local nxt="true"; [[ "$gv" == "true" ]] && nxt="false"; _rp_set --argjson v "$nxt" '.google_v4 = $v'; sb_apply_config || true ;;
      4) local nxt="true"; [[ "$bt" == "true" ]] && nxt="false"; _rp_set --argjson v "$nxt" '.block_bt = $v'; sb_apply_config || true ;;
      5)
        printf '  当前自定义域名：'
        [[ "$cnt" -eq 0 ]] && echo "无" || "$JQ_BIN" -r '.custom_socks_domains | join(", ")' "$RP_META"
        printf '  [1] 添加域名  [2] 删除域名  [3] 清空  [4] 改代理地址端口(%s:%s)  [0] 返回\n' "$shost" "$sport"
        local sub="" d="" doms="" nh="" np=""
        read -r -p "  选择 [0-4]: " sub || continue
        case "$(_sb_trim "$sub")" in
          1)
            read -r -p "  输入域名后缀（空格隔开）: " doms || continue
            local added=0
            for d in $doms; do
              d="$(_sb_trim "$d" | tr '[:upper:]' '[:lower:]')"
              sb_validate_host "$d" && { _rp_set --arg d "$d" '.custom_socks_domains = ((.custom_socks_domains // []) + [$d] | unique)'; added=1; }
            done
            [[ "$added" -eq 1 ]] && { sb_apply_config || true; _rp_check_socks_alive; }
            ;;
          2)
            read -r -p "  输入要删除的域名: " d || continue
            d="$(_sb_trim "$d" | tr '[:upper:]' '[:lower:]')"
            [[ -n "$d" ]] && { _rp_set --arg d "$d" '.custom_socks_domains = ((.custom_socks_domains // []) - [$d])'; sb_apply_config || true; }
            ;;
          3) _rp_set '.custom_socks_domains = []'; sb_apply_config || true ;;
          4)
            read -r -p "  代理主机 (当前 ${shost}，回车不改): " nh || continue
            read -r -p "  代理端口 (当前 ${sport}，回车不改): " np || continue
            nh="$(_sb_trim "$nh")"; np="$(_sb_trim "$np")"
            [[ -n "$nh" ]] && sb_validate_host "$nh" && _rp_set --arg h "$nh" '.socks_host = $h'
            [[ -n "$np" ]] && sb_valid_port "$np" && _rp_set --argjson p "$np" '.socks_port = $p'
            sb_apply_config || true
            ;;
        esac
        ;;
      0|"") return 0 ;;
      *)
        sb_plugin_footer_handle "$sel" || rc=$?
        [[ "$rc" -eq 99 ]] && return 0
        [[ "$rc" -eq 1 ]] && sb_warn "无效输入"
        ;;
    esac
  done
}
