#!/usr/bin/env bash

# HAProxy + Caddy gateway manager.
# - Public 80/443 are owned by HAProxy.
# - Caddy listens on 127.0.0.1:8080 and 127.0.0.1:8443.
# - HAProxy routes TLS traffic by SNI.

set -Eeuo pipefail
IFS=$'\n\t'

readonly HAPROXY_CONF="/etc/haproxy/haproxy.cfg"
readonly CADDY_CONF="/etc/caddy/Caddyfile"
readonly SITE_ROOT="/var/www/fake-site"
readonly SNI_RULES_START="# --- SNI RULES START ---"
readonly SNI_RULES_END="# --- SNI RULES END ---"
readonly BACKENDS_START="# --- BACKENDS START ---"
readonly BACKENDS_END="# --- BACKENDS END ---"

if [[ -t 1 ]]; then
    readonly GREEN=$'\033[0;32m'
    readonly RED=$'\033[0;31m'
    readonly YELLOW=$'\033[1;33m'
    readonly BLUE=$'\033[0;34m'
    readonly NC=$'\033[0m'
else
    readonly GREEN=""
    readonly RED=""
    readonly YELLOW=""
    readonly BLUE=""
    readonly NC=""
fi

info() { printf '%s[INFO]%s %s\n' "$BLUE" "$NC" "$*"; }
ok() { printf '%s[ OK ]%s %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$YELLOW" "$NC" "$*"; }
die() {
    printf '%s[FAIL]%s %s\n' "$RED" "$NC" "$*" >&2
    exit 1
}

require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 ]] || die "请使用 root 权限运行：sudo $0"
}

require_systemd() {
    command -v systemctl >/dev/null 2>&1 || die "未检测到 systemctl，此脚本面向 Debian/Ubuntu systemd VPS。"
}

require_debian_like() {
    [[ -r /etc/os-release ]] || die "无法读取 /etc/os-release。"
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}" in
        debian | ubuntu) ;;
        *)
            case " ${ID_LIKE:-} " in
                *" debian "*) ;;
                *) die "当前系统不是 Debian/Ubuntu 系，检测到 ID=${ID:-unknown}。" ;;
            esac
            ;;
    esac
}

have_cmd() {
    command -v "$1" >/dev/null 2>&1
}

timestamp() {
    date +%F-%H%M%S
}

backup_file() {
    local file=$1
    if [[ -f "$file" ]]; then
        local backup="${file}.bak.$(timestamp)"
        cp -a -- "$file" "$backup"
        ok "已备份 $file -> $backup"
    fi
}

normalize_domain() {
    local domain=$1
    domain=${domain%.}
    printf '%s' "$domain" | tr '[:upper:]' '[:lower:]'
}

