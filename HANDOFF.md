# 3x-ui 自托管工具包交接文档

## 安装自动加固

一键安装会在装完后自动做这些加固（无需手动操作）：

- SSH：写 `/etc/ssh/sshd_config.d/00-3xui-hardening.conf`——启用公钥认证、最多 3 次认证尝试、30 秒登录宽限；默认 `SSH_PASSWORD_AUTH=preserve`，保留操作系统现有密码/Root 登录策略；只有显式设 `SSH_PASSWORD_AUTH=0` 且检测到 root `authorized_keys` 时才关闭密码认证（`PasswordAuthentication no`、`KbdInteractiveAuthentication no`、`PermitRootLogin prohibit-password`）；没有公钥时拒绝关闭以免远程锁死；写完 `sshd -t` 校验，通过才 reload。显式设 `SSH_PASSWORD_AUTH=1` 可启用密码认证。
- fail2ban（默认开，`ENABLE_FAIL2BAN=0` 可关）：sshd jail，`banaction=ufw`，10 分钟内 5 次失败封 1 小时；装不上或无 ufw 时跳过，不影响安装。
- unattended-upgrades（默认开，`ENABLE_UNATTENDED_UPGRADES=0` 可关）：自动安装安全更新。
- UFW：先放行 SSH（22 及当前 sshd 端口），再设默认拒绝并 `ufw --force enable`；启用后核实 active，否则打印醒目失败提示。
- 文件权限：`.env`、面板数据库 `data/db/x-ui.db`（含 `-shm`/`-wal`）、RustDesk 数据库文件均为 600。
- 禁 core 转储：`compose.yaml` 里各服务均设 `ulimits: core: 0`，防止崩溃转储把内存里的敏感内容写盘。
- 隧道默认本机监听：`DOKODEMO_FORWARDS` 未指定监听地址时默认 `127.0.0.1`；监听 `0.0.0.0`/`::` 时打印明确警告（无认证公开转发，任何人都能用），但不改变用户有意选公开监听时的行为。
- 节点凭据：每个节点独立随机生成（VLESS UUID、Trojan 密码、Reality X25519 密钥对、短 ID），无复用、无硬编码默认密码；安装结束时自检脚本会验证凭据无空值、无重复。

安装结束时自动跑一遍只读安全自检（`scripts/security-check.sh`，也可单独跑或 `./scripts/manage.sh security-check`）：输出 PASS/WARN/FAIL 汇总；FAIL 用于硬性安全失败（UFW 未启用、面板/订阅端口被放行、空令牌、节点凭据空值或重复等），WARN 用于有意但高风险的配置（SSH 密码认证仍开、公开隧道、面板 2FA 未开、客户端 DNS 监听非本机等）。自检不修改任何东西，不阻断安装/更新。

仍需用户自己做的事（安装总结第 16 节也有清单）：

- 在 3x-ui 面板里开启两步验证（2FA）。
- 在第二个会话验证 SSH 密钥登录可用，再关闭当前会话。
- 公开隧道（如有）确认是自己有意为之；不需要公开时改回 `127.0.0.1`。

## 节点安全模型

主力是 VLESS + REALITY（默认生成）：

- Reality 握手与真实访问目标站的 TLS 握手无法区分；非 Reality 流量会被转发到目标站，探测者看到的是正常网站。每个节点独立随机生成 UUID、X25519 密钥对和短 ID。
- 每个节点的 dest/SNI 各不相同：按节点序号从 `REALITY_DEST_SITES` 轮换分配（默认 10 个高流量站点：www.intel.com、www.microsoft.com、www.apple.com、www.amazon.com、www.github.com、www.bing.com、www.adobe.com、www.mozilla.org、www.ubuntu.com、www.oracle.com；第 11 个节点起从头轮换）。默认列表不再使用 Cloudflare；安装时会逐一验证目标站点的可达性与 TLS 握手，失败目标不会用于新节点。dest 恒为 `<站点>:443`，serverNames 恒为 `[<站点>]`，两者必然一致。`REALITY_TARGET`/`REALITY_SERVER_NAMES` 只在列表被清空时作为旧的单站点回落。注意：已创建的节点不会自动换 dest——更新后需 `RECREATE_MANAGED_INBOUNDS=1` 重建节点才生效（重建会换链接，需重新下发订阅）。安装总结第 5 节列出轮换列表和每个新节点的 dest（来源：`runtime/reality-dest-sites.txt`）。
- 自检（`scripts/security-check.sh`）验证每个 Reality 节点都有 dest、serverNames、shortId 和私钥（缺失为 FAIL）；dest 与 SNI 不一致出 WARN；全部节点 dest 相同出 WARN（提示重建以轮换）。

