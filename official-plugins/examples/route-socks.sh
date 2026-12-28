#!/usr/bin/env bash
# 示例自定义分流插件：复制至 /etc/sbox-kit/plugins/custom/ 并按需修改域名，执行 sb --sync 立即生效
PLUGIN_API="1"
PLUGIN_ID="route-socks"
PLUGIN_NAME="示例·SOCKS5分流"
PLUGIN_DESC="将指定域名后缀导流至本地 127.0.0.1:40000 SOCKS5 出口"
PLUGIN_KEY=""

plugin_patch_config() {
  local cfg="$1"
  local tmp="${cfg}.route-socks.$$"
  "$JQ_BIN" '
    .outbounds = ([.outbounds[] | select(.tag != "socks-out")] + [{
      type: "socks",
      tag: "socks-out",
      server: "127.0.0.1",
      server_port: 40000,
      version: "5"
    }]) |
    .route.rules = (
      [.route.rules[0]]
      + [{
          domain_suffix: ["example.jp", "example.org"],
          outbound: "socks-out"
        }]
      + [.route.rules[1:][] | select(.outbound != "socks-out")]
    )
  ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}
