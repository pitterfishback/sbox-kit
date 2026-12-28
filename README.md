# sbox-kit

面向 **Debian / Ubuntu** 的轻量、极简、插件化 `sing-box` 部署与运维套件。

- **极简纯净**：纯 Bash + 静态 `jq`（零 Python / PyYAML 依赖），128MiB NAT 小鸡与主力服务器共用同一套代码。
- **礼貌不搞破坏**：不擅改 BBR/`sysctl`、不越权静默改防火墙（按 TCP/UDP 清晰提示端口，支持 UFW / firewalld / iptables / nftables 可选 `[y/N]` 放行节点端口）、不抢占 80/443、零广告、零遥测。
- **配置统一管理**：所有设置集中在 `/etc/sbox-kit/profile.json`，改一处自动同步服务端配置与订阅文件；生效前先检查配置是否正确，升级内核失败自动还原旧版。
- **5 选 N 现代协议**：`VLESS-Reality` · `Hysteria2` · `TUIC v5` · `AnyTLS` · `VMess-WS`（默认不强迫配 Argo；启用 Argo 插件后自动把 VMess 转为仅本机内部使用并输出加密节点）。
- **核心与插件物理分离**：核心放 `/opt/sbox-kit/`，官方插件按需装入 `/etc/sbox-kit/plugins/official/`，自定义分流/订阅/工具插件放 `/etc/sbox-kit/plugins/custom/`，更新核心永不覆盖自定义插件。

---

## 一键安装

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/install.sh)
```

本地离线测试安装：

```bash
bash ./install.sh --offline-src /path/to/sbox-kit
```

---

## 日常快捷命令

| 命令 | 说明 |
| :--- | :--- |
| `sb` | 打开控制面板（固定 6 项核心菜单 + 面板盲敲插件字母快捷键） |
| `sb --sync` | 立即按 `profile.json` 与已启插件重新渲染配置与订阅 |
| `sb --argo-ip <IP\|域名>` | 一行更换本机 Argo 优选地址并自动刷新订阅 |
| `sb --update` | 一键串行检查并安全升级 `sing-box`、本脚本与已启插件内核 |
| `sb --uninstall` | 一键彻底卸载 `sbox-kit` 及全部已装插件（含系统残留包清理提醒） |

---

## 目录布局

- `/opt/sbox-kit/`：纯核心代码（`bin/`、`lib/`）
- `/usr/local/bin/`：`sing-box`、`jq`、`sb`（以及按需安装的 `cloudflared`、`vwarp`）
- `/etc/sbox-kit/`（`700`）：统一配置文件 `profile.json`、`config.json`、证书 `certs/`、数据 `data/`、插件 `plugins/{official,custom}/`
- `/var/lib/sbox-kit/sub/<Token>/`：按需生成的订阅目录，可直接交由 Caddy / Nginx `file_server` 静态托管

## 插件生态

详见 [PLUGINS.md](./PLUGINS.md)：
- **推荐插件**（按需安装）：
  - `sub-httpd`（`[s]` 订阅直链：无域名时托管整份订阅，支持常驻端口自动提示放行或 5 分钟临时直链）
  - `argo`（`[a]` Argo 隧道与一键换优选 IP）
  - `vwarp`（`[v]` 赛风多国出口 / WARP 本地服务）
  - `route-preset`（`[r]` 一键分流 AI / 流媒体 / Google 防送中 / 屏蔽 BT / 自定义域名）
  - `bbr-tune`（`[b]` BBR + FQ / FQ_CODEL 独立网络加速，不改原 sysctl.conf，卸载无痕还原）
- **自定义插件**：将 `.sh` 放入 `/etc/sbox-kit/plugins/custom/` 即可生效，仓库 `official-plugins/examples/` 提供开箱即用示例。
