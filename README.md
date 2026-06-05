# Gateway Manager

`gateway_manager.sh` 是一个 Debian/Ubuntu VPS 上的 HAProxy + Caddy 网关管理脚本，用于把公网 `80/443` 交给 HAProxy，并按 TLS SNI 把不同入口域名转发到不同落地 `host:port`。

## 功能

- 初始化 HAProxy + Caddy。
- Caddy 只监听本机 `127.0.0.1:8080` 和 `127.0.0.1:8443`。
- HAProxy 接管公网 `80/443`。
- 按 SNI 域名分流到不同后端。
- 未命中 SNI 默认回落到 Caddy 默认站。
- 添加、删除、查看、验证线路。
- 配置写入前自动语法检查，正式覆盖前自动备份。

## 快速部署

```bash
sudo -i
apt-get update -y
apt-get install -y git curl ca-certificates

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
```

初始化时输入默认站域名：

```text
fcjp.xiaofujie.dpdns.org
```

## 常用命令

```bash
sudo ./gateway_manager.sh
sudo ./gateway_manager.sh init
sudo ./gateway_manager.sh add cdn05.xiaofujie.dpdns.org 1.2.3.4:56789
sudo ./gateway_manager.sh add cdn06.xiaofujie.dpdns.org '[2001:db8::10]:443'
sudo ./gateway_manager.sh remove cdn05.xiaofujie.dpdns.org
sudo ./gateway_manager.sh status
sudo ./gateway_manager.sh validate
```

完整部署文档见 [DEPLOYMENT.md](DEPLOYMENT.md)，脚本审计说明见 [AUDIT.md](AUDIT.md)。
