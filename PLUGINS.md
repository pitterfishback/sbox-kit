# sbox-kit 插件编写标准（API v1）

`sbox-kit` 采用 **「极简核心 + 全插件化」** 架构。官方插件（`/etc/sbox-kit/plugins/official/`）与自定义插件（`/etc/sbox-kit/plugins/custom/`）严格遵守同一套极简 Bash 标准，你可以手写，也可以直接把本文件发给任意 AI 在 10 秒内生成插件。

---

## 一、快速开始（15 行写一个分流插件）

把 `.sh` 文件放入 `/etc/sbox-kit/plugins/custom/`（例如 `route-jp.sh`），执行 `sb --sync` 立即生效；删除或禁用该文件再执行 `sb --sync` 即可无痕还原。

```bash
#!/usr/bin/env bash
PLUGIN_API="1"
PLUGIN_ID="route-jp"
PLUGIN_NAME="指定域名分流"
PLUGIN_DESC="将目标域名导流至本地 SOCKS5 出口"
PLUGIN_KEY=""

plugin_patch_config() {
  local cfg="$1"
  local tmp="${cfg}.plugin.$$"
  jq '
    .outbounds += [{"type":"socks","tag":"custom-socks","server":"127.0.0.1","server_port":40000,"version":"5"}] |
    .route.rules = ([.route.rules[0]] + [{"domain_suffix":["example.jp"],"outbound":"custom-socks"}] + .route.rules[1:])
  ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
}
```

---

## 二、标准元信息（文件顶部声明）

| 变量 | 必填 | 说明 |
| :--- | :--- | :--- |
| `PLUGIN_API` | 是 | 标准版本，当前固定为 `"1"` |
| `PLUGIN_ID` | 是 | 唯一英文标识，建议与文件名一致（仅字母、数字、`-`、`_`） |
| `PLUGIN_NAME` | 是 | 菜单与状态栏显示的简短中文/英文名 |
| `PLUGIN_DESC` | 是 | 一句话功能说明 |
| `PLUGIN_KEY` | 否 | 1~2 位英文字母主菜单快捷键（不区分大小写，如 `"a"`、`"sp"`、`"jp"`）；纯后台分流/订阅插件留空 `""` |

---

## 三、标准能力函数（按需实现，不用的直接省略）

| 函数签名 | 触发时机 | 常见用途 |
| :--- | :--- | :--- |
| `plugin_install` | 在 `[4] 插件管理` 安装本插件时 | 下载二进制、创建 `systemd` 服务、初始化数据文件 |
| `plugin_uninstall` | 在 `[4] 插件管理` 卸载本插件时 | 停删 `systemd` 服务与插件专属数据 |
| `plugin_enable` / `plugin_disable` | 在 `[4] 插件管理` 启用或停用本插件时 | 按需启停该插件管理的后台 `systemd` 服务 |
| `plugin_patch_config <cfg_file>` | 核心渲染基础 `config.json` 之后、`sing-box check` 校验之前 | 用 `jq` 修改入站监听、追加出站或注入服务端分流规则 |
| `plugin_patch_sub <work_dir>` | 核心生成 `$work_dir/nodes.json` 后、最终渲染订阅前 | 用 `jq` 改写/追加节点（`$work_dir/nodes.json`），或写出自定义 `$work_dir/clmi.yaml` 接管 Mihomo 完整输出 |
| `plugin_menu [args...]` | 主菜单按 `PLUGIN_KEY`、`[4] 插件管理` 调用或 `sb --plugin <id>` 时 | 提供插件专属交互菜单或一行快捷命令 |
| `plugin_upgrade` | 用户执行 `[3] 内核安全升级` 时 | 检查并带回滚升级该插件依赖的外部二进制（如 `cloudflared`、`vwarp`） |
| `plugin_status` | 渲染主菜单顶部或体检列表摘要时 | 输出一行极简状态文本（如当前优选 IP 或出口国家），不要打印换行以外的杂项 |
| `plugin_ports` | 防火墙检测、放行与卸载清理时 | 按需输出 `port\|proto\|label` 行，声明本插件当前需要对外放行的端口 |
| `plugin_health` | 进入 `[5] 体检优化` → `[3] 插件体检` 时 | 执行本插件专属连通性/回源探测并打印缩进详情行 |

> **提示**：插件加载前核心会自动清理上一个插件的 `PLUGIN_*` 变量与 `plugin_*` 函数，互不污染。

---

## 四、核心提供的基础公共函数（可直接调用）

所有插件加载时都已自动引入 `core/lib/common.sh`，可直接使用以下函数与路径常量：

- **路径常量**：`$SBOX_ETC_DIR`、`$SBOX_PROFILE`、`$SBOX_CONFIG`、`$SBOX_DATA_DIR`、`$SBOX_BIN_DIR`、`$SBOX_SUB_PUBLIC_DIR`、`$SBOX_BAK_DIR`
- **配置读写**：
  - `sb_get '<jq路径>' [默认值]` / `sb_set [--arg 键 值 ...] '<jq表达式>'`：安全读写 `profile.json`
  - `sb_json_get <文件> '<jq路径>' [默认值]` / `sb_json_set <文件> [--arg ...] '<jq表达式>'`：任意插件 JSON 文件原子读写
- **单层界面底座**：
  - `sb_plugin_header [状态行]`、`sb_menu_row <键> <色> <标题> [说明]`、`sb_plugin_footer_render`、`sb_plugin_footer_handle <按键>`：一键拥有统一风格的插件单层设置页（自带启停/编辑/卸载底栏）
- **安全下载与写入**：
  - `sb_download <URL> <目标路径>`：内置 `curl -fsSL` 防 404/503 错误网页覆写
  - `sb_atomic_write <临时文件> <目标文件> [权限]`：原子替换并设置权限
  - `sb_backup_and_swap <现役二进制> <新二进制>` / `sb_rollback_bin <现役二进制>`：同盘硬链备份与秒回滚
- **系统与日志**：
  - `sb_arch`（输出 `amd64` / `arm64`）、`sb_github_latest_tag <owner/repo>`、`sb_validate_host <IP或域名>`
  - `sb_info` / `sb_ok` / `sb_warn` / `sb_err`：统一彩色输出

---

## 五、给插件作者（与 AI）的 3 条安全守则

1. **只改传参文件，不直接覆写未校验的现役配置**：`plugin_patch_config` 只操作传入的临时 `$cfg_file`，由核心统一执行 `sing-box check` 校验通过后再原子切换。
2. **敏感凭据一律存 `$SBOX_DATA_DIR` 并锁 `600` 权限**：切勿在脚本中硬编码明文 Token 或密钥。
3. **保持幂等**：同一插件被连续执行两次 `sb --sync` 时，不得产生重复规则或重复节点。
