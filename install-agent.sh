#!/usr/bin/env bash

# ============================================================
# Komari Agent / CF-Monitor Agent 一键安装脚本
# 支持：Debian / Ubuntu / Alpine
#
# 1. 不执行任何开机自启动注册或取消注册命令
# 2. Web SSH 和自动更新默认禁用，输入 n 才启用
# 3. Token 和 API_SECRET 隐藏输入
# 4. CF-Monitor 流量重置日可手动设置，默认每月 1 号
# 5. 不安装 Docker 或其他非必要依赖
# 6. 安装完成后立即启动 Agent
# 7. 自动检测 curl，没有则自动安装
# ============================================================

RED='\033[31m'
GREEN='\033[32m'
YELLOW='\033[33m'
BLUE='\033[34m'
NC='\033[0m'

KOMARI_DIR="/opt/komari/agent"
CF_DIR="/opt/cf-monitor"

error() {
    printf "${RED}[错误]${NC} %s\n" "$1"
    exit 1
}

info() {
    printf "${BLUE}[信息]${NC} %s\n" "$1"
}

success() {
    printf "${GREEN}[成功]${NC} %s\n" "$1"
}

warning() {
    printf "${YELLOW}[提示]${NC} %s\n" "$1"
}

# ============================================================
# 检测系统
# ============================================================

detect_system() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS_ID="$ID"
    else
        error "无法识别操作系统。"
    fi

    case "$OS_ID" in
        debian|ubuntu)
            OS_TYPE="debian"
            ;;
        alpine)
            OS_TYPE="alpine"
            ;;
        *)
            error "暂不支持当前系统：$OS_ID"
            ;;
    esac

    ARCH_RAW="$(uname -m)"

    case "$ARCH_RAW" in
        x86_64|amd64)
            ARCH="amd64"
            ;;
        aarch64|arm64)
            ARCH="arm64"
            ;;
        armv7l|armv6l|arm)
            ARCH="arm"
            ;;
        *)
            error "暂不支持当前 CPU 架构：$ARCH_RAW"
            ;;
    esac

    info "操作系统：$OS_ID"
    info "CPU 架构：$ARCH"
}

# ============================================================
# 自动检测并安装 curl
# ============================================================

check_download_tool() {
    if command -v curl >/dev/null 2>&1; then
        success "检测到 curl，跳过安装。"
        DOWNLOAD_TOOL="curl"
        return
    fi

    warning "系统未检测到 curl，准备自动安装。"

    case "$OS_TYPE" in
        debian)
            if ! command -v apt-get >/dev/null 2>&1; then
                error "未找到 apt-get，无法自动安装 curl。"
            fi

            info "正在更新软件源..."
            apt-get update || error "软件源更新失败。"

            info "正在安装 curl..."
            apt-get install -y curl || error "curl 安装失败。"
            ;;
        alpine)
            if ! command -v apk >/dev/null 2>&1; then
                error "未找到 apk，无法自动安装 curl。"
            fi

            info "正在安装 curl..."
            apk add --no-cache curl || error "curl 安装失败。"
            ;;
    esac

    command -v curl >/dev/null 2>&1 \
        || error "curl 安装后仍无法使用。"

    DOWNLOAD_TOOL="curl"
    success "curl 已安装完成。"
}

# ============================================================
# 输入函数
# ============================================================

input_read() {
    local prompt="$1"
    local default="$2"

    printf "%s" "$prompt"
    IFS= read -r REPLY

    if [ -z "$REPLY" ]; then
        REPLY="$default"
    fi
}

# 隐藏输入
hidden_read() {
    local prompt="$1"

    printf "%s" "$prompt"

    if [ ! -t 0 ]; then
        error "隐藏输入需要交互式终端，请直接运行脚本。"
    fi

    IFS= read -r -s REPLY
    printf "\n"
}

# 默认禁用：回车或 Y 禁用，N 启用
ask_disable() {
    local prompt="$1"
    local answer

    while true; do
        printf "%s" "$prompt"
        IFS= read -r answer

        case "$answer" in
            n|N)
                REPLY="false"
                return
                ;;
            ""|y|Y)
                REPLY="true"
                return
                ;;
            *)
                warning "请输入 y 或 n。"
                ;;
        esac
    done
}

# ============================================================
# 下载函数
# ============================================================

download_file() {
    local url="$1"
    local output="$2"

    info "正在下载：$url"

    curl -fL \
        --connect-timeout 15 \
        --retry 3 \
        -o "$output" \
        "$url" || error "下载失败，请检查网络或 GitHub 访问情况。"

    [ -s "$output" ] || error "下载文件为空。"
}

# ============================================================
# 字符串转义
# ============================================================

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

ini_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# ============================================================
# Komari Agent
# ============================================================

