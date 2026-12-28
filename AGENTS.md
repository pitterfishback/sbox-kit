# sbox-kit 项目开发规范（AGENTS.md）

## 1. 项目定位与硬边界
- **目标**：面向 **Debian / Ubuntu** 的轻量、极简、插件化 `sing-box` 部署与运维套件。
- **技术栈**：纯 **Bash + 静态 `jq`**（零 Python / PyYAML 依赖，确保 128MiB 低配 NAT 小鸡与主力机 100% 同源）。
- **核心与插件物理分离**：
  - 核心程序放 `core/` → 部署至 `/opt/sbox-kit/`（不含任何插件代码）。
  - 官方插件放 `official-plugins/` → 按需装至 `/etc/sbox-kit/plugins/official/`。
  - 自定义插件放 `/etc/sbox-kit/plugins/custom/`（任何官方更新永远不碰）。
  - 订阅静态输出放 `/var/lib/sbox-kit/sub/<Token>/`（父目录 `711`、文件 `644`，兼顾 `/etc/sbox-kit/` `700` 密钥隔离与 Caddy/Nginx 直读）。
- **礼貌脚本红线**：不擅改 BBR/`sysctl`、不静默越权改防火墙（按 TCP/UDP 清晰列出节点与订阅端口，支持 UFW / firewalld / iptables / nftables 经用户明确 `[y/N]` 确认后仅放行本套件端口，其中 `nftables` 仅安全注入运行态绝不改写 `/etc/nftables.conf`）、不抢占 80/443、零广告、零遥测。

## 2. 插件与交互规范
- **统一术语**：全项目统一称 **「插件」**（官方插件与自定义插件严格共用 [PLUGINS.md](./PLUGINS.md) API v1 标准）。
- **UI 文案去机械化**：面向日常用户的菜单、提示语与 `README.md` 必须使用直白中文（禁用“宿主机 / 回环 / 孤儿依赖 / 二进制程序 / 单向真值渲染”等黑话）；核心管理固定 6 个 4 字项 `[1]~[6]`，插件快捷键支持 `1~2` 位英文字母且可在 `[4] 插件管理` 自定义（存 `profile.json` `.plugins.keys`）。
- **插件详情卡片**：选中任意插件须先展示名称、功能说明（无 `PLUGIN_DESC` 时默认显示 `用户自编写插件（暂无功能说明）`）与快捷入口。

## 3. Bash 避坑铁律（已实战踩过，严禁复发）
1. **禁 `pkill -f` 误杀自身**：杀特定进程用 `pkill -x <进程名>` 或精确 PID，严禁宽泛 `pkill -f`。
2. **`trap ... RETURN` 防泄漏**：在 `set -euo pipefail` 下，`RETURN` trap 必须预展开临时目录路径并在末尾追加 `trap - RETURN` 自注销。
3. **并发探测只等测速 PID**：拉起后台临时 `sing-box` 并发 `curl` 时，必须用数组记录 `curl` PID 并仅 `wait "${curl_pids[@]}"`，随后显式 `kill` 临时 `sing-box`，禁止裸 `wait` 死锁。
4. **`jq` 管道绑定原对象**：管道中改写对象前先用 `. as $orig |` 或 `(.key | tostring) as $k |` 显式保存上下文。
5. **中英文对齐与分隔符**：终端列宽使用 `_sb_display_width` 计算 UTF-8 显示宽；拼接多字符分隔符（如 ` · `、`, `）禁止依赖 `IFS`，使用显式循环拼接。
6. **严禁提交任何隐私**：`git push` 前必须全仓扫描，确保 0 真实域名、0 公网 IP、0 密钥/Token/UUID；若本机存在被 `.gitignore` 忽略的 `LOCAL_HANDOFF.md`，请在新会话开始时先只读查阅以衔接当前测试进度。
