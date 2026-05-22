#!/bin/bash
#
# Proxy Manager for Ubuntu/Debian
# 支持 v2ray(1081)/clash(7897) 自动检测，历史记录管理，系统/Docker/应用代理配置
# Usage: proxy.sh [start|stop|restart|status]
#

set -e

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# 配置目录和文件
CONFIG_DIR="$HOME/.proxy-manager"
HISTORY_FILE="$CONFIG_DIR/history"
CURRENT_PROXY_FILE="$CONFIG_DIR/current"
DOCKER_CONFIG_DIR="$HOME/.docker"

# 默认端口
V2RAY_PORT=1081
CLASH_PORT=7897

# 创建配置目录
mkdir -p "$CONFIG_DIR"

# ============================================
# 工具函数
# ============================================

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_section() {
    echo -e "\n${CYAN}=== $1 ===${NC}"
}

# 两阶段检测代理端点: 先检查 TCP 连通性，再分别验证 HTTP 和 SOCKS5 协议
# 返回格式: "host:port|status|latency|protocols"
#   status: "ok" / "tcp_only" / "fail"
#   latency: ms 数值 或 "?"
#   protocols: "http" / "socks5" / "http+socks5" / ""
check_endpoint() {
    local host=$1
    local port=$2
    local url="http://www.google.com/generate_204"
    local max_time=5

    # 第一阶段: TCP 连通性
    if ! timeout 2 bash -c "echo >/dev/tcp/$host/$port" 2>/dev/null; then
        echo "$host:$port|fail|0|"
        return 1
    fi

    # 第二阶段: 分别测试 HTTP 和 SOCKS5 协议
    local http_ok=false socks5_ok=false latency="?" protocols=""

    # 测试 HTTP 代理
    local start_time end_time http_code
    start_time=$(date +%s%N 2>/dev/null || echo "0")
    http_code=$(curl -s -o /dev/null -w "%{http_code}" --max-time $max_time --connect-timeout 3 -x "http://$host:$port" "$url" 2>/dev/null || true)
    end_time=$(date +%s%N 2>/dev/null || echo "0")

    if [[ "$http_code" == "204" || "$http_code" == "200" ]]; then
        http_ok=true
        if [[ "$start_time" != "0" && "$end_time" != "0" ]]; then
            latency=$(( (end_time - start_time) / 1000000 ))
        fi
    fi

    # 测试 SOCKS5 代理
    start_time=$(date +%s%N 2>/dev/null || echo "0")
    http_code=$(curl -s -o /dev/null -w "%{http_code}" --max-time $max_time --connect-timeout 3 --socks5-hostname "$host:$port" "$url" 2>/dev/null || true)
    end_time=$(date +%s%N 2>/dev/null || echo "0")

    if [[ "$http_code" == "204" || "$http_code" == "200" ]]; then
        socks5_ok=true
        if ! $http_ok && [[ "$start_time" != "0" && "$end_time" != "0" ]]; then
            latency=$(( (end_time - start_time) / 1000000 ))
        fi
    fi

    # 构建协议字符串
    $http_ok && protocols="http"
    $socks5_ok && protocols="${protocols:+${protocols}+}socks5"

    if [[ -n "$protocols" ]]; then
        echo "$host:$port|ok|$latency|$protocols"
        return 0
    fi

    echo "$host:$port|tcp_only|0|"
    return 1
}

# 获取所有待检测端点列表（永久端点 + 历史端点，去重）
get_all_endpoints() {
    local endpoints=()
    local seen=()

    # 永久在列表中的端点
    local permanent=("127.0.0.1:$V2RAY_PORT" "127.0.0.1:$CLASH_PORT")

    for ep in "${permanent[@]}"; do
        local dup=false
        for s in "${seen[@]}"; do [[ "$s" == "$ep" ]] && dup=true && break; done
        if ! $dup; then
            endpoints+=("$ep")
            seen+=("$ep")
        fi
    done

    # 历史端点
    local hist=$(load_history)
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local dup=false
        for s in "${seen[@]}"; do [[ "$s" == "$line" ]] && dup=true && break; done
        if ! $dup; then
            endpoints+=("$line")
            seen+=("$line")
        fi
    done <<< "$hist"

    for ep in "${endpoints[@]}"; do
        echo "$ep"
    done
}

# 检查端口是否被占用
check_port() {
    local host=$1
    local port=$2
    timeout 2 bash -c "echo >/dev/tcp/$host/$port" 2>/dev/null
}

# 获取占用端口的进程信息（仅在 Linux 原生环境有用，WSL 下无法检测宿主机进程）
get_port_process() {
    local port=$1
    ss -tlnp 2>/dev/null | grep ":$port " | head -1 || echo ""
}