install_komari() {
    printf "\n"
    printf "${GREEN}========== Komari Agent 安装 ==========${NC}\n"

    if [ "$OS_TYPE" = "debian" ]; then
        SERVICE_TYPE="systemd"
    else
        SERVICE_TYPE="openrc"
    fi

    input_read "请输入 Komari 面板地址：https://" ""
    ENDPOINT="$REPLY"

    [ -n "$ENDPOINT" ] || error "面板地址不能为空。"

    case "$ENDPOINT" in
        http://*|https://*)
            ;;
        *)
            ENDPOINT="https://$ENDPOINT"
            ;;
    esac

    hidden_read "请输入 Komari Token（隐藏输入）："
    TOKEN="$REPLY"

    [ -n "$TOKEN" ] || error "Token 不能为空。"

    ask_disable "是否禁用 Web SSH？[Y/n，默认禁用]："
    DISABLE_WEB_SSH="$REPLY"

    ask_disable "是否禁用自动更新？[Y/n，默认禁用]："
    DISABLE_AUTO_UPDATE="$REPLY"

    ASSET="komari-agent-linux-$ARCH"
    DOWNLOAD_URL="https://github.com/komari-monitor/komari-agent/releases/latest/download/$ASSET"

    mkdir -p "$KOMARI_DIR" || error "无法创建 Komari 安装目录。"

    TMP_FILE="$KOMARI_DIR/komari-agent.download"

    download_file "$DOWNLOAD_URL" "$TMP_FILE"

    chmod 755 "$TMP_FILE"

    mv "$TMP_FILE" "$KOMARI_DIR/komari-agent" \
        || error "安装 Agent 二进制文件失败。"

    ENDPOINT_JSON="$(json_escape "$ENDPOINT")"
    TOKEN_JSON="$(json_escape "$TOKEN")"

    cat > "$KOMARI_DIR/config.json" <<EOF
{
  "endpoint": "$ENDPOINT_JSON",
  "token": "$TOKEN_JSON",
  "interval": 3,
  "disable_auto_update": $DISABLE_AUTO_UPDATE,
  "disable_web_ssh": $DISABLE_WEB_SSH,
  "ignore_unsafe_cert": false
}
EOF

    chmod 600 "$KOMARI_DIR/config.json"
    chmod 755 "$KOMARI_DIR"

    if [ "$SERVICE_TYPE" = "systemd" ]; then

        cat > /etc/systemd/system/komari-agent.service <<EOF
[Unit]
Description=Komari Monitoring Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$KOMARI_DIR/komari-agent --config $KOMARI_DIR/config.json
Restart=always
RestartSec=5

EOF

        systemctl daemon-reload \
            || error "systemd 配置加载失败。"

        systemctl start komari-agent \
            || error "Komari Agent 启动失败，请检查日志。"

    else

        cat > /etc/init.d/komari-agent <<'EOF'
#!/sbin/openrc-run

name="komari-agent"
description="Komari Monitoring Agent"

command="/opt/komari/agent/komari-agent"
command_args="--config /opt/komari/agent/config.json"

pidfile="/run/komari-agent.pid"
command_background="yes"

depend() {
    need net
}
EOF

        chmod 755 /etc/init.d/komari-agent

        rc-service komari-agent start \
            || error "Komari Agent 启动失败，请检查服务日志。"
    fi

    success "Komari Agent 安装完成并已启动。"

    printf "\n"
    printf "安装目录：%s\n" "$KOMARI_DIR"
    printf "配置文件：%s/config.json\n" "$KOMARI_DIR"
    printf "服务名称：komari-agent\n"

    if [ "$SERVICE_TYPE" = "systemd" ]; then
        printf "查看日志：journalctl -u komari-agent -f\n"
        printf "查看状态：systemctl status komari-agent\n"
        printf "重启服务：systemctl restart komari-agent\n"
        printf "停止服务：systemctl stop komari-agent\n"
    else
        printf "查看状态：rc-service komari-agent status\n"
        printf "重启服务：rc-service komari-agent restart\n"
        printf "停止服务：rc-service komari-agent stop\n"
    fi
}

# ============================================================
# CF-Monitor Agent
# ============================================================

