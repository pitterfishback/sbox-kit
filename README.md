# sbox-kit

面向 **Debian / Ubuntu** 的轻量、极简、插件化 `sing-box` 部署与运维套件。

- **极简纯净**：纯 Bash + 静态 `jq`（零 Python / PyYAML 依赖），核心 + 安装脚本仅约 3,500 行，128MiB NAT 小鸡与主力服务器共用同一套代码。
- **礼貌不搞破坏**：不擅改 BBR/`sysctl`、不越权静默改防火墙（经 `[y/N]` 确认仅放行本套件端口；`nftables` 绝不改写 `/etc/nftables.conf`，通过独立 `sbox-fw.service` 自动恢复并在卸载时一并清除）、不抢占 80/443、零广告、零遥测。
- **配置统一管理**：所有设置集中在 `/etc/sbox-kit/profile.json`，改一处自动同步服务端配置与订阅文件；生效前先检查配置是否正确，升级内核失败自动还原旧版。
- **5 选 N 现代协议**：`VLESS-Reality` · `Hysteria2` · `TUIC v5` · `AnyTLS` · `VMess-WS`（安装默认输出纯净单节点与二维码，零额外进程；按需可选装订阅直链插件）。
- **核心与插件彻底分离**：核心放 `/opt/sbox-kit/`（零捆绑插件），所有扩展插件统一通过 `[4] 插件管理` 粘贴链接、本地导入或封装命令安装至 `/etc/sbox-kit/plugins/custom/`，核心升级永不覆盖任何插件。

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
| `sb` | 打开控制面板（固定 6 项核心菜单 + 盲敲插件字母快捷键） |
| `sb --sync` | 立即按 `profile.json` 与已启插件重新渲染配置与订阅 |
| `sb --update` | 进入升级管理（`sing-box` / 本套件核心 / 已装插件内核） |
| `sb --plugin <id> [参数...]` | 直达指定插件或执行其命令行参数 |
| `sb --uninstall` | 一键彻底卸载 `sbox-kit`、全部插件及本套件放行的防火墙规则 |

---

## 目录布局

- `/opt/sbox-kit/`：纯净核心代码（`bin/`、`lib/`）
- `/usr/local/bin/`：`sing-box`、`jq`、`sb`（以及按需由插件安装的外部内核）
- `/etc/sbox-kit/`（`700`）：统一配置文件 `profile.json`、`config.json`、证书 `certs/`、数据 `data/`、插件 `plugins/`
- `/var/lib/sbox-kit/sub/<Token>/`：按需生成的订阅目录，可直接交由 Caddy / Nginx `file_server` 静态托管

## 扩展插件

核心不捆绑插件。详见 [PLUGINS.md](./PLUGINS.md)，也可在 `sb` → `[4] 插件管理` → `[2] 添加插件` → `[1] 链接安装` 粘贴以下仓库插件的 Raw 链接按需安装：

| 插件 | 功能 | Raw 安装链接 |
| :--- | :--- | :--- |
| `sub-httpd` | 内置轻量订阅直链（常驻或 5 分钟临时） | `https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/official-plugins/sub-httpd.sh` |
| `caddy-sub` | Caddy 自动 HTTPS 域名托管（不抢占 80/443） | `https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/official-plugins/caddy-sub.sh` |
| `argo` | Cloudflare Argo 固定隧道与优选 IP | `https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/official-plugins/argo.sh` |
| `vwarp` | 赛风多国出口 / WARP 本地代理端口 | `https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/official-plugins/vwarp.sh` |
| `route-preset` | 快捷分流（AI / 流媒体 / 谷歌分流 / 屏蔽 BT） | `https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/official-plugins/route-preset.sh` |
| `bbr-tune` | 独立 sysctl 开启 BBR + FQ / FQ_CODEL | `https://raw.githubusercontent.com/pitterfishback/sbox-kit/main/official-plugins/bbr-tune.sh` |

自行编写插件放入 `/etc/sbox-kit/plugins/custom/` 即可生效，仓库 `official-plugins/examples/` 提供极简示例。