# 检测代理类型（通过 HTTP 请求尝试识别）
detect_proxy_type() {
    local host=$1
    local port=$2
    local proxy_type="socks5"
    
    # 尝试发送 HTTP CONNECT 请求检测
    local response=$(timeout 2 bash -c "exec 3<>/dev/tcp/$host/$port && 
        echo -e 'CONNECT github.com:443 HTTP/1.1\r\nHost: github.com:443\r\n\r\n' >&3 && 
        head -1 <&3" 2>/dev/null || echo "")
    
    if [[ "$response" =~ HTTP/1\..*200 ]]; then
        proxy_type="http"
    fi
    
    echo "$proxy_type"
}

# ============================================
# 历史记录管理
# ============================================

# 读取历史记录（最多10条）
load_history() {
    if [[ -f "$HISTORY_FILE" ]]; then
        cat "$HISTORY_FILE" 2>/dev/null | head -10
    fi
}

# 保存到历史记录
save_to_history() {
    local proxy=$1
    # 删除重复项并添加到顶部
    local history=$(load_history | grep -v "^$proxy$" || true)
    echo "$proxy" > "$HISTORY_FILE"
    echo "$history" >> "$HISTORY_FILE" 2>/dev/null || true
    # 只保留10条
    load_history | head -10 > "$HISTORY_FILE.tmp" && mv "$HISTORY_FILE.tmp" "$HISTORY_FILE"
}

# 显示代理端点列表（共享逻辑，start 和 status 复用）
# 参数: $1="interactive" 则允许用户选择并返回选中的端点, $1="status" 则仅显示
# interactive 模式: stdout 只输出纯 host:port，所有显示信息输出到 stderr
# status 模式: 所有信息输出到 stderr（无 stdout 输出）
show_endpoint_list() {
    local mode="${1:-interactive}"
    local endpoints_str=$(get_all_endpoints)
    local ok_endpoints=()
    local tcp_only_endpoints=()
    local fail_endpoints=()
    local ok_results=()
    local tcp_only_results=()
    local all_selectable=()

    # 清空端点检测结果文件
    > "$CONFIG_DIR/endpoint_results"

    echo "检测代理端点可用性..." >&2
    echo "" >&2

    while IFS= read -r ep; do
        [[ -z "$ep" ]] && continue
        local result=$(check_endpoint "$(echo "$ep" | cut -d: -f1)" "$(echo "$ep" | cut -d: -f2)")
        local status=$(echo "$result" | cut -d'|' -f2)
        local latency=$(echo "$result" | cut -d'|' -f3)
        local protocols=$(echo "$result" | cut -d'|' -f4)

        # 保存检测结果供后续 resolve_app_proxy 使用
        echo "$result" >> "$CONFIG_DIR/endpoint_results"

        if [[ "$status" == "ok" ]]; then
            ok_endpoints+=("$ep")
            ok_results+=("$result")
        elif [[ "$status" == "tcp_only" ]]; then
            tcp_only_endpoints+=("$ep")
            tcp_only_results+=("$result")
        else
            fail_endpoints+=("$ep")
        fi
    done <<< "$endpoints_str"

    local idx=1

    if [[ ${#ok_endpoints[@]} -gt 0 ]]; then
        echo -e "${GREEN}[代理可用]${NC}" >&2
        for i in "${!ok_endpoints[@]}"; do
            local ep="${ok_endpoints[$i]}"
            local latency=$(echo "${ok_results[$i]}" | cut -d'|' -f3)
            local protocols=$(echo "${ok_results[$i]}" | cut -d'|' -f4)
            echo -e "  ${CYAN}$idx.${NC} $ep ${GREEN}(${latency}ms)${NC} [${protocols}]" >&2
            all_selectable+=("$ep")
            ((idx++))
        done
        echo "" >&2
    fi

    if [[ ${#tcp_only_endpoints[@]} -gt 0 ]]; then
        echo -e "${YELLOW}[端口可达但代理失效]${NC}" >&2
        for i in "${!tcp_only_endpoints[@]}"; do
            local ep="${tcp_only_endpoints[$i]}"
            echo -e "  ${CYAN}$idx.${NC} $ep ${YELLOW}(TCP可达, 代理不可用)${NC}" >&2
            all_selectable+=("$ep")
            ((idx++))
        done
        echo "" >&2
    fi

    if [[ ${#fail_endpoints[@]} -gt 0 ]]; then
        echo -e "${RED}[不可达]${NC}" >&2
        for ep in "${fail_endpoints[@]}"; do
            echo -e "  ${RED}$ep (不可达)${NC}" >&2
        done
        echo "" >&2
    fi

    if [[ "$mode" == "interactive" ]]; then
        if [[ ${#ok_endpoints[@]} -gt 0 ]]; then
            echo -e "${YELLOW}提示:${NC} 输入编号选择代理端点，直接回车选择第一个" >&2
            read -p "请选择端点 (1-$((idx-1)), 默认1): " choice
            choice=${choice:-1}
            local selected=""
            if [[ "$choice" =~ ^[0-9]+$ && $choice -ge 1 && $choice -lt $idx ]]; then
                selected="${all_selectable[$((choice-1))]}"
            else
                selected="127.0.0.1:1081"
            fi
        else
            echo -e "${YELLOW}提示:${NC} 没有检测到可用代理端点，请手动输入代理服务器地址" >&2
            read -p "请输入代理服务器 IP:PORT: " custom_proxy
            local selected="${custom_proxy:-127.0.0.1:1081}"
        fi

        echo "$selected" > "$CURRENT_PROXY_FILE"
        save_to_history "$selected"

        echo "" >&2
        log_info "已选择代理: $selected" >&2
        echo "$selected"
    fi
}

# 选择代理端点 (start 调用)
select_proxy() {
    log_section "选择代理端点" >&2
    show_endpoint_list "interactive"
}

# 获取当前代理配置
# 只输出纯 host:port 到 stdout，诊断信息输出到 stderr
get_current_proxy() {
    if [[ -f "$CURRENT_PROXY_FILE" ]]; then
        local current_proxy
        current_proxy=$(cat "$CURRENT_PROXY_FILE" 2>/dev/null || true)
        if [[ -n "$current_proxy" ]]; then
            local c_host
            local c_port
            c_host=$(echo "$current_proxy" | cut -d: -f1)
            c_port=$(echo "$current_proxy" | cut -d: -f2)

            local result=$(check_endpoint "$c_host" "$c_port")
            local status=$(echo "$result" | cut -d'|' -f2)

            if [[ "$status" == "ok" ]]; then
                local latency=$(echo "$result" | cut -d'|' -f3)
                local protocols=$(echo "$result" | cut -d'|' -f4)
                echo -e "历史端点 $current_proxy ${GREEN}可用 (${latency}ms)${NC} [${protocols}]" >&2
                echo "$current_proxy"
                return 0
            elif [[ "$status" == "tcp_only" ]]; then
                echo -e "${YELLOW}[WARN]${NC} 历史端点 $current_proxy TCP可达但代理失效，将重新选择" >&2
            else
                echo -e "${YELLOW}[WARN]${NC} 历史端点 $current_proxy 不可达，将重新选择" >&2
            fi
        fi
    fi
    select_proxy
}

# 为特定应用解析兼容的代理端点
# 参数: $1=host, $2=port, $3=required_protocol (http|socks5), $4=app_name
# 返回: host:port 到 stdout，诊断信息到 stderr
# 返回码: 0=成功，1=跳过
resolve_app_proxy() {
    local main_host=$1
    local main_port=$2
    local required_proto=$3
    local app_name=$4

    local results_file="$CONFIG_DIR/endpoint_results"

    # 检查主代理是否支持所需协议
    local main_protocols=""
    if [[ -f "$results_file" ]]; then
        main_protocols=$(grep "^$main_host:$main_port|ok|" "$results_file" 2>/dev/null | head -1 | cut -d'|' -f4)
    fi

    if [[ "$main_protocols" == *"$required_proto"* ]]; then
        echo "$main_host:$main_port"
        return 0
    fi

    # 主代理不支持所需协议
    echo "" >&2
    log_warn "$app_name 需要 $required_proto 协议，但 $main_host:$main_port 不支持 (支持: ${main_protocols:-无})" >&2

    # 查找支持所需协议的替代端点
    local alternatives=()
    local alt_endpoints=()
    if [[ -f "$results_file" ]]; then
        while IFS='|' read -r ep status latency protocols; do
            [[ "$status" != "ok" ]] && continue
            [[ "$protocols" != *"$required_proto"* ]] && continue
            [[ "$ep" == "$main_host:$main_port" ]] && continue
            alternatives+=("$ep (${latency}ms) [$protocols]")
            alt_endpoints+=("$ep")
        done < "$results_file"
    fi

    if [[ ${#alternatives[@]} -eq 0 ]]; then
        log_warn "没有找到支持 $required_proto 的可用端点，跳过 $app_name 配置" >&2
        return 1
    fi

    echo -e "${YELLOW}可选的 $required_proto 端点:${NC}" >&2
    local idx=1
    for alt in "${alternatives[@]}"; do
        echo -e "  ${CYAN}$idx.${NC} $alt" >&2
        ((idx++))
    done
    echo -e "  ${CYAN}0.${NC} 跳过 $app_name 配置" >&2

    echo -e "${YELLOW}提示:${NC} 选择支持 $required_proto 协议的端点，或选 0 跳过" >&2
    read -p "请选择 (0-$((idx-1)), 默认1): " choice
    choice=${choice:-1}

    if [[ "$choice" == "0" ]]; then
        log_info "跳过 $app_name 配置" >&2
        return 1
    fi

    if [[ "$choice" =~ ^[0-9]+$ && $choice -ge 1 && $choice -lt $idx ]]; then
        local selected="${alt_endpoints[$((choice-1))]}"
        log_info "$app_name 使用代理: $selected ($required_proto)" >&2
        echo "$selected"
        return 0
    fi

    log_warn "无效选择，跳过 $app_name 配置" >&2
    return 1
}

# ============================================
# 代理设置
# ============================================

# 设置环境变量（多种格式）
# 参数: host port protocols (http|socks5|http+socks5)
setup_env_vars() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_protocols="${3:-http+socks5}"

    local http_url=""
    local socks_url=""

    # 根据支持的协议设置 URL
    if [[ "$proxy_protocols" == *"http"* ]]; then
        http_url="http://$proxy_host:$proxy_port"
    fi

    if [[ "$proxy_protocols" == *"socks5"* ]]; then
        socks_url="socks5://$proxy_host:$proxy_port"
    fi

    # 系统环境变量配置
    local env_config="# Proxy Manager - Auto Generated (Protocols: $proxy_protocols)
"

    # HTTP 代理设置
    if [[ -n "$http_url" ]]; then
        env_config+="
# HTTP Proxy
export http_proxy=\"$http_url\"
export https_proxy=\"$http_url\"
export HTTP_PROXY=\"$http_url\"
export HTTPS_PROXY=\"$http_url\"
"
    fi

    # SOCKS5 代理设置
    if [[ -n "$socks_url" ]]; then
        env_config+="
# SOCKS5 Proxy
export ALL_PROXY=\"$socks_url\"
export all_proxy=\"$socks_url\"
"
    fi

    # 通用设置
    env_config+="
# No Proxy
export no_proxy=\"localhost,127.0.0.1,::1,.local,.internal,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16\"
export NO_PROXY=\"localhost,127.0.0.1,::1,.local,.internal,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16\"
"

    # Python pip (使用 HTTP 代理)
    if [[ -n "$http_url" ]]; then
        env_config+="
# Python pip
export PIP_PROXY=\"$http_url\"
"
    fi

    # curl 特定设置（支持 socks5）
    if [[ -n "$socks_url" ]]; then
        env_config+="
# curl with socks5
alias curl-socks=\"curl --socks5-hostname $proxy_host:$proxy_port\"
"
    fi

    # 写入配置文件
    echo "$env_config" > "$CONFIG_DIR/env.sh"

    # 添加到 .bashrc（如果不存在）
    if ! grep -q "proxy-manager/env.sh" "$HOME/.bashrc" 2>/dev/null; then
        echo "
# Source proxy-manager configuration
[[ -f \"$CONFIG_DIR/env.sh\" ]] && source \"$CONFIG_DIR/env.sh\"" >> "$HOME/.bashrc"
    fi

    # 同时支持 zsh
    if [[ -f "$HOME/.zshrc" ]] && ! grep -q "proxy-manager/env.sh" "$HOME/.zshrc" 2>/dev/null; then
        echo "
# Source proxy-manager configuration
[[ -f \"$CONFIG_DIR/env.sh\" ]] && source \"$CONFIG_DIR/env.sh\"" >> "$HOME/.zshrc"
    fi

    # 应用到当前 shell
    source "$CONFIG_DIR/env.sh"
}

# 设置 apt 代理
setup_apt_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    local apt_config="Acquire::http::Proxy \"$proxy_url\";
Acquire::https::Proxy \"$proxy_url\";
"

    echo "$apt_config" | sudo tee /etc/apt/apt.conf.d/99proxy >/dev/null 2>&1 || {
        log_warn "无法设置 apt 代理（可能需要 sudo 权限）"
        return 1
    }

    return 0
}

# 清除 apt 代理
clear_apt_proxy() {
    sudo rm -f /etc/apt/apt.conf.d/99proxy 2>/dev/null || true
}

# 设置 Docker 代理
setup_docker_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    # 创建 Docker 配置目录
    mkdir -p "$DOCKER_CONFIG_DIR"

    # 创建 systemd 配置目录
    local systemd_dir="/etc/systemd/system/docker.service.d"
    sudo mkdir -p "$systemd_dir" 2>/dev/null || {
        log_warn "无法创建 Docker systemd 配置目录"
        return 1
    }

    # 创建 http-proxy.conf
    local docker_proxy_conf="[Service]
Environment=\"HTTP_PROXY=$proxy_url\"
Environment=\"HTTPS_PROXY=$proxy_url\"
Environment=\"NO_PROXY=localhost,127.0.0.1,.local,.internal,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16\"
"

    echo "$docker_proxy_conf" | sudo tee "$systemd_dir/http-proxy.conf" >/dev/null 2>&1 || {
        log_warn "无法设置 Docker 代理"
        return 1
    }

    # 重载 systemd 并重启 Docker
    sudo systemctl daemon-reload 2>/dev/null || true
    if sudo systemctl restart docker 2>/dev/null; then
        log_info "Docker 代理已设置并重启"
    else
        log_warn "Docker 重启失败，可能需要手动重启"
    fi

    # 同时设置 Docker 客户端配置（~/.docker/config.json）
    local docker_config="$DOCKER_CONFIG_DIR/config.json"
    if [[ -f "$docker_config" ]]; then
        # 保留现有配置，只更新代理
        local existing=$(cat "$docker_config" 2>/dev/null || echo "{}")
        echo "$existing" | jq --arg proxy "$proxy_url" '
            .proxies = {
                "default": {
                    "httpProxy": $proxy,
                    "httpsProxy": $proxy,
                    "noProxy": "localhost,127.0.0.1,.local,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"
                }
            }' > "$docker_config.tmp" 2>/dev/null && mv "$docker_config.tmp" "$docker_config" || true
    else
        echo "{
    \"proxies\": {
        \"default\": {
            \"httpProxy\": \"$proxy_url\",
            \"httpsProxy\": \"$proxy_url\",
            \"noProxy\": \"localhost,127.0.0.1,.local,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16\"
        }
    }
}" > "$docker_config"
    fi

    return 0
}

# 清除 Docker 代理
clear_docker_proxy() {
    local systemd_dir="/etc/systemd/system/docker.service.d"
    sudo rm -f "$systemd_dir/http-proxy.conf" 2>/dev/null || true
    sudo systemctl daemon-reload 2>/dev/null || true
    sudo systemctl restart docker 2>/dev/null || true

    # 清除客户端配置
    local docker_config="$DOCKER_CONFIG_DIR/config.json"
    if [[ -f "$docker_config" ]]; then
        cat "$docker_config" | jq 'del(.proxies)' > "$docker_config.tmp" 2>/dev/null && mv "$docker_config.tmp" "$docker_config" || true
    fi
}

# 设置 Git 代理
setup_git_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    git config --global http.proxy "$proxy_url" 2>/dev/null || true
    git config --global https.proxy "$proxy_url" 2>/dev/null || true
}

# 清除 Git 代理
clear_git_proxy() {
    git config --global --unset http.proxy 2>/dev/null || true
    git config --global --unset https.proxy 2>/dev/null || true
}

# 设置 npm/yarn/pnpm 代理
setup_npm_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    if command -v npm &>/dev/null; then
        npm config set proxy "$proxy_url" 2>/dev/null || true
        npm config set https-proxy "$proxy_url" 2>/dev/null || true
        npm config set registry "https://registry.npmjs.org" 2>/dev/null || true
    fi

    if command -v yarn &>/dev/null; then
        yarn config set proxy "$proxy_url" 2>/dev/null || true
        yarn config set https-proxy "$proxy_url" 2>/dev/null || true
    fi

    if command -v pnpm &>/dev/null; then
        pnpm config set proxy "$proxy_url" 2>/dev/null || true
        pnpm config set https-proxy "$proxy_url" 2>/dev/null || true
    fi
}

# 清除 npm/yarn/pnpm 代理
clear_npm_proxy() {
    if command -v npm &>/dev/null; then
        npm config delete proxy 2>/dev/null || true
        npm config delete https-proxy 2>/dev/null || true
    fi

    if command -v yarn &>/dev/null; then
        yarn config delete proxy 2>/dev/null || true
        yarn config delete https-proxy 2>/dev/null || true
    fi

    if command -v pnpm &>/dev/null; then
        pnpm config delete proxy 2>/dev/null || true
        pnpm config delete https-proxy 2>/dev/null || true
    fi
}

# 设置 Python pip 代理
setup_pip_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    mkdir -p "$HOME/.config/pip"
    echo "[global]
proxy = $proxy_url
" > "$HOME/.config/pip/pip.conf" 2>/dev/null || true
}

# 清除 pip 代理
clear_pip_proxy() {
    rm -f "$HOME/.config/pip/pip.conf" 2>/dev/null || true
    rm -f "$HOME/.pip/pip.conf" 2>/dev/null || true
}

# 设置 Conda 代理
setup_conda_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    if command -v conda &>/dev/null; then
        conda config --set proxy_servers.http "$proxy_url" 2>/dev/null || true
        conda config --set proxy_servers.https "$proxy_url" 2>/dev/null || true
    fi
}

# 清除 Conda 代理
clear_conda_proxy() {
    if command -v conda &>/dev/null; then
        conda config --remove proxy_servers.http 2>/dev/null || true
        conda config --remove proxy_servers.https 2>/dev/null || true
    fi
}

# 设置 wget 代理
setup_wget_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    cat > "$HOME/.wgetrc" <<EOF
http_proxy = $proxy_url
https_proxy = $proxy_url
use_proxy = on
waitretry = 10
EOF
}

# 清除 wget 代理
clear_wget_proxy() {
    rm -f "$HOME/.wgetrc" 2>/dev/null || true
}

# 设置 curl 代理（通过配置文件）
setup_curl_proxy() {
    local proxy_host=$1
    local proxy_port=$2
    local proxy_url="http://$proxy_host:$proxy_port"

    cat > "$HOME/.curlrc" <<EOF
proxy = "$proxy_url"
noproxy = "localhost,127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"
EOF
}

# 清除 curl 代理
clear_curl_proxy() {
    rm -f "$HOME/.curlrc" 2>/dev/null || true
}

# 设置 SSH 代理（用于 git ssh）
setup_ssh_proxy() {
    local proxy_host=$1
    local proxy_port=$2

    # 在 SSH 配置中使用 ProxyCommand 通过 socks5 连接
    if [[ -f "$HOME/.ssh/config" ]]; then
        # 备份并修改现有配置
        if ! grep -q "Host github.com" "$HOME/.ssh/config" 2>/dev/null; then
            cat >> "$HOME/.ssh/config" <<EOF

# Proxy Manager - GitHub via Proxy
Host github.com
    Hostname github.com
    ProxyCommand nc -X 5 -x $proxy_host:$proxy_port %h %p
EOF
        fi
    else
        mkdir -p "$HOME/.ssh"
        cat > "$HOME/.ssh/config" <<EOF
# Proxy Manager - GitHub via Proxy
Host github.com
    Hostname github.com
    ProxyCommand nc -X 5 -x $proxy_host:$proxy_port %h %p

Host gitlab.com
    Hostname gitlab.com
    ProxyCommand nc -X 5 -x $proxy_host:$proxy_port %h %p
EOF
        chmod 600 "$HOME/.ssh/config"
    fi
}

# 清除 SSH 代理
clear_ssh_proxy() {
    if [[ -f "$HOME/.ssh/config" ]]; then
        local tmp_file="$HOME/.ssh/config.pm.tmp"
        python3 -c "
import re, sys
with open(sys.argv[1]) as f:
    content = f.read()
# Remove all Host blocks that contain 'ProxyCommand nc -X 5'
# SSH config blocks: 'Host ...' followed by indented lines until next non-indented line
pattern = r'Host\s+[^\n]+\n(?:\s+.*\n)*?(?:\s+ProxyCommand\s+nc\s+-X\s+5[^\n]*\n(?:\s+.*\n)*?)*'
result = re.sub(r'(?:(?:^|\n)# Proxy Manager[^\n]*\n)?Host\s+\S+[^\n]*\n(?:(?:\s+[^\n]*\n)*?\s+ProxyCommand\s+nc\s+-X\s+5[^\n]*\n(?:\s+[^\n]*\n)*?|(?:\s+[^\n]*\n)*?\s+ProxyCommand\s+nc\s+-X\s+5[^\n]*\n(?:\s+[^\n]*\n)*?)', '', content)
# Also remove standalone # Proxy Manager comment lines
result = re.sub(r'^# Proxy Manager[^\n]*\n', '', result)
# Clean up multiple blank lines
result = re.sub(r'\n{3,}', '\n\n', result)
with open(sys.argv[2], 'w') as f:
    f.write(result)
" "$HOME/.ssh/config" "$tmp_file" 2>/dev/null && mv "$tmp_file" "$HOME/.ssh/config" || rm -f "$tmp_file"
    fi
}

# 设置 Go 代理（Go 使用自己的 GOPROXY 而不是 http_proxy）
setup_go_proxy() {
    # Go 优先使用 GOPROXY 环境变量，而不是 HTTP_PROXY
    # 所以这里不需要额外设置
    : # 空操作
}

# ============================================
# 主命令
# ============================================

cmd_start() {
    log_section "启动代理"

    local proxy=$(select_proxy)
    local proxy_host=$(echo "$proxy" | cut -d: -f1)
    local proxy_port=$(echo "$proxy" | cut -d: -f2)

    # 获取主代理支持的协议
    local proxy_protocols=""
    if [[ -f "$CONFIG_DIR/endpoint_results" ]]; then
        proxy_protocols=$(grep "^$proxy_host:$proxy_port|ok|" "$CONFIG_DIR/endpoint_results" 2>/dev/null | head -1 | cut -d'|' -f4)
    fi
    proxy_protocols="${proxy_protocols:-http+socks5}"

    log_info "代理配置: $proxy_host:$proxy_port (支持: $proxy_protocols)"

    # 设置系统环境变量
    log_info "设置系统环境变量..."
    setup_env_vars "$proxy_host" "$proxy_port" "$proxy_protocols"

    # 解析 HTTP 应用代理（apt/docker/git/npm/pip/wget/curl 等）
    local http_host="$proxy_host" http_port="$proxy_port"
    if [[ "$proxy_protocols" != *"http"* ]]; then
        local alt_http
        alt_http=$(resolve_app_proxy "$proxy_host" "$proxy_port" "http" "HTTP应用") || true
        if [[ -n "$alt_http" ]]; then
            http_host=$(echo "$alt_http" | cut -d: -f1)
            http_port=$(echo "$alt_http" | cut -d: -f2)
        fi
    fi

    if [[ "$proxy_protocols" == *"http"* || "$http_host" != "$proxy_host" || "$http_port" != "$proxy_port" ]]; then
        log_info "设置 apt 代理..."
        setup_apt_proxy "$http_host" "$http_port" || true

        if command -v docker &>/dev/null; then
            log_info "设置 Docker 代理..."
            setup_docker_proxy "$http_host" "$http_port" || true
        fi

        if command -v git &>/dev/null; then
            log_info "设置 Git 代理..."
            setup_git_proxy "$http_host" "$http_port"
        fi

        if command -v npm &>/dev/null || command -v yarn &>/dev/null || command -v pnpm &>/dev/null; then
            log_info "设置 Node.js 包管理器代理..."
            setup_npm_proxy "$http_host" "$http_port"
        fi

        if command -v pip &>/dev/null; then
            log_info "设置 pip 代理..."
            setup_pip_proxy "$http_host" "$http_port"
        fi

        if command -v conda &>/dev/null; then
            log_info "设置 Conda 代理..."
            setup_conda_proxy "$http_host" "$http_port"
        fi

        log_info "设置 wget/curl 代理配置..."
        setup_wget_proxy "$http_host" "$http_port"
        setup_curl_proxy "$http_host" "$http_port"
    else
        log_warn "跳过 HTTP 应用代理配置（无可用的 HTTP 代理端点）"
    fi

    # 解析 SSH 代理（需要 SOCKS5）
    local ssh_host="" ssh_port=""
    if [[ "$proxy_protocols" == *"socks5"* ]]; then
        ssh_host="$proxy_host"
        ssh_port="$proxy_port"
    else
        local alt_socks
        alt_socks=$(resolve_app_proxy "$proxy_host" "$proxy_port" "socks5" "SSH") || true
        if [[ -n "$alt_socks" ]]; then
            ssh_host=$(echo "$alt_socks" | cut -d: -f1)
            ssh_port=$(echo "$alt_socks" | cut -d: -f2)
        fi
    fi

    log_info "设置 SSH 代理配置..."
    if [[ -n "$ssh_host" ]]; then
        setup_ssh_proxy "$ssh_host" "$ssh_port"
    else
        log_warn "跳过 SSH 代理配置（无可用的 SOCKS5 代理端点）"
    fi

    # 记录代理配置
    cat > "$CONFIG_DIR/status" <<EOF
PROXY_ENABLED=1
PROXY_HOST=$proxy_host
PROXY_PORT=$proxy_port
PROXY_PROTOCOLS=$proxy_protocols
PROXY_URL=http://$proxy_host:$proxy_port
EOF

    echo ""
    log_section "代理设置完成"
    echo -e "  代理地址: ${GREEN}$proxy_host:$proxy_port${NC}"
    echo -e "  支持协议: ${GREEN}$proxy_protocols${NC}"
    if [[ "$http_host" != "$proxy_host" || "$http_port" != "$proxy_port" ]]; then
        echo -e "  HTTP应用: ${YELLOW}$http_host:$http_port${NC} (替代)"
    fi
    if [[ -n "$ssh_host" && ( "$ssh_host" != "$proxy_host" || "$ssh_port" != "$proxy_port" ) ]]; then
        echo -e "  SSH代理:  ${YELLOW}$ssh_host:$ssh_port${NC} (替代)"
    fi
    echo -e "  当前终端: ${GREEN}已生效${NC}"
    echo -e "  新终端:   ${GREEN}自动生效${NC}"
    echo ""
    echo -e "${YELLOW}提示:${NC} 当前终端已立即生效，无需重启"
}

cmd_stop() {
    log_section "停止代理"

    # 写入清除环境变量的配置文件，以便新终端 source 时自动清除
    cat > "$CONFIG_DIR/env.sh" <<'ENVCLEAR'
# Proxy Manager - Proxy Disabled
unset http_proxy 2>/dev/null || true
unset https_proxy 2>/dev/null || true
unset HTTP_PROXY 2>/dev/null || true
unset HTTPS_PROXY 2>/dev/null || true
unset ALL_PROXY 2>/dev/null || true
unset all_proxy 2>/dev/null || true
unset no_proxy 2>/dev/null || true
unset NO_PROXY 2>/dev/null || true
unset PIP_PROXY 2>/dev/null || true
unalias curl-socks 2>/dev/null || true
ENVCLEAR

    # 从 .bashrc 移除
    if [[ -f "$HOME/.bashrc" ]]; then
        sed -i.bak '/proxy-manager/d' "$HOME/.bashrc" 2>/dev/null && rm -f "$HOME/.bashrc.bak" || true
    fi
    if [[ -f "$HOME/.zshrc" ]]; then
        sed -i.bak '/proxy-manager/d' "$HOME/.zshrc" 2>/dev/null || true
    fi

    # 清除各应用代理
    log_info "清除 apt 代理..."
    clear_apt_proxy || true

    if command -v docker &>/dev/null; then
        log_info "清除 Docker 代理..."
        clear_docker_proxy || true
    fi

    if command -v git &>/dev/null; then
        log_info "清除 Git 代理..."
        clear_git_proxy
    fi

    log_info "清除 Node.js 包管理器代理..."
    clear_npm_proxy

    log_info "清除 pip 代理..."
    clear_pip_proxy

    if command -v conda &>/dev/null; then
        log_info "清除 Conda 代理..."
        clear_conda_proxy
    fi

    log_info "清除 wget/curl 代理..."
    clear_wget_proxy
    clear_curl_proxy

    log_info "清除 SSH 代理..."
    clear_ssh_proxy

    # 清除当前 shell 环境变量（仅对本脚本子进程有效，父 shell 需用户手动 source）
    unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy no_proxy NO_PROXY PIP_PROXY 2>/dev/null || true
    unalias curl-socks 2>/dev/null || true

    # 记录状态
    echo "PROXY_ENABLED=0" > "$CONFIG_DIR/status"

    # 清除当前代理记录
    rm -f "$CURRENT_PROXY_FILE"

    echo ""
    log_section "代理已清除"
    echo -e "  ${YELLOW}注意:${NC} 当前终端可能仍保留代理环境变量，请执行以下命令清除:"
    echo -e "  ${GREEN}  source ~/.proxy-manager/env.sh${NC}"
    echo -e "  ${YELLOW}注意:${NC} 新终端将自动不设置代理环境变量"
}

cmd_restart() {
    log_section "重启代理"
    cmd_stop
    echo ""
    cmd_start
}

cmd_status() {
    log_section "代理状态"

    # 读取当前配置
    local enabled=0
    local proxy_host=""
    local proxy_port=""
    local proxy_protocol=""

    if [[ -f "$CONFIG_DIR/status" ]]; then
        source "$CONFIG_DIR/status" 2>/dev/null || true
    fi

    # 兼容旧版 PROXY_PROTOCOL 字段
    PROXY_PROTOCOLS="${PROXY_PROTOCOLS:-${PROXY_PROTOCOL:-}}"

    # 检测当前环境变量
    local current_http="${http_proxy:-未设置}"
    local current_https="${https_proxy:-未设置}"
    local current_all="${all_proxy:-未设置}"

    echo -e "配置状态:"
    if [[ "$PROXY_ENABLED" == "1" ]]; then
        local proto_info=""
        [[ -n "$PROXY_PROTOCOLS" ]] && proto_info=" ($PROXY_PROTOCOLS)"
        echo -e "  配置文件: ${GREEN}已启用${NC} ($PROXY_HOST:$PROXY_PORT$proto_info)"
    else
        echo -e "  配置文件: ${RED}未启用${NC}"
    fi

    echo ""
    echo -e "当前环境变量:"
    echo -e "  http_proxy:  $current_http"
    echo -e "  https_proxy: $current_https"
    echo -e "  all_proxy:   $current_all"

    # 端点可用性检测（共享列表逻辑）
    echo ""
    show_endpoint_list "status"

    echo ""
    echo -e "应用代理状态:"

    local main_ep="${PROXY_HOST}:${PROXY_PORT}"

    # apt
    if [[ -f "/etc/apt/apt.conf.d/99proxy" ]]; then
        local apt_proxy=$(grep "Acquire::http::Proxy" /etc/apt/apt.conf.d/99proxy 2>/dev/null | sed 's/.*"\(.*\)".*/\1/' | head -1)
        local apt_ep="${apt_proxy#http://}"
        local apt_mark=""
        [[ -n "$apt_ep" && "$apt_ep" != "$main_ep" ]] && apt_mark=" ${YELLOW}(替代)${NC}"
        echo -e "  apt:    ${GREEN}已设置${NC} ($apt_ep$apt_mark)"
    else
        echo -e "  apt:    ${RED}未设置${NC}"
    fi

    # Docker
    if [[ -f "/etc/systemd/system/docker.service.d/http-proxy.conf" ]]; then
        local docker_proxy=$(grep "HTTPS_PROXY=" /etc/systemd/system/docker.service.d/http-proxy.conf 2>/dev/null | sed 's/.*="\(.*\)"/\1/' | head -1)
        local docker_ep="${docker_proxy#http://}"
        local docker_mark=""
        [[ -n "$docker_ep" && "$docker_ep" != "$main_ep" ]] && docker_mark=" ${YELLOW}(替代)${NC}"
        echo -e "  Docker: ${GREEN}已设置${NC} ($docker_ep$docker_mark)"
    else
        echo -e "  Docker: ${RED}未设置${NC}"
    fi

    # Git
    local git_proxy=$(git config --global http.proxy 2>/dev/null || echo "")
    if [[ -n "$git_proxy" ]]; then
        local git_ep="${git_proxy#http://}"
        local git_mark=""
        [[ -n "$git_ep" && "$git_ep" != "$main_ep" ]] && git_mark=" ${YELLOW}(替代)${NC}"
        echo -e "  Git:    ${GREEN}已设置${NC} ($git_ep$git_mark)"
    else
        echo -e "  Git:    ${RED}未设置${NC}"
    fi

    # npm
    if command -v npm &>/dev/null; then
        local npm_proxy=$(npm config get proxy 2>/dev/null || echo "null")
        if [[ "$npm_proxy" != "null" && -n "$npm_proxy" ]]; then
            local npm_ep="${npm_proxy#http://}"
            local npm_mark=""
            [[ -n "$npm_ep" && "$npm_ep" != "$main_ep" ]] && npm_mark=" ${YELLOW}(替代)${NC}"
            echo -e "  npm:    ${GREEN}已设置${NC} ($npm_ep$npm_mark)"
        else
            echo -e "  npm:    ${RED}未设置${NC}"
        fi
    fi

    # pip (仅 HTTP 协议支持)
    if [[ -f "$HOME/.config/pip/pip.conf" ]] || [[ -f "$HOME/.pip/pip.conf" ]]; then
        local pip_conf="${HOME}/.config/pip/pip.conf"
        [[ ! -f "$pip_conf" ]] && pip_conf="${HOME}/.pip/pip.conf"
        local pip_proxy=$(grep "^proxy\s*=" "$pip_conf" 2>/dev/null | sed 's/proxy\s*=\s*//' | head -1)
        local pip_ep="${pip_proxy#http://}"
        if [[ "$PROXY_PROTOCOLS" == *"http"* ]]; then
            local pip_mark=""
            [[ -n "$pip_ep" && "$pip_ep" != "$main_ep" ]] && pip_mark=" ${YELLOW}(替代)${NC}"
            echo -e "  pip:    ${GREEN}已设置${NC} ($pip_ep$pip_mark)"
        else
            echo -e "  pip:    ${YELLOW}N/A${NC} (需HTTP协议)"
        fi
    else
        echo -e "  pip:    ${RED}未设置${NC}"
    fi

    # conda (仅 HTTP 协议支持)
    if command -v conda &>/dev/null; then
        local conda_proxy=$(conda config --get proxy_servers.http 2>/dev/null || echo "")
        if [[ -n "$conda_proxy" ]]; then
            local conda_ep="${conda_proxy#http://}"
            if [[ "$PROXY_PROTOCOLS" == *"http"* ]]; then
                local conda_mark=""
                [[ -n "$conda_ep" && "$conda_ep" != "$main_ep" ]] && conda_mark=" ${YELLOW}(替代)${NC}"
                echo -e "  conda:  ${GREEN}已设置${NC} ($conda_ep$conda_mark)"
            else
                echo -e "  conda:  ${YELLOW}N/A${NC} (需HTTP协议)"
            fi
        else
            echo -e "  conda:  ${RED}未设置${NC}"
        fi
    fi

    # wget (仅 HTTP 协议支持)
    if [[ -f "$HOME/.wgetrc" ]]; then
        local wget_proxy=$(grep "^http_proxy\s*=" "$HOME/.wgetrc" 2>/dev/null | sed 's/http_proxy\s*=\s*//' | head -1)
        local wget_ep="${wget_proxy#http://}"
        if [[ "$PROXY_PROTOCOLS" == *"http"* ]]; then
            local wget_mark=""
            [[ -n "$wget_ep" && "$wget_ep" != "$main_ep" ]] && wget_mark=" ${YELLOW}(替代)${NC}"
            echo -e "  wget:   ${GREEN}已设置${NC} ($wget_ep$wget_mark)"
        else
            echo -e "  wget:   ${YELLOW}N/A${NC} (需HTTP协议)"
        fi
    else
        echo -e "  wget:   ${RED}未设置${NC}"
    fi

    # curl (HTTP和socks5都支持)
    if [[ -f "$HOME/.curlrc" ]]; then
        local curl_proxy=$(grep "^proxy\s*=" "$HOME/.curlrc" 2>/dev/null | sed 's/proxy\s*=\s*"//;s/"$//' | head -1)
        local curl_ep="${curl_proxy#http://}"
        local curl_mark=""
        [[ -n "$curl_ep" && "$curl_ep" != "$main_ep" ]] && curl_mark=" ${YELLOW}(替代)${NC}"
        echo -e "  curl:   ${GREEN}已设置${NC} ($curl_ep$curl_mark)"
    else
        echo -e "  curl:   ${RED}未设置${NC}"
    fi

    # SSH
    if [[ -f "$HOME/.ssh/config" ]] && grep -q "ProxyCommand" "$HOME/.ssh/config" 2>/dev/null; then
        local ssh_ep=$(grep "ProxyCommand" "$HOME/.ssh/config" 2>/dev/null | head -1 | grep -oP '\-x\s+\K[^\s]+' || echo "")
        local ssh_mark=""
        [[ -n "$ssh_ep" && "$ssh_ep" != "$main_ep" ]] && ssh_mark=" ${YELLOW}(替代)${NC}"
        echo -e "  SSH:    ${GREEN}已设置${NC} ($ssh_ep$ssh_mark)"
    else
        echo -e "  SSH:    ${RED}未设置${NC}"
    fi
}

# ============================================
# 安装命令
# ============================================

cmd_install() {
    local install_dir="${1:-$HOME/.local/bin}"
    local script_name="proxy"

    mkdir -p "$install_dir"

    # 复制脚本到安装目录
    cp "$0" "$install_dir/$script_name"
    chmod +x "$install_dir/$script_name"

    log_info "脚本已安装到: $install_dir/$script_name"

    # 检查 PATH
    if [[ ":$PATH:" != *":$install_dir:"* ]]; then
        echo ""
        log_warn "$install_dir 不在 PATH 中"
        echo "请添加以下内容到 ~/.bashrc 或 ~/.zshrc:"
        echo "  export PATH=\"$install_dir:\$PATH\""
    else
        echo -e "  现在可以使用: ${GREEN}proxy${NC} 命令"
    fi
}

cmd_uninstall() {
    local install_dir="${1:-$HOME/.local/bin}"
    local script_name="proxy"

    # 先停止代理
    cmd_stop 2>/dev/null || true

    # 删除脚本
    if [[ -f "$install_dir/$script_name" ]]; then
        rm -f "$install_dir/$script_name"
        log_info "脚本已从 $install_dir 移除"
    fi

    # 询问是否删除配置
    echo ""
    echo -e "${YELLOW}提示:${NC} 删除配置文件将清除所有代理历史记录和端点检测结果"
    read -p "是否删除所有配置文件? (y/N): " answer
    if [[ "$answer" =~ ^[Yy]$ ]]; then
        rm -rf "$CONFIG_DIR"
        log_info "配置文件已删除: $CONFIG_DIR"
    fi
}

# ============================================
# 主程序
# ============================================

show_usage() {
    echo "Usage: $0 [start|stop|restart|status|install|uninstall]"
    echo ""
    echo "Commands:"
    echo "  start       设置代理 (默认)"
    echo "  stop        清除代理"
    echo "  restart     重启代理"
    echo "  status      查看状态"
    echo "  install     安装到 PATH (默认 ~/.local/bin)"
    echo "  uninstall   卸载并清理"
    echo ""
    echo "Examples:"
    echo "  $0                    # 设置代理"
    echo "  $0 start              # 设置代理"
    echo "  $0 stop               # 清除代理"
    echo "  $0 status             # 查看状态"
    echo "  $0 install            # 安装到 ~/.local/bin"
    echo "  $0 install /usr/bin   # 安装到系统目录 (需要sudo)"
}

main() {
    local cmd="${1:-start}"
    shift 2>/dev/null || true

    case "$cmd" in
        start|s|on)
            cmd_start
            ;;
        stop|off)
            cmd_stop
            ;;
        restart|r|re)
            cmd_restart
            ;;
        status|st)
            cmd_status
            ;;
        install)
            cmd_install "$@"
            ;;
        uninstall)
            cmd_uninstall "$@"
            ;;
        -h|--help|help)
            show_usage
            ;;
        *)
            log_error "未知命令: $cmd"
            show_usage
            exit 1
            ;;
    esac
}

main "$@"
