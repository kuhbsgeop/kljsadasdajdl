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

安全提示：订阅链接和规则编辑 Token 默认不在终端显示；需要主动查看时，在安装目录运行 SHOW_SUBSCRIPTION_SECRETS=1 ./scripts/subscription.sh。

