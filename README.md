# jhgkjhgjhgjk

```bash
curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s --
```

## 安装或给现有 3x-ui 添加 Hysteria2（HY2）

新 VPS 安装并启用 HY2（需要域名，自动申请可信 TLS 证书）：

```bash
curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- hy2 example.com
```

现有安装直接使用已经配置的域名和证书，只新增 HY2：

```bash
curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- hy2
```

现有安装需要添加新域名并启用 HY2：

```bash
curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- hy2 new.example.com
```

HY2 默认使用 UDP 8443。现有安装走独立的 HY2-only 配置路径：只新增 auto-hysteria2 入站、开放对应 UDP 端口并刷新订阅，不重建其他入站；新增入站后只重载 Xray 服务。域名签发使用 HTTP-01 challenge 白名单，不会被站点 HTTPS 跳转或拒绝规则拦截。默认不在域名更新时强制重建已有节点。

默认一键安装还会在可信 TLS 证书可用时，为每个受管 VLESS/Trojan 主节点创建独立的 Hysteria2 备用客户端凭据（共用同一个 HY2 入站/UDP 端口，使用 Salamander 混淆）；旧安装若仍为 `HYSTERIA_OBFS_TYPE=none`，启用备用节点时会备份后迁移到 Salamander。如不需要这些备用订阅链接，在 `.env` 中设 `ENABLE_HYSTERIA_BACKUP_NODES=0` 后重新运行 `./scripts/apply-presets.sh`。没有可信证书时不会为了生成备用节点而退回不安全配置。

HY2 备用客户端同步使用 3X-UI 专用 clients API 创建/绑定，并从实时入站回读核验；新版 3X-UI 不再依赖通过 inbounds/update 写入 settings.clients，避免接口返回成功但备用客户端实际未保存。

## 3X-UI 面板内更新

Docker 版 3X-UI 的官方 Web 更新器按 Alpine/OpenRC 服务方式执行，而官方容器默认没有 OpenRC 服务管理器。工具包为容器加入了一个仅管理容器内 3X-UI 子进程的 supervisor 和 `rc-service` 兼容层；不会挂载 `/var/run/docker.sock`，也不会给面板容器主机 Docker 管理权限。

首次启用此兼容层，需要在 VPS 主机执行一次安全镜像更新（会备份数据库和 `.env`，拉取官方镜像并重建 3x-ui 容器）：

```bash
curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- update
```

之后可以使用 3X-UI 面板中的“更新面板”按钮更新当前容器内的面板程序。Docker 镜像本身仍建议通过上面的主机更新命令或管理菜单第 7 项更新，以同步官方镜像版本。

安全提示：订阅链接和规则编辑 Token 默认不在终端显示；需要主动查看时，在安装目录运行 SHOW_SUBSCRIPTION_SECRETS=1 ./scripts/subscription.sh。

## Clash 国内直连、地区分组与 DNS

- 安装/更新时自动识别当前 VPS 的公网 IPv4/IPv6，并从 SERVER_ADDR、DOMAIN_NAMES、SERVER_ALIASES、TLS_SERVER_NAME 提取节点/管理域名；对应 IP 与域名例外规则置于用户规则之前走 DIRECT，域名同时加入 dns.fake-ip-filter，避免节点端点被代理回环或 Fake-IP 改写。规则不写死某台 VPS 的 IP，迁移或换 IP 后会自动重建。

- 默认中国大陆目的 IP/域名走 `DIRECT`，国内 App 和网站不会经过代理节点；这不是封锁中国大陆用户连接 VPS。
- 可选严格屏蔽：在安装目录 `.env` 中设置 `CN_TRAFFIC_MODE=reject`，再运行 `python3 scripts/upgrade-clash-rules.py`。此模式会拒绝访问中国大陆目的 IP/域名，可能导致国内支付、地图、CDN 和 App 服务不可用；恢复默认改为 `CN_TRAFFIC_MODE=direct` 后重新运行脚本。
- 客户端 DNS 默认只监听 `127.0.0.1:1053` 且 `allow-lan: false`。只有需要局域网共享时，才同时设置 `CLASH_ALLOW_LAN=1` 和 `CLASH_DNS_LISTEN=0.0.0.0:1053`。
- 香港、日本、美国、台湾、新加坡、韩国和奈飞分组会根据订阅节点名称自动匹配；没有对应地区节点时回退到“手动切换”，不会只留下 DIRECT。
- 规则在安装、订阅刷新、协调更新和每日维护时自动检查更新；手动更新数据：`python3 scripts/upgrade-clash-rules.py --refresh`，只检查：`python3 scripts/upgrade-clash-rules.py --check`。

