# VPS 安全基线

- 一键安装会自动应用本基线：SSH 默认保留操作系统现有的密码/Root 登录策略，避免未知公钥导致远程锁死；fail2ban、自动安全更新、UFW 默认拒绝、凭据文件 600、禁 core 转储；装完自动跑只读自检 `./scripts/security-check.sh`（随时可重跑：`./scripts/manage.sh security-check`）。详见 HANDOFF.md 的"安装自动加固"一节。
- 域名安装强制检查 HTTPS 证书是否成功签发；域名面板只监听本机，由 Caddy 反向代理。
- 无域名的公网 IP 安装仍会开放 HTTP 面板；HTTP 不加密，请尽快使用域名 HTTPS，或在云防火墙限制面板端口的来源 IP。安装随机账号、密码和访问路径不等于传输加密。
- 系统 SSH 默认不改变原有密码/Root 登录策略。只有明确设置 `SSH_PASSWORD_AUTH=0`，且检测到 root 公钥时才关闭密码认证；没有公钥时保持原设置。`SSH_PASSWORD_AUTH=1` 会显式启用密码认证。关闭前必须先在第二个会话验证密钥登录，并保留 VPS 控制台救援方式。
- 不要为了清理规则批量重置防火墙；逐一核实 Xray、订阅、RustDesk、SSH 的监听端口以及双栈放行策略。
- VPS 备份含有敏感凭据，限制权限为 root:root、600/700；不要将 `.env`、API 令牌或日志提交到仓库。
- 已有服务器可用一条命令补做安全基线并立即审计：`curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo env SECURITY_ALLOWED_PUBLIC_TUNNEL_PORTS=3333,6060 bash -s -- security`。此命令只处理 SSH 基线、fail2ban、自动安全更新、敏感文件权限并运行检查；不重建节点、不改面板账号、不关闭业务端口、不改 Caddy。
- `one-click.sh security-check` 只运行只读检查，不做任何修复。
- `SECURITY_ALLOWED_PUBLIC_TUNNEL_PORTS` 只将明确批准继续公开的转发端口标记为 INFO，不会关闭、保护或改变这些端口；公开的无认证转发仍可被互联网访问。
- SSH 密码登录默认保持原系统设置。确认公钥登录已在第二个会话成功后，可在安装目录运行 `SSH_PASSWORD_AUTH=0 ./install.sh --security-only` 关闭密码登录；若没有公钥，脚本会拒绝关闭以免锁死。
- Clash/Mihomo 客户端配置默认将中国大陆目的地流量设为 `DIRECT`，不占用代理节点；这不是封锁中国大陆用户连接 VPS。只有显式设置 `CN_TRAFFIC_MODE=reject` 才会拒绝访问中国大陆目的 IP/域名，可能导致国内 App、支付、地图、CDN 等不可用。
- 订阅模板默认 `allow-lan: false`、DNS 只监听 `127.0.0.1:1053`。如确实需要让局域网其他设备共享此客户端代理，才设置 `CLASH_ALLOW_LAN=1` 和 `CLASH_DNS_LISTEN=0.0.0.0:1053`，并确认设备网络可信。
- CN/GFW 规则会在安装、订阅刷新、协调更新和每日维护时自动校验/更新；下载失败时保留最后一次有效文件，配置通过备份和原子替换更新，不重启 Xray 节点。
- 3x-ui 双因素认证需要用户用验证器扫描二维码并确认，不能由无人值守安装脚本替用户完成。
- Docker 容器内的面板更新兼容层只允许对 x-ui 子进程执行 stop/start/restart；不挂载 Docker socket，不向面板容器开放主机 Docker 控制权限。更新容器镜像仍由 VPS 主机上的 `safe-update.sh` 执行。

