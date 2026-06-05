# HAProxy + Caddy 自动化脚本审计报告

审计对象：

- 原始部署文档：`B:\11\haproxy_new_vps_deploy.md`
- 原始脚本：Codex 附件 `pasted-text.txt`
- 优化产物：`gateway_manager.sh`

## 主要问题

### 1. 原脚本没有严格错误处理

原脚本没有 `set -euo pipefail`。`apt`、`curl`、`gpg`、`caddy`、`haproxy` 任一步失败后，脚本仍可能继续往下执行，最后表现为“看起来安装完成”，实际配置不完整。

影响：

- Caddy 官方源添加失败后仍继续安装。
- HAProxy/Caddy 配置写入失败后仍可能 restart。
- 管理员较难定位真正失败点。

优化版处理：

- 使用 `set -Eeuo pipefail`。
- 关键命令失败立即停止。
- 输出明确的 `[INFO] / [OK] / [WARN] / [FAIL]` 状态。

### 2. 原脚本直接修改线上配置，验证滞后

原脚本在初始化和添加线路时直接写入 `/etc/haproxy/haproxy.cfg`，然后才检查或重启。添加 SNI 路由时，先 `sed -i` 修改线上文件，再 `cat >>` 追加 backend。

影响：

- 一旦新配置语法错误，线上配置已经被污染。
- 原回滚只删除 frontend 规则，backend 残留。
- 多次失败后配置文件会越来越脏。

优化版处理：

- 所有 HAProxy/Caddy 配置先写入临时文件。
- `haproxy -c -f <tmp>` 或 `caddy validate --config <tmp>` 通过后才覆盖正式文件。
- 覆盖前自动备份。
- 添加和删除线路都采用“生成临时配置 -> 验证 -> 安装 -> reload”的流程。

### 3. 输入缺少校验，可能生成无效配置

原脚本直接使用用户输入的 `FAKE_DOMAIN`、`SNI_DOMAIN`、`TARGET_IP_PORT`，没有校验域名、端口或格式。

影响：

- 输入空格、斜杠、特殊字符可能破坏 `sed` 或 HAProxy 配置。
- 端口超范围仍会写入配置。
- `grep -q "$SNI_DOMAIN"` 使用正则匹配，可能误判重复。

优化版处理：

- 域名统一转小写并校验完整 FQDN。
- 落地目标校验为 `host:port`，端口限制 `1-65535`。
- backend 名称从域名安全生成。
- 重复检测使用固定字符串和明确 backend 检查。

### 4. 服务配置缺少可重复执行能力

原脚本多次初始化会覆盖配置，但没有清晰的幂等边界，也没有对系统环境做完整判断。

影响：

- 重复运行可能覆盖已有配置。
- 非 Debian/Ubuntu 或非 systemd 环境下失败不清楚。
- Caddy 已安装时仍重复添加安装源。

优化版处理：

- 初始化前检查 root、systemd、Debian/Ubuntu 系。
- Caddy 已存在时跳过安装。
- 每次覆盖正式配置前备份。
- 支持交互菜单，也支持命令行子命令。

### 5. HTTPS 伪装站证书逻辑需要澄清

原始文档和脚本把 Caddy 配置为 `https://127.0.0.1:8443 { tls internal }`。这能让本机 `curl -k` 通过，但浏览器访问 `https://fcjp.xiaofujie.dpdns.org` 时通常会遇到不受信任证书。

影响：

- 如果目标是浏览器正常打开伪装站，`tls internal` 不够。
- “未知 SNI 一定显示伪装站”在公开可信证书体系下并不总是成立；客户端请求未知域名时，证书匹配天然受限。

优化版处理：

- Caddy 使用真实伪装域名，并通过全局 `http_port 8080`、`https_port 8443` 只监听本地端口。
- Caddy 同时保留 `https://` catch-all + `tls internal`，用于未知 SNI 的默认回落；真实伪装域名仍优先使用 ACME 公网可信证书。
- HAProxy 仍接管公网 80/443 并转发到 Caddy。
- 报告中保留证书限制说明：DNS 和 80/443 必须先通，Caddy 才能完成 ACME 签发。

## 优化版新增能力

- `sudo ./gateway_manager.sh`：打开交互菜单。
- `sudo ./gateway_manager.sh init`：初始化 HAProxy + Caddy。
- `sudo ./gateway_manager.sh add DOMAIN HOST:PORT`：添加 SNI 转发。
- `sudo ./gateway_manager.sh remove DOMAIN`：删除 SNI 转发。
- `sudo ./gateway_manager.sh status`：查看服务状态和已配置线路。
- `sudo ./gateway_manager.sh validate`：验证 HAProxy/Caddy 配置。
- 落地目标支持 `host:port` 和 `[IPv6]:port`。

## 本地验证结果

已完成：

- `bash -n gateway_manager.sh` 通过。
- `--help` 入口测试通过。
- 确认脚本为 LF 换行，适合 Linux 执行。

未完成：

- 本机没有 `shellcheck`，未做 ShellCheck 规则扫描。
- 未在真实 VPS 上执行安装流程；涉及 `apt`、`systemctl`、公网 DNS、ACME 签发，需要在目标机器上验证。