Trojan WS TLS 入站已从安装器、一键命令和协议菜单中移除；`ENABLE_TROJAN` 与 `AUTO_ENABLE_TROJAN` 强制为 `0`，protocol-guard 的安全协议白名单也不再包含 Trojan。此限制针对本机 Trojan WS TLS 入站，不影响用户明确配置的上游链式代理类型。

默认不生成的协议：

- Shadowsocks-2022：默认关闭（`ENABLE_SHADOWSOCKS=0`）。流量特征最易被识别；需要时显式开启。
- Hysteria2：`ENABLE_HYSTERIA_BACKUP_NODES=1` 时，在可信 TLS 证书可用且 `HYSTERIA_OBFS_TYPE=salamander` 的条件下，为每个受管 VLESS 主节点创建独立的 HY2 客户端凭据，作为 UDP/QUIC 备用订阅链接；这些客户端共用同一个 HY2 入站、UDP 端口和 TLS SNI，并非额外 VPS。默认 Salamander 混淆；无可信证书时安全跳过。设 `ENABLE_HYSTERIA_BACKUP_NODES=0` 可禁用，`ENABLE_HYSTERIA=1` 可显式启用独立 HY2 主节点。
- VMess、明文（无 TLS/Reality）节点：永不生成；protocol-guard（`REQUIRE_SECURE_TRANSPORT=1`，默认开启）会禁用已出现的此类入站。Shadowsocks-2022 与 WireGuard 是协议层加密（AEAD/Noise），不在"明文"之列。

端口与 443 方案（下一步推荐，尚未实现）：

- 目前 Reality 在 8443 起的非标准端口（因为 Caddy 占了 443 服务面板/订阅/伪装站），自检会对此出一条 INFO 提示（不是 WARN/FAIL）。端口本身不是指纹——封锁靠协议特征识别，不是端口号；Reality 在 8443 上同样隐蔽，443 只是锦上添花（混入正常 HTTPS 流量）。
- `DOMAIN_PORT_REMAP` 默认是 `445:8454`：生成端口序列时只将命中的 445 映射到 8454，不改变其他端口的编号；安装、防火墙和域名证书端口计算共用该映射。已有服务器上的 445 入站需单独迁移并刷新订阅，不能仅靠更新脚本自动改写现有入站。
- 把 Reality 移到 443 需要先解决面板/订阅的去向（它们现在走 Caddy :443 的域名 HTTPS），涉及安装流程与 Caddy 配置的大改，未在本轮实现；等实测安装验证通过后再排期。

## 订阅运行方式

HY2 逐节点备用客户端必须通过 3X-UI 专用 clients/add API 创建并绑定到 HY2 入站，再从 inbounds/list 实时回读核验；新版 3X-UI 的 inbounds/update 不会保存 settings.clients 的修改。

- `/sub/` 是普通用户入口：先刷新当前 3X-UI 入站链接，再自动生成 Clash 3.5 短订阅。
- 直连订阅地址为 `/subscriptions/<SUBSCRIPTION_TOKEN>.b64`，令牌只保存在服务器 `.env` 文件中。
- 域名节点模式会把每一组完整生成的链接映射回 `SERVER_ALIASES`，不得再次展开已分组列表；十域名、双协议部署应发布 20 个节点，而不是 200 个。
- 公共刷新接口不接收输入，并受 `PUBLIC_LINK_REFRESH_INTERVAL` 限流（默认 60 秒）；配置编辑和转发管理继续使用 `SUB_CONFIG_ADMIN_TOKEN` 保护。

