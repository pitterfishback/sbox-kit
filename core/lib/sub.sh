#!/usr/bin/env bash
# sbox-kit core/lib/sub.sh - 订阅渲染（Clash / 通用链接 / sing-box）、共享二维码输出与并发节点测速

# 共享 jq 片段：将统一节点对象转为 sing-box outbound（sbox.json 与测速共用，避免重复维护）
_SB_JQ_TO_OB='
  def to_ob($tag):
    if .type == "vless" then {
      type: "vless", tag: $tag, server: .server, server_port: (.port | tonumber),
      uuid: .uuid, flow: (.flow // "xtls-rprx-vision"),
      tls: {
        enabled: true, server_name: (.servername // "www.apple.com"),
        utls: { enabled: true, fingerprint: (.["client-fingerprint"] // "chrome") },
        reality: { enabled: true, public_key: .["reality-opts"]["public-key"], short_id: (.["reality-opts"]["short-id"] // "") }
      }
    }
    elif .type == "hysteria2" then {
      type: "hysteria2", tag: $tag, server: .server, server_port: (.port | tonumber),
      password: .password,
      up_mbps: ([((.up // "") | tostring | capture("(?<n>[0-9]+)").n | tonumber)][0] // 50),
      down_mbps: ([((.down // "") | tostring | capture("(?<n>[0-9]+)").n | tonumber)][0] // 100),
      tls: { enabled: true, server_name: (.sni // "www.bing.com"), insecure: (.["skip-cert-verify"] // true), alpn: ["h3"] }
    }
    elif .type == "tuic" then {
      type: "tuic", tag: $tag, server: .server, server_port: (.port | tonumber),
      uuid: .uuid, password: .password,
      congestion_control: (.["congestion-controller"] // "bbr"),
      udp_relay_mode: (.["udp-relay-mode"] // "native"),
      tls: { enabled: true, server_name: (.sni // "www.bing.com"), insecure: (.["skip-cert-verify"] // true), alpn: ["h3"] }
    }
    elif .type == "anytls" then {
      type: "anytls", tag: $tag, server: .server, server_port: (.port | tonumber),
      password: .password,
      tls: { enabled: true, server_name: (.sni // "www.bing.com"), insecure: (.["skip-cert-verify"] // true) }
    }
    elif .type == "vmess" then {
      type: "vmess", tag: $tag, server: .server, server_port: (.port | tonumber),
      uuid: .uuid, security: (.cipher // "auto"),
      tls: (if (.tls // false) then {
        enabled: true, server_name: (.servername // ""),
        utls: { enabled: true, fingerprint: (.["client-fingerprint"] // "chrome") }
      } else { enabled: false } end),
      transport: {
        type: "ws", path: (.["ws-opts"].path // "/"),
        headers: (if .["ws-opts"].headers.Host then { Host: .["ws-opts"].headers.Host } else {} end)
      }
    }
    else empty end;
'

# 将节点 JSON 数组渲染为 Clash/Mihomo proxies YAML 片段
sb_render_proxies_yaml() {
  local nodes_json="$1"
  "$JQ_BIN" -r '
    def q: tojson;
    .[] |
    "  - name: " + (.name | q),
    "    type: " + (.type | q),
    "    server: " + (.server | q),
    "    port: " + (.port | tostring),
    (if .type == "vless" then
      "    uuid: " + (.uuid | q),
      "    network: " + ((.network // "tcp") | q),
      "    tls: " + ((.tls // true) | tostring),
      "    udp: " + ((.udp // true) | tostring),
      (if .flow then "    flow: " + (.flow | q) else empty end),
      (if .servername then "    servername: " + (.servername | q) else empty end),
      (if .["client-fingerprint"] then "    client-fingerprint: " + (.["client-fingerprint"] | q) else empty end),
      (if .["reality-opts"] then
        "    reality-opts:",
        "      public-key: " + (.["reality-opts"]["public-key"] | q),
        "      short-id: " + ((.["reality-opts"]["short-id"] // "") | q)
      else empty end)
    elif .type == "hysteria2" then
      "    password: " + (.password | q),
      (if .up then "    up: " + (.up | q) else empty end),
      (if .down then "    down: " + (.down | q) else empty end),
      (if .sni then "    sni: " + (.sni | q) else empty end),
      "    skip-cert-verify: " + ((.["skip-cert-verify"] // true) | tostring),
      (if .alpn then "    alpn: [" + (.alpn | map(q) | join(", ")) + "]" else empty end)
    elif .type == "tuic" then
      "    uuid: " + (.uuid | q),
      "    password: " + (.password | q),
      "    version: " + ((.version // 5) | tostring),
      "    congestion-controller: " + ((.["congestion-controller"] // "bbr") | q),
      "    udp-relay-mode: " + ((.["udp-relay-mode"] // "native") | q),
      "    reduce-rtt: " + ((.["reduce-rtt"] // false) | tostring),
      (if .sni then "    sni: " + (.sni | q) else empty end),
      "    skip-cert-verify: " + ((.["skip-cert-verify"] // true) | tostring),
      (if .alpn then "    alpn: [" + (.alpn | map(q) | join(", ")) + "]" else empty end)
    elif .type == "anytls" then
      "    password: " + (.password | q),
      "    client-fingerprint: " + ((.["client-fingerprint"] // "chrome") | q),
      "    udp: " + ((.udp // true) | tostring),
      (if .sni then "    sni: " + (.sni | q) else empty end),
      "    skip-cert-verify: " + ((.["skip-cert-verify"] // true) | tostring)
    elif .type == "vmess" then
      "    uuid: " + (.uuid | q),
      "    alterId: " + ((.alterId // 0) | tostring),
      "    cipher: " + ((.cipher // "auto") | q),
      "    tls: " + ((.tls // false) | tostring),
      (if .servername then "    servername: " + (.servername | q) else empty end),
      (if .["client-fingerprint"] then "    client-fingerprint: " + (.["client-fingerprint"] | q) else empty end),
      "    network: " + ((.network // "ws") | q),
      (if .["ws-opts"] then
        "    ws-opts:",
        "      path: " + (.["ws-opts"].path | q),
        (if .["ws-opts"].headers.Host then
          "      headers:",
          "        Host: " + (.["ws-opts"].headers.Host | q)
        else empty end)
      else empty end)
    else empty end)
  ' "$nodes_json"
}

# 极简通用 Clash 订阅（不强写易冲突的 fake-ip/DoH，交给现代客户端原生处理）
_sb_render_default_clmi() {
  local nodes_json="$1" out_file="$2" names_yaml
  names_yaml="$("$JQ_BIN" -r '.[] | "      - " + (.name | tojson)' "$nodes_json")"
  {
    cat <<'EOF'
# Generated by sbox-kit (clean universal Clash subscription)
mixed-port: 7890
allow-lan: true
mode: rule
log-level: info
ipv6: true

proxies:
EOF
    sb_render_proxies_yaml "$nodes_json"
    cat <<EOF

proxy-groups:
  - name: "🚀 节点选择"
    type: select
    proxies:
      - "⚡ 自动优选"
${names_yaml}
      - DIRECT

  - name: "⚡ 自动优选"
    type: url-test
    url: https://cp.cloudflare.com/generate_204
    expected-status: 204
    interval: 300
    timeout: 3000
    tolerance: 80
    lazy: true
    proxies:
${names_yaml}

rules:
  - GEOIP,LAN,DIRECT,no-resolve
  - MATCH,🚀 节点选择
EOF
  } > "$out_file"
}

# 单次 jq 输出 "节点名<TAB>分享链接"
sb_render_named_links() {
  local nodes_json="$1"
  "$JQ_BIN" -r '
    def hostfmt: if (test(":") and (startswith("[") | not)) then "[" + . + "]" else . end;
    def to_uri:
      if .type == "vless" then
        "vless://" + .uuid + "@" + (.server | hostfmt) + ":" + (.port | tostring)
        + "?encryption=none&flow=" + (.flow // "xtls-rprx-vision")
        + "&security=reality&sni=" + ((.servername // "www.apple.com") | @uri)
        + "&fp=" + ((.["client-fingerprint"] // "chrome") | @uri)
        + "&pbk=" + ((.["reality-opts"]["public-key"] // "") | @uri)
        + "&sid=" + ((.["reality-opts"]["short-id"] // "") | @uri)
        + "&type=tcp#" + (.name | @uri)
      elif .type == "hysteria2" then
        "hysteria2://" + (.password | @uri) + "@" + (.server | hostfmt) + ":" + (.port | tostring)
        + "?sni=" + ((.sni // "www.bing.com") | @uri)
        + "&insecure=" + (if (.["skip-cert-verify"] // true) then "1" else "0" end)
        + "#" + (.name | @uri)
      elif .type == "tuic" then
        "tuic://" + .uuid + ":" + (.password | @uri) + "@" + (.server | hostfmt) + ":" + (.port | tostring)
        + "?congestion_control=" + (.["congestion-controller"] // "bbr")
        + "&alpn=h3&sni=" + ((.sni // "www.bing.com") | @uri)
        + "&udp_relay_mode=" + (.["udp-relay-mode"] // "native")
        + "&allow_insecure=" + (if (.["skip-cert-verify"] // true) then "1" else "0" end)
        + "#" + (.name | @uri)
      elif .type == "anytls" then
        "anytls://" + (.password | @uri) + "@" + (.server | hostfmt) + ":" + (.port | tostring)
        + "?sni=" + ((.sni // "www.bing.com") | @uri)
        + "&insecure=" + (if (.["skip-cert-verify"] // true) then "1" else "0" end)
        + "#" + (.name | @uri)
      elif .type == "vmess" then
        "vmess://" + (
          {
            v: "2", ps: .name, add: .server, port: (.port | tostring),
            id: .uuid, aid: ((.alterId // 0) | tostring), net: (.network // "ws"),
            type: "none", host: (.["ws-opts"].headers.Host // ""), path: (.["ws-opts"].path // "/"),
            tls: (if (.tls // false) then "tls" else "" end),
            sni: (.servername // ""), fp: (.["client-fingerprint"] // "chrome")
          } | tojson | @base64
        )
      else empty end;
    .[] | (.name | gsub("[\t\r\n]"; " ")) as $n | to_uri as $u | "\($n)\t\($u)"
  ' "$nodes_json"
}

_sb_render_v2ray_links() {
  local nodes_json="$1" links_file="$2" sub_file="$3"
  sb_render_named_links "$nodes_json" | cut -f2- > "$links_file"
  base64 -w 0 "$links_file" > "$sub_file"
}

_sb_render_sbox_client() {
  local nodes_json="$1" out_file="$2"
  "$JQ_BIN" "${_SB_JQ_TO_OB}"'
    (map(to_ob(.name))) as $nodes |
    ($nodes | map(.tag)) as $tags |
    {
      log: { level: "warn", timestamp: true },
      inbounds: [{ type: "mixed", tag: "mixed-in", listen: "127.0.0.1", listen_port: 7890 }],
      outbounds: (
        [
          { type: "selector", tag: "🚀 节点选择", outbounds: (["⚡ 自动优选"] + $tags + ["direct"]) },
          { type: "urltest", tag: "⚡ 自动优选", outbounds: $tags, url: "https://cp.cloudflare.com/generate_204", interval: "5m" }
        ] + $nodes + [{ type: "direct", tag: "direct" }]
      ),
      route: { rules: [{ ip_is_private: true, outbound: "direct" }], final: "🚀 节点选择" }
    }
  ' "$nodes_json" > "$out_file"
}

sb_build_base_nodes_json() {
  local out_json="$1"
  local domain v4_addr v6_addr node_stack skip_verify
  domain="$(sb_get '.host.domain' '')"
  v4_addr="$(sb_get '.host.v4_addr' '')"
  v6_addr="$(sb_get '.host.v6_addr' '')"
  node_stack="$(sb_get '.host.node_stack' 'v4_only')"
  [[ "$(sb_get '.certs.mode' 'self_signed')" == "custom" ]] && skip_verify="false" || skip_verify="true"

  [[ -n "$v4_addr" ]] || v4_addr="$(sb_detect_ip4)"
  [[ -n "$v6_addr" ]] || v6_addr="$(sb_detect_ip6)"

  local primary_addr="" primary_suf="" secondary_v4="" primary_is_v4="false"
  case "$node_stack" in
    v6_only)
      primary_addr="${v6_addr:-$domain}"; primary_suf=" · V6"; primary_is_v4="false"
      if [[ -z "$primary_addr" ]]; then
        sb_warn "未检测到可用 IPv6 地址，临时回落使用 IPv4 生成节点"
        primary_addr="$v4_addr"; primary_suf=" · V4"; primary_is_v4="true"
      fi
      ;;
    dual)
      if [[ -n "$domain" ]]; then
        primary_addr="$domain"
        if [[ -n "$v6_addr" && -n "$v4_addr" && "$domain" != "$v4_addr" ]]; then
          primary_suf=" · V6"; secondary_v4="$v4_addr"
        elif [[ -z "$v6_addr" ]]; then
          primary_is_v4="true"
        fi
      elif [[ -n "$v6_addr" && -n "$v4_addr" ]]; then
        primary_addr="$v6_addr"; primary_suf=" · V6"; secondary_v4="$v4_addr"
      elif [[ -n "$v6_addr" ]]; then
        primary_addr="$v6_addr"; primary_suf=" · V6"
      else
        primary_addr="$v4_addr"; primary_suf=" · V4"; primary_is_v4="true"
      fi
      ;;
    *) # v4_only
      primary_addr="${v4_addr:-$domain}"; primary_suf=" · V4"; primary_is_v4="true"
      if [[ -z "$primary_addr" ]]; then
        sb_warn "未检测到可用 IPv4 地址，临时回落使用 IPv6 生成节点"
        primary_addr="$v6_addr"; primary_suf=" · V6"; primary_is_v4="false"
      fi
      ;;
  esac

  "$JQ_BIN" \
    --arg paddr "$primary_addr" --arg psuf "$primary_suf" \
    --arg v4addr "$secondary_v4" --argjson piv4 "$primary_is_v4" \
    --argjson skip "$skip_verify" '
    . as $p |
    ($p.auth.uuid) as $uuid |
    ($p.auth.password) as $pwd |
    ($p.certs.sni // "www.bing.com") as $csni |
    ($p.host.is_nat // false) as $is_nat |
    def port_of($obj; $is_v4):
      if ($is_nat and $is_v4) then (($obj.ext_port // $obj.port) | tonumber) else ($obj.port | tonumber) end;

    def make_set($addr; $suf; $is_v4):
      [
        (if ($p.protocols.hy2.enabled // false) then {
          name: ("⚡ Hy2" + $suf), type: "hysteria2", server: $addr,
          port: port_of($p.protocols.hy2; $is_v4), password: $pwd,
          up: ((($p.protocols.hy2.up_mbps // 120) | tostring) + " Mbps"),
          down: ((($p.protocols.hy2.down_mbps // 200) | tostring) + " Mbps"),
          sni: $csni, "skip-cert-verify": $skip, alpn: ["h3"],
          _proto: "hy2", _stack: (if $is_v4 then "v4" else "v6" end)
        } else empty end),

        (if ($p.protocols.vless.enabled // false) then {
          name: ("🛡️ VLESS" + $suf), type: "vless", server: $addr,
          port: port_of($p.protocols.vless; $is_v4), uuid: $uuid,
          network: "tcp", tls: true, udp: true, flow: "xtls-rprx-vision",
          servername: ($p.protocols.vless.sni // "www.apple.com"),
          "client-fingerprint": "chrome",
          "reality-opts": {
            "public-key": $p.auth.reality_public_key,
            "short-id": ($p.auth.reality_short_id // "")
          },
          _proto: "vless", _stack: (if $is_v4 then "v4" else "v6" end)
        } else empty end),

        (if ($p.protocols.anytls.enabled // false) then {
          name: ("🔒 AnyTLS" + $suf), type: "anytls", server: $addr,
          port: port_of($p.protocols.anytls; $is_v4), password: $pwd,
          "client-fingerprint": "chrome", udp: true, sni: $csni, "skip-cert-verify": $skip,
          _proto: "anytls", _stack: (if $is_v4 then "v4" else "v6" end)
        } else empty end),

        (if ($p.protocols.tuic5.enabled // false) then {
          name: ("🚀 TUIC5" + $suf), type: "tuic", server: $addr,
          port: port_of($p.protocols.tuic5; $is_v4), uuid: $uuid, password: $pwd,
          version: 5, "congestion-controller": "bbr", "udp-relay-mode": "native",
          "reduce-rtt": false, sni: $csni, "skip-cert-verify": $skip, alpn: ["h3"],
          _proto: "tuic5", _stack: (if $is_v4 then "v4" else "v6" end)
        } else empty end),

        (if ($p.protocols.vmess.enabled // false) then {
          name: ("🌐 VMess" + $suf), type: "vmess", server: $addr,
          port: port_of($p.protocols.vmess; $is_v4), uuid: $uuid,
          alterId: 0, cipher: "auto", tls: false, network: "ws",
          "ws-opts": { path: ($p.protocols.vmess.ws_path // ("/" + $uuid + "-vm")) },
          _proto: "vmess_plain", _stack: (if $is_v4 then "v4" else "v6" end)
        } else empty end)
      ];

    (if $paddr != "" then make_set($paddr; $psuf; $piv4) else [] end)
    + (if $v4addr != "" then make_set($v4addr; " · V4"; true) else [] end)
  ' "$SBOX_PROFILE" > "$out_json"
}

sb_render_subscriptions() {
  [[ -f "$SBOX_PROFILE" ]] || { sb_err "未找到 $SBOX_PROFILE"; return 1; }
  sb_ensure_dirs

  local tok sub_dir work
  tok="$(sb_get '.subscription.token')"
  if [[ -z "$tok" ]]; then
    tok="$(sb_rand_hex 8)"
    sb_set --arg t "$tok" '.subscription.token = $t'
  fi
  sub_dir="$SBOX_SUB_PUBLIC_DIR/$tok"
  mkdir -p "$sub_dir"; chmod 755 "$sub_dir"

  work="$(mktemp -d /tmp/.sbox-sub.XXXXXX)"
  trap "rm -rf '${work}'; trap - RETURN" RETURN

  sb_build_base_nodes_json "$work/nodes.json"
  sb_plugins_patch_sub "$work"

  sb_atomic_write "$work/nodes.json" "$SBOX_DATA_DIR/rendered-nodes.json" 600
  cp -f "$SBOX_DATA_DIR/rendered-nodes.json" "$work/nodes.json"

  local has_fl has_v2 has_sb
  has_fl="$("$JQ_BIN" -r 'if ((.subscription.formats // []) | index("flclash") != null) then "1" else "0" end' "$SBOX_PROFILE")"
  has_v2="$("$JQ_BIN" -r 'if ((.subscription.formats // []) | index("v2ray") != null) then "1" else "0" end' "$SBOX_PROFILE")"
  has_sb="$("$JQ_BIN" -r 'if ((.subscription.formats // []) | index("singbox") != null) then "1" else "0" end' "$SBOX_PROFILE")"

  if [[ "$has_fl" == "1" ]]; then
    [[ -f "$work/clmi.yaml" ]] || _sb_render_default_clmi "$work/nodes.json" "$work/clmi.yaml"
    sb_atomic_write "$work/clmi.yaml" "$sub_dir/clmi.yaml" 644
  else
    rm -f "$sub_dir/clmi.yaml"
  fi
  if [[ "$has_v2" == "1" ]]; then
    [[ -f "$work/sub.txt" ]] || _sb_render_v2ray_links "$work/nodes.json" "$work/links.txt" "$work/sub.txt"
    sb_atomic_write "$work/sub.txt" "$sub_dir/sub.txt" 644
    [[ -f "$work/links.txt" ]] && sb_atomic_write "$work/links.txt" "$sub_dir/links.txt" 644
  else
    rm -f "$sub_dir/sub.txt" "$sub_dir/links.txt"
  fi
  if [[ "$has_sb" == "1" ]]; then
    [[ -f "$work/sbox.json" ]] || _sb_render_sbox_client "$work/nodes.json" "$work/sbox.json"
    sb_atomic_write "$work/sbox.json" "$sub_dir/sbox.json" 644
  else
    rm -f "$sub_dir/sbox.json"
  fi

  _sb_render_v2ray_links "$work/nodes.json" "$work/local_links.txt" "$work/local_sub.txt"
  sb_atomic_write "$work/local_links.txt" "$SBOX_DATA_DIR/links.txt" 600
}

# 公共输出：先竖排打印全部已选格式的小尺寸二维码，再集中输出订阅/节点链接文字（install.sh 与 sb 共用）
sb_print_share_summary() {
  local sub_dir pub_url tok hosting
  sub_dir="$(sb_sub_dir_current 2>/dev/null || true)"
  pub_url="$(sb_get '.subscription.public_url' '')"
  tok="$(sb_get '.subscription.token' '')"
  hosting="$(sb_get '.subscription.hosting' 'none')"

  echo ""
  printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"
  printf '  %s【连接信息与扫码导入】%s\n' "$BOLD" "$R"
  printf '%s--------------------------------------------------------%s\n' "$CYAN" "$R"

  if [[ -n "$pub_url" && -n "$tok" && "$hosting" != "none" ]]; then
    local qr_titles=() qr_urls=()
    [[ -f "$sub_dir/clmi.yaml" ]] && { qr_titles+=("Clash 订阅");        qr_urls+=("${pub_url%/}/${tok}/clmi.yaml"); }
    [[ -f "$sub_dir/sub.txt" ]]   && { qr_titles+=("通用链接订阅");      qr_urls+=("${pub_url%/}/${tok}/sub.txt"); }
    [[ -f "$sub_dir/sbox.json" ]] && { qr_titles+=("sing-box 原生订阅"); qr_urls+=("${pub_url%/}/${tok}/sbox.json"); }
    local total_q=${#qr_urls[@]} qi
    if [[ "$total_q" -gt 0 ]]; then
      if command -v qrencode >/dev/null 2>&1; then
        for ((qi = 0; qi < total_q; qi++)); do
          echo ""
          printf '  %s📱 [%d/%d] %s二维码：%s\n' "$GREEN" "$((qi + 1))" "$total_q" "${qr_titles[$qi]}" "$R"
          qrencode -t ANSIUTF8 -l L -m 1 "${qr_urls[$qi]}"
          if [[ "${qr_titles[$qi]}" == "sing-box 原生订阅" ]]; then
            printf '  %s提示：若官方 sing-box App 扫码无反应，请复制下方链接到「配置 → 新建 → 远程」导入。%s\n' "$DIM" "$R"
          fi
        done
      fi
      echo ""
      printf '  %s全部订阅链接（直接复制导入，如需扫码请上滑）：%s\n' "$BOLD" "$R"
      for ((qi = 0; qi < total_q; qi++)); do
        local dw sp
        dw="$(_sb_display_width "${qr_titles[$qi]}")"
        sp=$((18 - dw)); [[ "$sp" -lt 1 ]] && sp=1
        printf '  %s%*s: %s\n' "${qr_titles[$qi]}" "$sp" "" "${qr_urls[$qi]}"
      done
    fi
  else
    local first_nm="" first_ln="" pref_nm="" pref_ln="" nm ln
    while IFS=$'\t' read -r nm ln; do
      [[ -n "$ln" ]] || continue
      [[ -z "$first_ln" ]] && { first_nm="$nm"; first_ln="$ln"; }
      [[ -z "$pref_ln" && "$ln" == vless://* ]] && { pref_nm="$nm"; pref_ln="$ln"; }
    done < <(sb_render_named_links "$SBOX_DATA_DIR/rendered-nodes.json" 2>/dev/null || true)

    local qr_title="${pref_nm:-$first_nm}" qr_payload="${pref_ln:-$first_ln}"
    if [[ -n "$qr_payload" ]] && command -v qrencode >/dev/null 2>&1; then
      echo ""
      printf '  %s📱 主力节点二维码（%s，扫码即连）：%s\n' "$GREEN" "$qr_title" "$R"
      qrencode -t ANSIUTF8 -l L -m 1 "$qr_payload"
    fi
    if [[ -s "$SBOX_DATA_DIR/links.txt" ]]; then
      echo ""
      printf '  %s全部单节点（直接复制导入，如需扫码请上滑）：%s\n' "$BOLD" "$R"
      sed 's/^/  /' "$SBOX_DATA_DIR/links.txt"
    fi
  fi
}

# 并发实测节点连通性、延迟与实际出口 IP
sb_probe_nodes_json() {
  local nodes_json="$1" base_port="${2:-10831}"
  [[ -x "$SING_BOX_BIN" ]] || { sb_err "未找到 $SING_BOX_BIN"; return 1; }
  local tmpdir pid=""
  tmpdir="$(mktemp -d /tmp/.sbox-probe.XXXXXX)"
  trap '[[ -n "${pid:-}" ]] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null || true; rm -rf "'"${tmpdir}"'"; trap - RETURN' RETURN

  "$JQ_BIN" '[.[] | select(.type == "vless" or .type == "hysteria2" or .type == "tuic" or .type == "anytls" or .type == "vmess")]' "$nodes_json" > "$tmpdir/valid.json"
  local count
  count="$("$JQ_BIN" 'length' "$tmpdir/valid.json" 2>/dev/null || echo 0)"
  [[ "$count" -gt 0 ]] || { sb_warn "没有可测试的节点。"; return 0; }

  "$JQ_BIN" --argjson base "$base_port" "${_SB_JQ_TO_OB}"'
    to_entries | {
      log: { level: "error" },
      inbounds: map({ type: "socks", tag: ("in-" + (.key | tostring)), listen: "127.0.0.1", listen_port: ($base + .key) }),
      outbounds: (map((.key | tostring) as $k | .value | to_ob("out-" + $k)) + [{ type: "direct", tag: "direct" }]),
      route: { rules: map({ inbound: ["in-" + (.key | tostring)], outbound: ("out-" + (.key | tostring)) }), final: "direct" }
    }
  ' "$tmpdir/valid.json" > "$tmpdir/client.json"

  env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
    "$SING_BOX_BIN" run -c "$tmpdir/client.json" >"$tmpdir/sb.log" 2>&1 &
  pid=$!
  sleep 1.2
  if ! kill -0 "$pid" 2>/dev/null; then
    sb_err "临时测速内核启动失败："; cat "$tmpdir/sb.log" >&2 || true; return 1
  fi

  local i curl_pids=()
  for ((i = 0; i < count; i++)); do
    local p=$((base_port + i)) nname nport
    nname="$("$JQ_BIN" -r ".[$i].name" "$tmpdir/valid.json")"
    nport="$("$JQ_BIN" -r ".[$i].port" "$tmpdir/valid.json")"
    (
      local t0 t1 ms code out_ip=""
      t0="$(date +%s%3N)"
      code="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
        curl -s --socks5-hostname "127.0.0.1:${p}" --connect-timeout 6 --max-time 10 -o /dev/null -w '%{http_code}' https://www.google.com/generate_204 2>/dev/null || echo 000)"
      t1="$(date +%s%3N)"
      ms=$((t1 - t0))
      if [[ "$code" == "204" ]]; then
        out_ip="$(env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
          curl -s --socks5-hostname "127.0.0.1:${p}" --connect-timeout 5 --max-time 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | awk -F= '$1=="ip"{print $2}' || true)"
      fi
      printf '%s|%s|%s|%s|%s\n' "$nname" "$nport" "$code" "$ms" "${out_ip:-?}" > "$tmpdir/res_${i}.txt"
    ) &
    curl_pids+=($!)
  done
  wait "${curl_pids[@]}" 2>/dev/null || true
  kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; pid=""

  local ok_cnt=0 dw sp line nname nport code ms out_ip
  for ((i = 0; i < count; i++)); do
    line="$(cat "$tmpdir/res_${i}.txt" 2>/dev/null || echo "?|?|000|0|?")"
    IFS='|' read -r nname nport code ms out_ip <<< "$line"
    dw="$(_sb_display_width "$nname")"; sp=$((18 - dw)); [[ "$sp" -lt 2 ]] && sp=2
    if [[ "$code" == "204" ]]; then
      ok_cnt=$((ok_cnt + 1))
      printf '  %s✓%s %s%*s%s:%-5s%s  HTTP %s  %4dms  出口: %s\n' "$GREEN" "$R" "$nname" "$sp" "" "$DIM" "$nport" "$R" "$code" "$ms" "$out_ip"
    else
      printf '  %s✗%s %s%*s%s:%-5s%s  HTTP %s  %4dms  %s不通%s\n' "$RED" "$R" "$nname" "$sp" "" "$DIM" "$nport" "$R" "$code" "$ms" "$RED" "$R"
    fi
  done
  printf '\n  汇总：%d / %d 通过\n' "$ok_cnt" "$count"
  if [[ "$ok_cnt" -lt "$count" ]]; then
    sb_info "提示：若有直连节点不通，请确认对应端口已在防火墙放行；若 Argo 不通，请进 [4] 插件管理 → Argo 隧道 检查后台转发端口。"
  fi
}
