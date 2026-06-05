# HAProxy + Caddy 443 统一入口完整部署文档

本文档以一台新的 Debian/Ubuntu VPS 作为网关机为例。目标是：

- 公网 `80/443` 由 HAProxy 监听。
- Caddy 只监听本机端口，负责默认站页面和证书签发。
- 不同入口子域名使用同一个 `443` 端口。
- HAProxy 根据 TLS SNI 把流量转发到不同落地服务器。
- 未命中的 SNI 默认回落到 Caddy 默认站。

## 1. 架构

```text
客户端
  |
  |  cdn01.xiaofujie.dpdns.org:443
  |  cdn02.xiaofujie.dpdns.org:443
  |  cdn03.xiaofujie.dpdns.org:443
  v
新 VPS：HAProxy 监听公网 80/443
  |
  |-- SNI=cdn01.xiaofujie.dpdns.org -> 38.65.93.71:12531
  |-- SNI=cdn02.xiaofujie.dpdns.org -> uscc.keyun520.dpdns.org:45211
  |-- SNI=cdn03.xiaofujie.dpdns.org -> ushome.xiaofujie.dpdns.org:45004
  |-- SNI=cdn04.xiaofujie.dpdns.org -> gl.keyun520.dpdns.org:52103
  |
  `-- 未命中 -> Caddy 默认站 127.0.0.1:8443
