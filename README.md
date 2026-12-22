# Serv00 部署与运维工具集

集合了 Serv00 / Linux 节点部署、零依赖纯 Node.js 代理脚本、Xray-core 自动化配置与更新、Cloudflare DNS/回源端口管理控制台以及常用保活备忘。

> [!IMPORTANT]
> 在 Serv00 上运行任何自建应用前，请务必先在面板中开启 `Run your own applications`。

## 仓库目录

| 路径 | 用途 |
| --- | --- |
| `node/` | 6 个零 npm 依赖的单文件 Node.js 代理脚本（均只用内置模块，状态文件 `.sys_data`，分享链接输出到 `LINK.txt`） |
| `generate.sh` | POSIX Shell 脚本：下载 Xray-core、生成自签证书与 **VLESS + XHTTP + TLS + ML-KEM-768** / **Hysteria2** 双入站配置并输出分享链接 |
| `ansible-updatexray.yaml` | Ansible 剧本：从 GitHub 获取最新 Xray-core 并通过 `pm2 restart xray` 热更新 |
| `cf-修改dns和回源端口-Cloudflare Worker部署` | Cloudflare Worker 单文件控制台：可视化管理 DNS 记录（`A`/`AAAA`/`CNAME`）与 Origin Rules 回源端口 |

## 1. `node/` 单文件脚本

所有脚本默认监听 `SERVER_PORT` / `PORT`（缺省 `3000`），仅依赖 Node.js 内置模块，无需 `npm install`。

| 文件名 | 是否下载外部二进制 | 核心能力 | 常用环境变量 |
| --- | --- | --- | --- |
| `index.js-vless-ws-零依赖-纯node` | 否 | 纯 Node.js 实现 RFC 6455 WebSocket + VLESS v0（TCP/UDP 转发） | `SERVER_PORT`、`UUID`、`WS_PATH`、`CDN_HOST`、`CUSTOM_DOMAIN`、`LINK_NAME` |
| `index.js-vless-xhttp-零依赖-纯node` | 否 | 纯 Node.js 实现 VLESS v0 + XHTTP `packet-up`（随机 Padding） | `SERVER_PORT`、`UUID`、`XHTTP_PATH`、`CDN_HOST`、`CUSTOM_DOMAIN`、`LINK_NAME` |
| `Shadowsocks-2022 (blake3-aes-128-gcm)` | Xray-core | 随机名启动 Shadowsocks 2022（默认 `2022-blake3-aes-128-gcm`），启动后 20s 清理临时文件 | `SERVER_PORT`、`SS_METHOD`、`SERVER_IP`、`CUSTOM_DOMAIN`、`XRAY_URL`、`ENABLE_XRAY` |
| `vless-only-NoTLS403-HY-web` | Xray-core | VLESS（NoTLS/403，可选 PQ `xtls-rprx-vision`）+ Hysteria2 双入站，支持进程名伪装 | `SERVER_PORT`、`HY_PORT`、`ENABLE_PQ`、`PROC_NAME`、`PROC_ARGV0`、`KEEP_BINARY` |
| `vless-only-NoTLS403-HY-随机` | Xray-core | 上一脚本增强版：内置纯 Node 版本检测/流式下载解压、自动重启、Go 低内存参数 | 额外支持 `CHECK_UPDATE`、`FORCE_UPDATE`、`AUTO_RESTART`、`MAX_RESTARTS`、`CORE_GOGC`、`CORE_GOMEMLIMIT` |
| `vless-only-tlshello-masque` | Xray-core + `usque` | VLESS + Hysteria2 入站 + Cloudflare WARP MASQUE 纯 IPv4 出站；通过 `stdin` 传入配置，不落盘 `config.json` | `MASQUE_ALPN`、`MASQUE_PORT`、`MASQUE_SNI`、`MASQUE_ENDPOINT`、`USQUE_URL`、`XRAY_URL` |

## 2. `generate.sh`（Xray 双入站配置生成）

依赖：`jq`、`wget`、`unzip`。

- 生成 `./tmp/xray`、`./.sys_data`（权限 `600`）与 `./tmp/config.json`（含 `vless-xhttp-tls` 与 `hy2-tls` 双入站、DoH DNS 与 BBR 选项）。
- 终端输出带证书 SHA-256 指纹校验（`pcs` / `pinSHA256`）的 VLESS 与 Hysteria2 分享链接。
- 常用环境变量：`SERVER_PORT`（默认 `3000`）、`HY2_PORT`、`CDN_HOST`、`HY2_HOST`、`CUSTOM_DOMAIN`、`LINK_NAME`、`LINK_PORT`（默认 `443`）、`FLOW`（默认 `xtls-rprx-vision`）、`FORCE_UPDATE`（`0`/`1`）、`TEST_ONLY`（默认 `1` 仅校验；设为 `0` 启动 Xray）。

```bash
# 仅生成并校验配置
sh generate.sh

# 生成并直接启动
TEST_ONLY=0 SERVER_PORT=3000 sh generate.sh
```

## 3. `ansible-updatexray.yaml`（批量更新 Xray）

- 目标：`hosts: all`，`become: yes`。
- 流程：拉取 `XTLS/Xray-core/releases/latest` 的 `tag_name` → 通过镜像 `gh.uptk.cloudns.org` 下载 `Xray-linux-64.zip` → 解压覆盖到 `/opt/xray/xray`（`0755`）→ 若文件有变化则执行 `pm2 restart xray`。

```bash
ansible-playbook -i inventory.ini ansible-updatexray.yaml
```

## 4. `cf-修改dns和回源端口-Cloudflare Worker部署`

部署到 Cloudflare Workers 的单文件 Web 控制台，支持活跃域名切换、关键词过滤、新增/修改/删除 DNS 记录（`A`、`AAAA`、`CNAME`）及对应 Origin Rules 回源端口。

**必需环境变量**：

| 变量名 | 说明 |
| --- | --- |
| `AUTH_PASSWORD` | 控制台登录密码（未配置时返回 500 错误页） |
| `CF_API_TOKEN` | Cloudflare API Token（最小权限：`Zone:Read`、`DNS:Edit`、`Origin Rules:Edit`） |

安全机制：7 天有效期的 Cookie（`cf_mgr_session`）HMAC 会话鉴权、常量时间密码比对以及 `POST` 请求同源 CSRF 校验。

## 5. 监控、保活与参考资源

- **网页持续监控**：[UptimeRobot](https://uptimerobot.com/)
- **Node 进程保活脚本**：[hkfires/Keep-Serv00-Alive](https://github.com/hkfires/Keep-Serv00-Alive)
- **sing-box 安装**：[frankiejun/serv00-play](https://github.com/frankiejun/serv00-play)
- **配置示例**：[XTLS/Xray-examples](https://github.com/XTLS/Xray-examples) · [chika0801/Xray-examples](https://github.com/chika0801/Xray-examples) · [chika0801/sing-box-examples](https://github.com/chika0801/sing-box-examples)

> [!WARNING]
> 环境重置可能覆盖现有文件或配置，执行前请先备份。

```bash
# Serv00 环境重置（k0baya/X-for-serv00）
bash <(curl -Ls [https://raw.githubusercontent.com/k0baya/x-for-serv00/main/reset.sh](https://raw.githubusercontent.com/k0baya/x-for-serv00/main/reset.sh))
```