## Clash 路由、地区组与 DNS

- 3.5.yaml 会动态识别当前 VPS 的公网 IPv4/IPv6，并将 SERVER_ADDR、DOMAIN_NAMES、SERVER_ALIASES、TLS_SERVER_NAME 中的节点/管理域名作为端点例外；IP 与域名 DIRECT 规则放在用户规则前，域名同步进入 dns.fake-ip-filter。没有固定写死某台 VPS 的地址，迁移或换 IP 后重新运行规则脚本即可更新。
- 安装自检会进一步确认 VPS 端点 DIRECT 规则确实位于 `rules:` 最前面，避免被后续代理规则或 `MATCH` 覆盖。macOS 使用 Shadowrocket TUN 时，系统路由表仍可能显示 `utun`，普通 `ping` 也可能被 TUN 接管；实际检查公网链路应使用 `ping -b en0 -c 4 <VPS_IP>` 和 `nc -b en0 -vz <VPS_IP> 22`。一键安装运行在 VPS 上，不能替用户修改 Mac 本机的 Shadowrocket 配置或路由表。

- `k4q8c/sub/config/3.5.yaml` 是新安装使用的 3.5 规则模板。更新程序保留用户上传/编辑的完整配置，但 `scripts/upgrade-clash-rules.py` 会用标记块自动同步托管的 Geosite/GEOIP 应用规则、CN/GFW 规则和 VPS 端点 DIRECT 例外；用户自定义规则仍保留原有优先级。
- 托管应用规则使用 MetaCubeX geosite/geoip 数据：私有网段直连、广告分类、OpenAI、Telegram、YouTube、Netflix、Bahamut、Bilibili、Google、GitHub、Spotify、Twitter、TikTok、Pixiv、Microsoft、OneDrive、Apple、Steam 等按现有策略组分流；中国区 Apple/Microsoft/Steam 游戏分类跟随 `CN_TRAFFIC_MODE`（默认直连，严格模式拒绝）；GFW 规则之后用 `GEOSITE,geolocation-!cn` 兜底分流未命中的海外域名。
- 默认 `CN_TRAFFIC_MODE=direct`：`RULE-SET,kit-cn`、`GEOSITE,cn`、`DOMAIN-SUFFIX,cn` 和 `GEOIP,CN` 都走 `DIRECT`，中国大陆目的流量不会经过代理节点。`CN_TRAFFIC_MODE=reject` 是可选严格模式，会拒绝访问中国大陆目的 IP/域名，可能导致国内 App、支付、地图和 CDN 不可用。它只影响客户端访问的目的地，不会阻止中国大陆用户连接 VPS。
- `scripts/upgrade-clash-rules.py` 在安装、订阅刷新、协调更新和每日维护时更新规则数据；先备份，再原子替换；下载失败时保留最后一次有效规则数据，不重启 Xray。
- `subconfig-api` 与主机使用同一份 `3.5.yaml`、同一更新脚本和 `runtime/clash-rules.lock`。用户点击 `/sub/` 刷新时会强制检查最新规则（大文件刷新至少间隔 15 分钟）；Clash 客户端实际拉取 `/render/clash` 或短订阅时，若规则超过默认 1 小时未检查也会自动刷新。规则数据与配置都在服务端更新，订阅内容随即包含最新规则；客户端 geodata 仍按 24 小时周期自动更新。
- 默认 `CLASH_ALLOW_LAN=0`、`CLASH_DNS_LISTEN=127.0.0.1:1053`。确实需要局域网共享时，必须同时显式设 `CLASH_ALLOW_LAN=1` 和 `CLASH_DNS_LISTEN=0.0.0.0:1053`。
- 香港、日本、美国、台湾、新加坡、韩国及奈飞组按当前订阅节点备注自动识别；没有匹配到地区节点时回退到“手动切换”，不留无效节点名或仅 DIRECT 的空组。节点删除后，旧节点名会从组内清理。
- 手动修改 `.env` 中上述变量后，运行 `python3 scripts/upgrade-clash-rules.py` 重新应用；更新规则数据运行 `python3 scripts/upgrade-clash-rules.py --refresh`；检查运行 `python3 scripts/upgrade-clash-rules.py --check`。