valid_domain() {
    local domain
    domain=$(normalize_domain "$1")
    [[ ${#domain} -le 253 ]] || return 1
    [[ $domain =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ ]]
}

valid_target() {
    local target=$1
    local port
    [[ $target != *' '* ]] || return 1

    if [[ $target =~ ^[A-Za-z0-9._-]+:([0-9]{1,5})$ ]]; then
        port=${BASH_REMATCH[1]}
    elif [[ $target =~ ^\[[0-9A-Fa-f:.]+\]:([0-9]{1,5})$ ]]; then
        port=${BASH_REMATCH[1]}
    else
        return 1
    fi

    ((port >= 1 && port <= 65535))
}

backend_name_for_domain() {
    local domain=$1
    domain=$(normalize_domain "$domain")
    printf 'node_%s' "${domain//[^a-z0-9]/_}"
}

prompt_domain() {
    local prompt=$1
    local value
    while true; do
        read -r -p "$prompt" value
        value=$(normalize_domain "$value")
        if valid_domain "$value"; then
            printf '%s' "$value"
            return
        fi
        warn "域名格式不合法，请输入类似 cdn01.example.com 的完整域名。"
    done
}

prompt_target() {
    local prompt=$1
    local value
    while true; do
        read -r -p "$prompt" value
        if valid_target "$value"; then
            printf '%s' "$value"
            return
        fi
        warn "目标地址格式不合法，请输入 host:port 或 [IPv6]:port，例如 38.65.93.71:12531。"
    done
}

install_base_packages() {
    export DEBIAN_FRONTEND=noninteractive
    info "更新 APT 并安装基础依赖..."
    apt-get update -y
    apt-get install -y \
        apt-transport-https \
        ca-certificates \
        curl \
        debian-archive-keyring \
        debian-keyring \
        gnupg \
        haproxy \
        lsb-release \
        net-tools \
        socat \
        vim \
        wget
}

install_caddy() {
    export DEBIAN_FRONTEND=noninteractive

    if have_cmd caddy; then
        ok "Caddy 已安装，跳过安装步骤。"
        return
    fi

    info "安装 Caddy 官方 stable 源..."
    install -d -m 0755 /usr/share/keyrings /etc/apt/sources.list.d
    curl -fsSL 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
        | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -fsSL 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
        > /etc/apt/sources.list.d/caddy-stable.list

    apt-get update -y
    apt-get install -y caddy
}

write_fake_site() {
    info "写入伪装站静态页面..."
    install -d -m 0755 "$SITE_ROOT"
    cat > "$SITE_ROOT/index.html" <<'HTML'
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <title>Service Online</title>
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <style>
    :root { color-scheme: light; }
    body {
      margin: 0;
      font-family: Arial, "Noto Sans", sans-serif;
      background: #f6f7fb;
      color: #222;
    }
    main {
      max-width: 760px;
      margin: 12vh auto;
      padding: 42px;
      background: #fff;
      border: 1px solid #e8eaf0;
      box-shadow: 0 14px 38px rgba(0, 0, 0, .08);
    }
    h1 { margin: 0 0 14px; font-size: 30px; }
    p { line-height: 1.8; color: #555; font-size: 16px; }
    .tag {
      display: inline-block;
      margin-top: 12px;
      padding: 8px 12px;
      background: #f0f2f5;
      color: #666;
      font-size: 13px;
    }
  </style>
</head>
<body>
  <main>
    <h1>Service Online</h1>
    <p>This service is running normally.</p>
    <p>Please contact the administrator if you need support.</p>
    <span class="tag">Status: Available</span>
  </main>
</body>
</html>
HTML
}

build_caddy_config() {
    local fake_domain=$1
    cat <<EOF
{
    http_port 8080
    https_port 8443
}

http:// {
    bind 127.0.0.1
    encode gzip zstd
    root * $SITE_ROOT
    file_server
}

$fake_domain {
    bind 127.0.0.1
    encode gzip zstd
    root * $SITE_ROOT
    file_server
}

https:// {
    bind 127.0.0.1
    tls internal
    encode gzip zstd
    root * $SITE_ROOT
    file_server
}
EOF
}

write_caddy_config() {
    local fake_domain=$1
    local tmp
    tmp=$(mktemp)
    build_caddy_config "$fake_domain" > "$tmp"

    caddy fmt --overwrite "$tmp" >/dev/null
    caddy validate --config "$tmp" >/dev/null

    backup_file "$CADDY_CONF"
    install -m 0644 "$tmp" "$CADDY_CONF"
    rm -f "$tmp"
    ok "Caddy 配置已写入 $CADDY_CONF"
}

build_haproxy_config() {
    local fake_domain=$1
    cat <<EOF
global
    log /dev/log local0
    log /dev/log local1 notice
    daemon
    maxconn 50000

defaults
    log global
    mode tcp
    option tcplog
    timeout connect 10s
    timeout client 300s
    timeout server 300s

frontend http_80
    bind *:80
    mode tcp
    default_backend fake_http

frontend https_443
    bind *:443
    mode tcp

    tcp-request inspect-delay 5s
    tcp-request content accept if { req.ssl_hello_type 1 }

    use_backend fake_https if { req.ssl_sni -i $fake_domain }

    $SNI_RULES_START
    # 新增的 SNI 规则会自动插入到这里
    $SNI_RULES_END

    default_backend fake_https

backend fake_http
    mode tcp
    server fake_http 127.0.0.1:8080 check

backend fake_https
    mode tcp
    server fake_https 127.0.0.1:8443 check

$BACKENDS_START
# 新增的落地节点会自动插入到这里
$BACKENDS_END
EOF
}

write_haproxy_config() {
    local fake_domain=$1
    local tmp
    tmp=$(mktemp)
    build_haproxy_config "$fake_domain" > "$tmp"
    haproxy -c -f "$tmp" >/dev/null

    backup_file "$HAPROXY_CONF"
    install -m 0644 "$tmp" "$HAPROXY_CONF"
    rm -f "$tmp"
    ok "HAProxy 配置已写入 $HAPROXY_CONF"
}

restart_service() {
    local service=$1
    systemctl enable "$service" >/dev/null
    systemctl restart "$service"
    ok "$service 已启动并设为开机自启。"
}

reload_haproxy() {
    if systemctl reload haproxy >/dev/null 2>&1; then
        ok "HAProxy 已平滑 reload。"
    else
        warn "HAProxy reload 不可用，改用 restart。"
        systemctl restart haproxy
        ok "HAProxy 已 restart。"
    fi
}

init_env() {
    require_root
    require_systemd
    require_debian_like

    local fake_domain
    fake_domain=$(prompt_domain "请输入伪装站域名，例如 fcjp.xiaofujie.dpdns.org: ")

    install_base_packages
    install_caddy
    write_fake_site
    write_haproxy_config "$fake_domain"
    restart_service haproxy
    write_caddy_config "$fake_domain"
    restart_service caddy
    reload_haproxy

    ok "初始化完成。请确认 DNS 已指向本 VPS，并检查：curl -I http://$fake_domain"
    warn "HTTPS 伪装站证书需要 Caddy 成功完成 ACME 签发；DNS 或 80/443 未通时会失败，修复后重启 caddy 即可重试。"
}

ensure_haproxy_markers() {
    [[ -f "$HAPROXY_CONF" ]] || die "未找到 $HAPROXY_CONF，请先初始化。"
    grep -Fq "$SNI_RULES_START" "$HAPROXY_CONF" || die "HAProxy 配置缺少 SNI 起始标记。"
    grep -Fq "$SNI_RULES_END" "$HAPROXY_CONF" || die "HAProxy 配置缺少 SNI 结束标记。"
    grep -Fq "$BACKENDS_END" "$HAPROXY_CONF" || die "HAProxy 配置缺少 backend 结束标记。"
}

domain_exists() {
    local domain=$1
    grep -Fq "req.ssl_sni -i $domain" "$HAPROXY_CONF"
}

add_sni_route_args() {
    local sni_domain=$1
    local target=$2
    local backend

    sni_domain=$(normalize_domain "$sni_domain")
    valid_domain "$sni_domain" || die "入口 SNI 域名格式不合法：$sni_domain"
    valid_target "$target" || die "落地目标格式不合法：$target"
    ensure_haproxy_markers

    if domain_exists "$sni_domain"; then
        die "该 SNI 域名已存在：$sni_domain"
    fi

    backend=$(backend_name_for_domain "$sni_domain")
    if grep -Eq "^backend[[:space:]]+$backend$" "$HAPROXY_CONF"; then
        die "backend 名称已存在：$backend"
    fi

    local tmp
    tmp=$(mktemp)
    awk \
        -v rules_end="$SNI_RULES_END" \
        -v backends_end="$BACKENDS_END" \
        -v backend="$backend" \
        -v domain="$sni_domain" \
        -v target="$target" '
        $0 == rules_end {
            print "    use_backend " backend " if { req.ssl_sni -i " domain " }"
            print
            next
        }
        $0 == backends_end {
            print ""
            print "backend " backend
            print "    mode tcp"
            print "    server " backend " " target " check"
            print ""
            print
            next
        }
        { print }
    ' "$HAPROXY_CONF" > "$tmp"

    if haproxy -c -f "$tmp"; then
        backup_file "$HAPROXY_CONF"
        install -m 0644 "$tmp" "$HAPROXY_CONF"
        rm -f "$tmp"
        reload_haproxy
        ok "已添加：$sni_domain:443 -> $target"
    else
        rm -f "$tmp"
        die "新配置未通过 haproxy 语法检查，未写入线上配置。"
    fi
}

add_sni_route() {
    require_root
    local sni_domain target
    sni_domain=$(prompt_domain "请输入入口 SNI 域名，例如 cdn01.example.com: ")
    target=$(prompt_target "请输入落地目标 host:port，例如 38.65.93.71:12531: ")
    add_sni_route_args "$sni_domain" "$target"
}

remove_sni_route_args() {
    local sni_domain=$1
    local backend

    sni_domain=$(normalize_domain "$sni_domain")
    valid_domain "$sni_domain" || die "入口 SNI 域名格式不合法：$sni_domain"
    ensure_haproxy_markers

    backend=$(awk -v domain="$sni_domain" '
        $0 ~ "req.ssl_sni -i " domain {
            for (i = 1; i <= NF; i++) {
                if ($i == "use_backend") {
                    print $(i + 1)
                    exit
                }
            }
        }
    ' "$HAPROXY_CONF")

    [[ -n $backend ]] || die "未找到该 SNI 规则：$sni_domain"

    local tmp
    tmp=$(mktemp)
    awk \
        -v domain="$sni_domain" \
        -v backend="$backend" '
        $0 ~ "req.ssl_sni -i " domain { next }
        $1 == "backend" && $2 == backend {
            skip = 1
            next
        }
        skip && ($1 == "backend" || $1 == "frontend" || $0 ~ /^# --- BACKENDS END ---$/) {
            skip = 0
        }
        skip { next }
        { print }
    ' "$HAPROXY_CONF" > "$tmp"

    if haproxy -c -f "$tmp"; then
        backup_file "$HAPROXY_CONF"
        install -m 0644 "$tmp" "$HAPROXY_CONF"
        rm -f "$tmp"
        reload_haproxy
        ok "已删除：$sni_domain -> $backend"
    else
        rm -f "$tmp"
        die "删除后的配置未通过 haproxy 语法检查，未写入线上配置。"
    fi
}

remove_sni_route() {
    require_root
    local sni_domain
    sni_domain=$(prompt_domain "请输入要删除的入口 SNI 域名: ")
    remove_sni_route_args "$sni_domain"
}

show_status() {
    printf '\n%sHAProxy 状态%s\n' "$YELLOW" "$NC"
    systemctl status haproxy --no-pager 2>/dev/null | sed -n '1,8p' || true

    printf '\n%sCaddy 状态%s\n' "$YELLOW" "$NC"
    systemctl status caddy --no-pager 2>/dev/null | sed -n '1,8p' || true

    printf '\n%sSNI 转发规则%s\n' "$YELLOW" "$NC"
    if [[ -f "$HAPROXY_CONF" ]]; then
        awk '
            /use_backend node_/ {
                backend = $2
                domain = $NF
                rules[backend] = domain
            }
            $1 == "server" && $2 ~ /^node_/ {
                target[$2] = $3
            }
            END {
                found = 0
                for (backend in rules) {
                    found = 1
                    printf "  %-42s -> %s\n", rules[backend] ":443", target[backend]
                }
                if (!found) {
                    print "  暂无自定义规则"
                }
            }
        ' "$HAPROXY_CONF"
    else
        echo "  未找到 $HAPROXY_CONF"
    fi
}

validate_configs() {
    require_root
    [[ -f "$HAPROXY_CONF" ]] && haproxy -c -f "$HAPROXY_CONF"
    [[ -f "$CADDY_CONF" ]] && caddy validate --config "$CADDY_CONF"
}

print_help() {
    cat <<EOF
用法：
  sudo $0                  打开交互菜单
  sudo $0 init             初始化 HAProxy + Caddy
  sudo $0 add DOMAIN HOST:PORT
  sudo $0 remove DOMAIN
  sudo $0 status
  sudo $0 validate

示例：
  sudo $0 add cdn01.example.com 38.65.93.71:12531
  sudo $0 add cdn02.example.com [2001:db8::10]:443
EOF
}

menu() {
    while true; do
        cat <<EOF

==============================================
   HAProxy 网关管理面板
==============================================
 1. 初始化安装 HAProxy + Caddy
 2. 添加 SNI 线路
 3. 删除 SNI 线路
 4. 查看当前状态
 5. 检查配置语法
 0. 退出
==============================================
EOF
        local choice
        read -r -p "请输入数字选择功能 [0-5]: " choice
        case "$choice" in
            1) init_env ;;
            2) add_sni_route ;;
            3) remove_sni_route ;;
            4) show_status ;;
            5) validate_configs ;;
            0) exit 0 ;;
            *) warn "无效选择，请重新输入。" ;;
        esac
    done
}

main() {
    case "${1:-menu}" in
        menu) menu ;;
        init) init_env ;;
        add)
            require_root
            [[ $# -eq 3 ]] || die "用法：sudo $0 add DOMAIN HOST:PORT"
            add_sni_route_args "$2" "$3"
            ;;
        remove | delete | del)
            require_root
            [[ $# -eq 2 ]] || die "用法：sudo $0 remove DOMAIN"
            remove_sni_route_args "$2"
            ;;
        status) show_status ;;
        validate) validate_configs ;;
        -h | --help | help) print_help ;;
        *) print_help; exit 1 ;;
    esac
}

main "$@"
