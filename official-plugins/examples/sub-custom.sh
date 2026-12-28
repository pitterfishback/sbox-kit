#!/usr/bin/env bash
# 示例自定义订阅插件：复制至 /etc/sbox-kit/plugins/custom/，往默认 clmi.yaml 追加私有直连规则
PLUGIN_API="1"
PLUGIN_ID="sub-custom"
PLUGIN_NAME="示例·私有直连规则"
PLUGIN_DESC="给 FlClash 订阅前置个人直连域名规则"
PLUGIN_KEY=""

plugin_patch_sub() {
  local work="$1"
  [[ -f "$work/nodes.json" ]] || return 0
  # 如需完全接管 clmi.yaml，只需在此处生成 $work/clmi.yaml，核心渲染器将直接采用你生成的版本
  :
}