## 更新与恢复

- 已安装主机更新命令：`curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- update`。
- 更新程序会保留 `.env`、`data/db`、`data/backups` 和 `site/sub/config/3.5.yaml`。
- 更新后依次验证：`./scripts/manage.sh refresh-links`、`docker compose ps`，以及客户端能否下载生成的短订阅。

## 亚马逊住宅 IP 强制全局命令

- 独立一键入口：`curl -fsSL https://raw.githubusercontent.com/kuhbsgeop/kljsadasdajdl/main/one-click.sh | sudo bash -s -- amazon-global`。
- 新主机会安装工具包、创建受管 VLESS Reality 节点并写入专用单节点 YAML；已安装主机只刷新现有亚马逊订阅，不重装整套服务。
- `scripts/amazon-global.sh` 选择第一条生成的 VLESS Reality 链接，再由 `scripts/amazon-global.py` 确定性生成 YAML。
- 客户端必须保持 Rule 模式；亚马逊域名规则和最终 `MATCH` 规则使用同一代理组，使全部应用流量都经过目标节点，不依赖 Mihomo 的隐式 `GLOBAL` 选择器。
- DNS 使用 Fake-IP 并启用 `respect-rules: true`；禁用 IPv6；Android 混合 TUN 使用 MTU 1400，并从 TUN 路由中排除代理端点 IP。
- 启用 `ENABLE_AMAZON_GLOBAL=1` 后，协调与安全更新流程会保留并刷新该订阅。

## Reality 客户端兼容性

- 除非所有客户端均确认支持较新的 Xray Reality ClientHello，否则保持 `REALITY_MIN_CLIENT_VERSION=1.8.2`。Xray 26.7.11 及更高版本的默认最低版本可能导致现有 Clash/Mihomo 客户端连接失败。
- `scripts/apply-presets.sh` 会为新 Reality 入站写入该值，并仅更新现有 `auto-vless-reality-*` 入站的 `streamSettings.realitySettings.minClientVer`；客户端 UUID、Reality 密钥、短 ID、端口和订阅地址均保持不变。
- 安全更新会执行协调流程，因此现有部署在更新后也会自动获得该兼容性修复。

## 敏感交接记录

- 不得把真实凭据提交到 GitHub。每台部署主机的面板账号、订阅令牌、亚马逊全局令牌和源 VLESS 链接、规则编辑令牌、API 令牌、VPS 登录密码、RustDesk 设备 ID、公钥、密码可用性说明和备份位置，统一记录到 `/opt/3xui-selfhost-kit/runtime/install-summary.txt`、`/opt/3xui-selfhost-kit/runtime/amazon-global.txt` 及 `/opt/3xui-selfhost-kit/.env`。
- 含凭据文件必须归 root 所有并保持 `600` 权限；每次凭据或端点变化后同步更新。
- RustDesk OSS 服务端数据库只保存设备 ID、设备身份公钥等注册信息，不保存客户端无人值守访问密码。密码必须在被控设备本机查看或重新设置，交接记录中不得伪造未知密码。

## RustDesk 客户端与网页端

