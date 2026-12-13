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

## 3X-UI 面板内更新

Docker 版 3X-UI 的官方 Web 更新器按 Alpine/OpenRC 服务方式执行，而官方容器默认没有 OpenRC 服务管理器。工具包为容器加入了一个仅管理容器内 3X-UI 子进程的 supervisor 和 `rc-service` 兼容层；不会挂载 `/var/run/docker.sock`，也不会给面板容器主机 Docker 管理权限。

首次启用此兼容层，需要在 VPS 主机执行一次安全镜像更新（会备份数据库和 `.env`，拉取官方镜像并重建 3x-ui 容器）：

```bash
curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- update
```

之后可以使用 3X-UI 面板中的“更新面板”按钮更新当前容器内的面板程序。Docker 镜像本身仍建议通过上面的主机更新命令或管理菜单第 7 项更新，以同步官方镜像版本。

安全提示：订阅链接和规则编辑 Token 默认不在终端显示；需要主动查看时，在安装目录运行 SHOW_SUBSCRIPTION_SECRETS=1 ./scripts/subscription.sh。

