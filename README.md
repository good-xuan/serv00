# Serv00 部署与保活备忘

> [!IMPORTANT]
> 操作前务必在面板中开启 **`Run your own applications`**。

## 1. 监控与保活

- **网页持续监控**：[UptimeRobot Dashboard](https://dashboard.uptimerobot.com/)
- **Node 进程保护脚本**：[hkfires/Keep-Serv00-Alive](https://github.com/hkfires/Keep-Serv00-Alive)

## 2. 安装与更新

### Linux 更新 Xray

```bash
wget -qO- [https://raw.githubusercontent.com/good-xuan/serv00/refs/heads/main/linux_xray.sh](https://raw.githubusercontent.com/good-xuan/serv00/refs/heads/main/linux_xray.sh) | bash
```

### 安装 sing-box

项目地址：[frankiejun/serv00-play](https://github.com/frankiejun/serv00-play)

```bash
bash <(curl -Ls [https://raw.githubusercontent.com/frankiejun/serv00-play/main/start.sh](https://raw.githubusercontent.com/frankiejun/serv00-play/main/start.sh))
```

## 3. 环境重置

> [!WARNING]
> 重置操作可能覆盖现有环境或配置，执行前建议先备份需要保留的文件。

如果环境弄乱，可使用 [k0baya/X-for-serv00](https://github.com/k0baya/X-for-serv00) 重置：

```bash
bash <(curl -Ls [https://raw.githubusercontent.com/k0baya/x-for-serv00/main/reset.sh](https://raw.githubusercontent.com/k0baya/x-for-serv00/main/reset.sh))
```

## 4. 配置示例参考

| 组件 | 仓库 |
| --- | --- |
| Xray | [XTLS/Xray-examples](https://github.com/XTLS/Xray-examples) |
| Xray | [chika0801/Xray-examples](https://github.com/chika0801/Xray-examples) |
| sing-box | [chika0801/sing-box-examples](https://github.com/chika0801/sing-box-examples) |