- 原生客户端继续使用 `ID Server: 域名:21116`、`Relay Server: 域名:21117` 和服务器配置公钥；不要把网页端 WSS 路径写进原生客户端。
- `https://rustdesk.com/web/` 的 `ID Server` 只填写域名且不带端口，`API Server` 留空，并填写同一份服务器配置公钥。
- HTTPS 站点必须提供 `wss://域名/ws/id` 与 `wss://域名/ws/relay`；Caddy 分别反向代理到本机 `21118` 和 `21119`。
- 修改域名或重建 Caddy 配置后，运行 `./scripts/domain-cert.sh --auto`，再用 WebSocket Upgrade 请求确认两个路径均返回 `101 Switching Protocols`。

## 主机稳定性与减少不必要的服务重启

- 普通预设同步仅在 API 确认成功写入核心配置时才请求一次显式 Xray 重启；无写入时跳过。已经一致的路由模板及内置订阅设置跳过写入。例外：证书真实续期、核心镜像更新和实际入站变更仍可能短暂中断连接。
- 安全更新的 reconcile 不重复调用域名阶段的预设和订阅同步，保留单次独立同步及结果检查。
- 主机健康 timer 每分钟记录系统启动标识、运行时长、Xray PID、可用内存、网卡错误及 TCP/UDP 累计计数。使用 `journalctl -u 3xui-host-health.service` 查询历史。采样不重启 Xray、不清空连接跟踪表、不记录客户端地址或流量内容；累计计数需比较相邻样本，不能直接归因于某次故障。
- 健康检查同时读取本机 `.env` 中启用的 `DOMAIN_PORT_REMAP`，逐个核对映射目标端口是否由 Xray 在本机监听；缺失时只写入 WARNING，不自动重启核心、不修改路由/防火墙，也不向公网或第三方发送探测流量。默认 `8447:8456` 已用于替代不稳定端口，安装、预设、菜单、域名证书和订阅配置必须保持一致。
- 这些服务端记录无法单独证明外部网络中断，仍需独立客户端或运营商探测；不因单次异常自动重启主机。

## 2026-08-25 RustDesk 中断诊断与修复

- 部署主机：`64.176.217.138`，Debian 13，Vultr VC2，物理内存约 458 MiB，同时承载 3x-ui/Xray、Caddy 和 RustDesk OSS。
- 诊断时 RustDesk 使用 `rustdesk/rustdesk-server:1.1.15`。`hbbs` 和 `hbbr` 当前未循环重启，TCP 21115 至 21119、UDP 21116 均已监听并由 UFW 放行。
- 当前反复中断主要发生在 `14.120.55.194` 到该美国 VPS 的跨境链路：30 次探测丢包 13.3%，RTT 约 231 ms；21117 会话存在重传、丢包和长时间 `LAST-ACK`。抓包确认客户端侧先发送 FIN，服务端没有主动踢出会话。
- 注册设备曾把 RustDesk 流量通过同一 VPS 上的 3x-ui 代理回送，导致国内设备无法优先直连并被迫绕美国中继。客户端应把 RustDesk 进程以及 `64.176.217.138/32` 的 21115 至 21119 端口设为直连；如仍需中继，应迁移到香港、日本或中国优化线路节点。
- 历史数据目录保留 `hbbs` 崩溃转储。2026-08-14 曾四次出现 `memory allocation of 488135971 bytes failed`；主机也发生过 OOM。服务端默认镜像已升级到 `rustdesk/rustdesk-server:1.1.16`，后续应把 VPS 内存提升到至少 1 GiB，建议 2 GiB。
- 设备 `1934025127` 曾出现四次 `invalid key`。如该设备仍在使用，应确认只有一个有效 RustDesk 实例使用该 ID，并在客户端重新填写本服务器配置公钥；不要复制另一台设备的 RustDesk 配置目录。
- 2026-08-25 13:35 左右 VPS 发生一次没有正常关机日志的强制重启；应在 Vultr 控制台继续核对人工操作和宿主机事件。
- 升级前备份目录、实际部署版本、容器校验结果、设备 ID、服务器配置公钥和密码说明必须继续写入部署机 `runtime/install-summary.txt`，不得写入公开仓库。