install_cfmonitor() {
    printf "\n"
    printf "${GREEN}========== CF-Monitor Agent 安装 ==========${NC}\n"

    if [ "$OS_TYPE" != "debian" ]; then
        error "CF-Monitor 当前安装方案仅支持 Debian / Ubuntu systemd 系统。"
    fi

    if [ "$ARCH" = "arm" ]; then
        error "CF-Monitor 当前安装方案仅支持 amd64 和 arm64。"
    fi

    input_read "请输入服务器 ID： " ""
    SERVER_ID="$REPLY"

    [ -n "$SERVER_ID" ] || error "服务器 ID 不能为空。"

    hidden_read "请输入 API_SECRET（隐藏输入）："
    SECRET="$REPLY"

    [ -n "$SECRET" ] || error "API_SECRET 不能为空。"

    input_read "请输入 Worker 地址（例如 https://example.com/update）： " ""
    WORKER_URL="$REPLY"

    [ -n "$WORKER_URL" ] || error "Worker 地址不能为空。"

    input_read "请输入每月流量重置日期 [默认 1]： " "1"
    RESET_DAY="$REPLY"

    case "$RESET_DAY" in
        *[!0-9]*|"")
            error "重置日期必须是 1 到 31 之间的整数。"
            ;;
    esac

    if [ "$RESET_DAY" -lt 1 ] || [ "$RESET_DAY" -gt 31 ]; then
        error "重置日期必须在 1 到 31 之间。"
    fi

    ASSET="cf-probe-linux-$ARCH"
    DOWNLOAD_URL="https://github.com/huilang-me/cfsm-agent/releases/latest/download/$ASSET"

    mkdir -p "$CF_DIR" || error "无法创建 CF-Monitor 安装目录。"

    TMP_FILE="$CF_DIR/cf-probe.download"

    download_file "$DOWNLOAD_URL" "$TMP_FILE"

    chmod 755 "$TMP_FILE"

    mv "$TMP_FILE" "$CF_DIR/cf-probe" \
        || error "安装 CF-Monitor 二进制文件失败。"

    SERVER_ID_INI="$(ini_escape "$SERVER_ID")"
    SECRET_INI="$(ini_escape "$SECRET")"
    WORKER_URL_INI="$(ini_escape "$WORKER_URL")"

    cat > "$CF_DIR/config.conf" <<EOF
SERVER_ID="$SERVER_ID_INI"
SECRET="$SECRET_INI"
WORKER_URL="$WORKER_URL_INI"

COLLECT_INTERVAL="0"
REPORT_INTERVAL="60"
RESET_DAY="$RESET_DAY"

CONNECTION_MODE="auto"
PING_MODE="tcp"
CONFIG_MD5="none"
AUTO_UPDATE="0"
EOF

    # 创建专用运行用户
    if ! id cfprobe >/dev/null 2>&1; then
        useradd --system --no-create-home \
            --shell /usr/sbin/nologin cfprobe \
            || error "创建 cfprobe 用户失败。"
    fi

    chown -R cfprobe:cfprobe "$CF_DIR"
    chmod 755 "$CF_DIR"
    chmod 755 "$CF_DIR/cf-probe"
    chmod 600 "$CF_DIR/config.conf"

    cat > /etc/systemd/system/cf-probe.service <<EOF
[Unit]
Description=CF-Server-Monitor Agent
Documentation=https://github.com/huilang-me/cfsm-agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=cfprobe
Group=cfprobe
WorkingDirectory=$CF_DIR
ExecStart=$CF_DIR/cf-probe run -config $CF_DIR/config.conf
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=$CF_DIR

EOF

    systemctl daemon-reload \
        || error "systemd 配置加载失败。"

    systemctl start cf-probe \
        || error "CF-Monitor Agent 启动失败，请检查日志。"

    success "CF-Monitor Agent 安装完成并已启动。"

    printf "\n"
    printf "安装目录：%s\n" "$CF_DIR"
    printf "配置文件：%s/config.conf\n" "$CF_DIR"
    printf "流量重置日：每月 %s 号\n" "$RESET_DAY"
    printf "服务名称：cf-probe\n"
    printf "查看日志：journalctl -u cf-probe -f\n"
    printf "查看状态：systemctl status cf-probe\n"
    printf "重启服务：systemctl restart cf-probe\n"
    printf "停止服务：systemctl stop cf-probe\n"
}

# ============================================================
# 主程序
# ============================================================

if [ "$(id -u)" != "0" ]; then
    error "请使用 root 用户运行此脚本。"
fi

detect_system
check_download_tool

if [ -t 1 ] && [ -n "${TERM:-}" ]; then
    clear
fi

printf "\n"
printf "${GREEN}========================================${NC}\n"
printf "${GREEN}       Agent 一键安装管理脚本${NC}\n"
printf "${GREEN}========================================${NC}\n"
printf "\n"
printf "  1. Komari Agent（默认）\n"
printf "  2. CF-Monitor Agent\n"
printf "\n"

printf "请选择安装类型 [默认 1]："
IFS= read -r INSTALL_TYPE

case "$INSTALL_TYPE" in
    ""|1)
        install_komari
        ;;
    2)
        install_cfmonitor
        ;;
    *)
        error "无效选项，请输入 1 或 2。"
        ;;
esac

printf "\n"
success "全部操作完成。"
warning "本脚本没有执行任何开机自启动注册或取消注册命令。"