```

## 2. DNS 设置

把以下记录都解析到新 VPS 的公网 IP。

```text
fcjp    A    新 VPS IP
cdn01   A    新 VPS IP
cdn02   A    新 VPS IP
cdn03   A    新 VPS IP
cdn04   A    新 VPS IP
```

如果使用 Cloudflare，请先设置为：

```text
DNS only / 灰云
```

不要开橙云，除非你明确知道你的协议可以被 Cloudflare 代理。

检查 DNS：

```bash
dig fcjp.xiaofujie.dpdns.org +short
dig cdn01.xiaofujie.dpdns.org +short
dig cdn02.xiaofujie.dpdns.org +short
dig cdn03.xiaofujie.dpdns.org +short
dig cdn04.xiaofujie.dpdns.org +short
```

如果 VPS 没有 `dig`：

```bash
apt-get update -y
apt-get install -y dnsutils
```

## 3. 云安全组和系统防火墙

云厂商安全组至少开放：

```text
22/tcp
80/tcp
443/tcp
```

如果使用 UFW：

```bash
apt-get update -y
apt-get install -y ufw
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable
ufw status verbose
```

## 4. 新 VPS 从零开始部署

登录 VPS：

```bash
ssh root@新VPS_IP
```

初始化基础工具：

```bash
sudo -i
apt-get update -y
apt-get install -y git curl ca-certificates vim nano net-tools socat
timedatectl set-timezone Asia/Tokyo
```

拉取仓库：

```bash
git clone https://github.com/xiaofujie369/gateway_manager.git
cd gateway_manager
chmod +x gateway_manager.sh
```

初始化 HAProxy + Caddy：

```bash
./gateway_manager.sh init
```

提示输入默认站域名时输入：

```text
fcjp.xiaofujie.dpdns.org
```

初始化会自动完成：

- 安装 HAProxy。
- 安装 Caddy 官方 stable 源和 Caddy。
- 创建 `/var/www/fake-site/index.html`。
- 写入 `/etc/haproxy/haproxy.cfg`。
- 写入 `/etc/caddy/Caddyfile`。
- 启动并启用 `haproxy`、`caddy`。
- 覆盖正式配置前自动备份旧配置。

## 5. 添加当前四条线路

```bash
./gateway_manager.sh add cdn01.xiaofujie.dpdns.org 38.65.93.71:12531
./gateway_manager.sh add cdn02.xiaofujie.dpdns.org uscc.keyun520.dpdns.org:45211
./gateway_manager.sh add cdn03.xiaofujie.dpdns.org ushome.xiaofujie.dpdns.org:45004
./gateway_manager.sh add cdn04.xiaofujie.dpdns.org gl.keyun520.dpdns.org:52103
```

IPv6 落地示例：

```bash
./gateway_manager.sh add cdn06.xiaofujie.dpdns.org '[2001:db8::10]:443'
```

## 6. 检查配置和服务状态

检查 HAProxy 和 Caddy 配置：

```bash
./gateway_manager.sh validate
```

查看状态和线路：

```bash
./gateway_manager.sh status
```

查看端口监听：

```bash
ss -lntp | grep -E ':80|:443|:8080|:8443|haproxy|caddy'
```

预期：

```text
*:80              haproxy
*:443             haproxy
127.0.0.1:8080    caddy
127.0.0.1:8443    caddy
```

查看服务：

```bash
systemctl status haproxy --no-pager
systemctl status caddy --no-pager
```

查看日志：

```bash
journalctl -u haproxy -n 100 --no-pager
journalctl -u caddy -n 100 --no-pager
```

实时日志：

```bash
journalctl -u haproxy -f
journalctl -u caddy -f
```

## 7. 测试默认站

本机测试：

```bash
curl -I http://127.0.0.1:8080
curl -k -I https://127.0.0.1:8443
```

外部测试：

```bash
curl -I http://fcjp.xiaofujie.dpdns.org
curl -I https://fcjp.xiaofujie.dpdns.org
```

如果 HTTPS 证书还没签发成功，先看 Caddy 日志：

```bash
journalctl -u caddy -n 200 --no-pager
```

常见原因：

- DNS 还没解析到新 VPS。
- 云安全组没有开放 `80/443`。
- Cloudflare 开了橙云。
- 80 或 443 没有正确转发到 Caddy。

## 8. 测试 SNI 分流

测试 443 连通性：

```bash
nc -vz cdn01.xiaofujie.dpdns.org 443
nc -vz cdn02.xiaofujie.dpdns.org 443
nc -vz cdn03.xiaofujie.dpdns.org 443
nc -vz cdn04.xiaofujie.dpdns.org 443
```

如果没有 `nc`：

```bash
apt-get install -y netcat-openbsd
```

测试 TLS SNI 握手：

```bash
openssl s_client -connect cdn01.xiaofujie.dpdns.org:443 -servername cdn01.xiaofujie.dpdns.org </dev/null
openssl s_client -connect cdn02.xiaofujie.dpdns.org:443 -servername cdn02.xiaofujie.dpdns.org </dev/null
openssl s_client -connect cdn03.xiaofujie.dpdns.org:443 -servername cdn03.xiaofujie.dpdns.org </dev/null
openssl s_client -connect cdn04.xiaofujie.dpdns.org:443 -servername cdn04.xiaofujie.dpdns.org </dev/null
```

注意：`nc` 只能证明 TCP 端口通，不代表上层协议参数一定正确。最终仍要用客户端配置实测。

## 9. 客户端填写方式

新方案统一写：

```text
cdn01.xiaofujie.dpdns.org:443
cdn02.xiaofujie.dpdns.org:443
cdn03.xiaofujie.dpdns.org:443
cdn04.xiaofujie.dpdns.org:443
```

不再写：

```text
fcjp.xiaofujie.dpdns.org:30807
fcjp.xiaofujie.dpdns.org:41965
fcjp.xiaofujie.dpdns.org:62027
```

## 10. 普通 TLS 落地证书说明

如果落地协议需要真实 TLS 证书，例如：

```text
Trojan
VLESS + TLS
NaiveProxy
AnyTLS
```

那么落地服务器最好持有入口域名证书。例如客户端连：

```text
cdn01.xiaofujie.dpdns.org:443
```

HAProxy 转发到：

```text
38.65.93.71:12531
```

落地端应能使用 `cdn01.xiaofujie.dpdns.org` 对应证书。

使用 acme.sh 申请证书示例：

```bash
curl https://get.acme.sh | sh
source ~/.bashrc
```

如果要在中转机临时用 standalone 方式申请：

```bash
systemctl stop haproxy

~/.acme.sh/acme.sh --issue \
  -d cdn01.xiaofujie.dpdns.org \
  --standalone

systemctl start haproxy
```

复制证书到落地端：

```bash
ssh root@38.65.93.71 "mkdir -p /etc/xray/certs/cdn01.xiaofujie.dpdns.org"

scp /root/.acme.sh/cdn01.xiaofujie.dpdns.org_ecc/fullchain.cer \
  root@38.65.93.71:/etc/xray/certs/cdn01.xiaofujie.dpdns.org/fullchain.cer

scp /root/.acme.sh/cdn01.xiaofujie.dpdns.org_ecc/cdn01.xiaofujie.dpdns.org.key \
  root@38.65.93.71:/etc/xray/certs/cdn01.xiaofujie.dpdns.org/private.key
```

## 11. Reality 落地说明

如果落地是：

```text
VLESS + Reality
```

通常不需要在落地端配置真实证书。重点是客户端和落地端参数一致：

```text
serverName
publicKey
shortId
fingerprint
```

HAProxy 只做 TCP 透传，不解密 TLS，不配置 Reality 参数。

## 12. 新增、删除、修改线路

新增线路：

```bash
./gateway_manager.sh add cdn05.xiaofujie.dpdns.org 1.2.3.4:56789
```

删除线路：

```bash
./gateway_manager.sh remove cdn05.xiaofujie.dpdns.org
```

修改线路可以先删后加：

```bash
./gateway_manager.sh remove cdn05.xiaofujie.dpdns.org
./gateway_manager.sh add cdn05.xiaofujie.dpdns.org 5.6.7.8:443
```

每次操作后检查：

```bash
./gateway_manager.sh validate
./gateway_manager.sh status
```

## 13. 备份和回滚

脚本每次覆盖正式配置前都会生成类似下面的备份：

```text
/etc/haproxy/haproxy.cfg.bak.2026-06-06-120000
/etc/caddy/Caddyfile.bak.2026-06-06-120000
```

查看备份：

```bash
ls -lah /etc/haproxy/haproxy.cfg.bak.*
ls -lah /etc/caddy/Caddyfile.bak.*
```

回滚 HAProxy：

```bash
cp -a /etc/haproxy/haproxy.cfg.bak.需要回滚的时间 /etc/haproxy/haproxy.cfg
haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl restart haproxy
```

回滚 Caddy：

```bash
cp -a /etc/caddy/Caddyfile.bak.需要回滚的时间 /etc/caddy/Caddyfile
caddy validate --config /etc/caddy/Caddyfile
systemctl restart caddy
```

完全停止网关：

```bash
systemctl stop haproxy
systemctl stop caddy
```

## 14. 更新脚本

进入仓库目录：

```bash
cd /root/gateway_manager
git pull
chmod +x gateway_manager.sh
./gateway_manager.sh validate
```

## 15. 一次性完整命令示例

下面这段适合 DNS 已经配好、安全组已开放的新 VPS。

```bash
sudo -i

apt-get update -y
apt-get install -y git curl ca-certificates vim nano net-tools socat dnsutils netcat-openbsd
timedatectl set-timezone Asia/Tokyo

git clone https://github.com/xiaofujie369/gateway_manager.git
cd gateway_manager
chmod +x gateway_manager.sh

./gateway_manager.sh init

./gateway_manager.sh add cdn01.xiaofujie.dpdns.org 38.65.93.71:12531
./gateway_manager.sh add cdn02.xiaofujie.dpdns.org uscc.keyun520.dpdns.org:45211
./gateway_manager.sh add cdn03.xiaofujie.dpdns.org ushome.xiaofujie.dpdns.org:45004
./gateway_manager.sh add cdn04.xiaofujie.dpdns.org gl.keyun520.dpdns.org:52103

./gateway_manager.sh validate
./gateway_manager.sh status

ss -lntp | grep -E ':80|:443|:8080|:8443|haproxy|caddy'
curl -I http://fcjp.xiaofujie.dpdns.org
curl -I https://fcjp.xiaofujie.dpdns.org

nc -vz cdn01.xiaofujie.dpdns.org 443
nc -vz cdn02.xiaofujie.dpdns.org 443
nc -vz cdn03.xiaofujie.dpdns.org 443
nc -vz cdn04.xiaofujie.dpdns.org 443
```

## 16. 常见问题

### HAProxy 启动失败

```bash
haproxy -c -f /etc/haproxy/haproxy.cfg
journalctl -u haproxy -n 100 --no-pager
```

### Caddy 证书失败

```bash
journalctl -u caddy -n 200 --no-pager
dig fcjp.xiaofujie.dpdns.org +short
ss -lntp | grep -E ':80|:443|:8080|:8443'
```

确认：

- `fcjp.xiaofujie.dpdns.org` 指向新 VPS。
- 公网 `80/443` 已开放。
- HAProxy 正在监听公网 `80/443`。
- Caddy 正在监听 `127.0.0.1:8080` 和 `127.0.0.1:8443`。

### 添加线路失败

```bash
./gateway_manager.sh validate
grep -n "cdn01.xiaofujie.dpdns.org" /etc/haproxy/haproxy.cfg
```

检查：

- 域名是否重复。
- 目标端口是否是 `1-65535`。
- IPv6 是否使用 `[IPv6]:port` 格式。

