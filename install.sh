#!/bin/bash
#
# ccenv - Claude Code 研发环境一键安装
# 在线安装: curl -fsSL https://raw.githubusercontent.com/YOUR_ORG/ccenv/main/install.sh | bash
# 指定仓库: CCENV_REPO=org/ccenv curl -fsSL ... | bash
#
# 支持: WSL2 Ubuntu/Debian，纯 Linux Ubuntu/Debian
#

set -euo pipefail

VERSION="0.1.0"

# GitHub 仓库（可被环境变量覆盖）
CCENV_REPO="${CCENV_REPO:-YOUR_ORG/ccenv}"
CCENV_BRANCH="${CCENV_BRANCH:-main}"
CCENV_BASE="https://raw.githubusercontent.com/$CCENV_REPO/$CCENV_BRANCH"

LOCAL_BIN="$HOME/.local/bin"
LOG_FILE="/tmp/ccenv-install-$(date +%Y%m%d_%H%M%S).log"

# 安装模式：local/remote，由 detect_source_mode 设置
SOURCE_MODE="remote"
SOURCE_DIR=""
_CLONE_DIR=""

# 颜色
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step()  { echo -e "\n${CYAN}>>> $1${NC}"; }

exec > >(tee -a "$LOG_FILE") 2>&1

# ============================================
# 前置检查
# ============================================

check_environment() {
    if ! grep -qi microsoft /proc/version 2>/dev/null; then
        log_warn "未检测到 WSL2 环境，脚本仍将继续执行"
    fi
    if ! grep -qiE 'ubuntu|debian' /etc/os-release 2>/dev/null; then
        log_warn "此脚本主要针对 Ubuntu/Debian，其他发行版可能需要手动调整"
    fi
    log_info "环境: $(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2 || uname -a)"
    log_info "仓库: $CCENV_REPO ($CCENV_BRANCH)"
}

ensure_deps() {
    local missing=()
    command -v curl &>/dev/null || missing+=(curl)
    command -v jq &>/dev/null || missing+=(jq)
    command -v git &>/dev/null || missing+=(git)

    if [[ ${#missing[@]} -gt 0 ]]; then
        log_info "安装缺失依赖: ${missing[*]}"
        sudo apt-get update -qq
        sudo apt-get install -y -qq "${missing[@]}"
    fi
}

ensure_path() {
    mkdir -p "$LOCAL_BIN"
    for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
        [[ -f "$rc" ]] || continue
        if ! grep -q '"$HOME/.local/bin"' "$rc" 2>/dev/null && ! grep -q "'$HOME/.local/bin'" "$rc" 2>/dev/null; then
            printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$rc"
        fi
    done
    export PATH="$LOCAL_BIN:$PATH"
}

# 检测安装模式：本地项目目录 vs 远程 GitHub 下载
detect_source_mode() {
    local script_dir
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

    # 检测脚本所在目录是否为本项目目录（有 install.sh + bin/ 或 templates/）
    if [[ -f "$script_dir/install.sh" ]] && { [[ -d "$script_dir/bin" ]] || [[ -d "$script_dir/templates" ]]; }; then
        SOURCE_MODE="local"
        SOURCE_DIR="$script_dir"
        log_info "安装模式: 本地 ($SOURCE_DIR)"
    else
        SOURCE_MODE="remote"
        log_info "安装模式: 远程 ($CCENV_REPO)"
    fi
}

# 从本地或远程获取文件
# 本地模式: 直接 cp
# 远程模式: 先 curl，失败回退 git clone
get_file() {
    local path="$1"
    local dest="${2:-$LOCAL_BIN/$(basename "$path")}"

    if [[ "$SOURCE_MODE" == "local" ]]; then
        cp "$SOURCE_DIR/$path" "$dest"
        return 0
    fi

    # 远程模式：先尝试 curl
    if curl -fsSL "$CCENV_BASE/$path" -o "$dest" 2>/dev/null; then
        return 0
    fi

    # curl 失败，回退 git clone
    if [[ -z "${_CLONE_DIR:-}" ]]; then
        log_info "直接下载失败，尝试 git clone..."
        _CLONE_DIR=$(mktemp -d)
        git clone --depth 1 -b "$CCENV_BRANCH" "https://github.com/$CCENV_REPO.git" "$_CLONE_DIR" 2>/dev/null || {
            log_error "git clone 也失败，请检查 CCENV_REPO=$CCENV_REPO CCENV_BRANCH=$CCENV_BRANCH"
            rm -rf "$_CLONE_DIR"
            _CLONE_DIR=""
            return 1
        }
    fi

    if [[ -f "$_CLONE_DIR/$path" ]]; then
        cp "$_CLONE_DIR/$path" "$dest"
    else
        log_error "文件不存在: $path"
        return 1
    fi
}

# ============================================
# 安装步骤
# ============================================

step_chsrc() {
    log_step "安装 chsrc 换源工具"
    if command -v chsrc &>/dev/null; then
        log_info "chsrc 已安装，跳过"
        return 0
    fi

    curl -fsSL https://chsrc.run/posix | sudo bash
    log_info "chsrc 已安装"

    echo ""
    echo -e "${YELLOW}提示:${NC} 可以使用 chsrc 对系统包管理器换源以加速下载"
    read -p "是否对当前系统换源？[y/N]: " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] && sudo chsrc set ubuntu
}

step_uv() {
    log_step "安装 uv（Python 包管理器）"
    if command -v uv &>/dev/null; then
        log_info "uv 已安装: $(uv --version)"
        return 0
    fi

    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$PATH"
    log_info "uv 已安装: $(uv --version)"
}

step_nvm() {
    log_step "安装 nvm（Node 版本管理器）"
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    if [[ -s "$NVM_DIR/nvm.sh" ]]; then
        . "$NVM_DIR/nvm.sh"
        log_info "nvm 已安装: $(nvm --version)，跳过"
    else
        curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash
        [[ -s "$NVM_DIR/nvm.sh" ]] && . "$NVM_DIR/nvm.sh"
        nvm install --lts
        log_info "nvm + Node $(node --version) 已安装"
    fi
    # 确保 nvm 管理的 node 在 PATH 中供后续步骤使用
    if command -v node &>/dev/null; then
        local node_path
        node_path="$(dirname "$(command -v node)")"
        export PATH="$node_path:$PATH"
    fi
}

step_claude_code() {
    log_step "安装 Claude Code"
    if command -v claude &>/dev/null; then
        log_info "Claude Code 已安装: $(claude --version 2>/dev/null || echo '已存在')"
        return 0
    fi

    # 确保 node 可用（nvm 可能刚安装，需要重新加载）
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    [[ -s "$NVM_DIR/nvm.sh" ]] && . "$NVM_DIR/nvm.sh"

    if ! command -v node &>/dev/null; then
        log_info "Node.js 不存在，通过 nodesource 安装 Node 22..."
        curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
        sudo apt-get install -y nodejs
    fi

    npm install -g @anthropic-ai/claude-code
    log_info "Claude Code 已安装: $(claude --version)"
}

step_rtk() {
    log_step "安装 rtk（Token 优化工具）"
    if command -v rtk &>/dev/null; then
        log_info "rtk 已安装: $(rtk --version 2>/dev/null || echo '已存在')"
        return 0
    fi

    if ! command -v cargo &>/dev/null; then
        log_info "安装 Rust 工具链..."
        curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
        . "$HOME/.cargo/env"
    fi

    cargo install rtk
    log_info "rtk 已安装: $(rtk --version 2>/dev/null || echo '完成')"
}

step_cc_switch() {
    log_step "安装 cc-switch（模型/供应商管理工具）"
    if command -v cc-switch &>/dev/null; then
        log_info "cc-switch 已安装: $(cc-switch --version 2>/dev/null || echo '已存在')"
        return 0
    fi

    log_info "从 GitHub 下载 cc-switch-cli..."
    curl -fsSL https://github.com/SaladDay/cc-switch-cli/releases/latest/download/install.sh | bash
    # cc-switch 安装脚本默认安装到 ~/.local/bin，确保 PATH 包含
    export PATH="$HOME/.local/bin:$PATH"

    if command -v cc-switch &>/dev/null; then
        log_info "cc-switch 已安装: $(cc-switch --version 2>/dev/null || echo '完成')"
    else
        log_warn "cc-switch 安装可能未成功，请检查输出"
    fi
}

step_docker() {
    log_step "安装 Docker + Docker Compose"
    if command -v docker &>/dev/null; then
        log_info "Docker 已安装: $(docker --version)"
        return 0
    fi

    curl -fsSL https://get.docker.com | sudo sh
    sudo usermod -aG docker "$USER"
    log_info "Docker + Compose 已安装: $(docker --version)"
    log_warn "请执行 newgrp docker 或重新登录终端激活 Docker 权限"
}

step_claude_md() {
    log_step "配置全局 CLAUDE.md"
    local claude_dir="$HOME/.claude"
    local target="$claude_dir/CLAUDE.md"
    mkdir -p "$claude_dir"

    # 获取模板内容
    local template=""
    local tcount=0
    for f in CLAUDE-me.md CLAUDE-Karpathy.md; do
        local tmp="/tmp/ccenv-$f"
        if get_file "templates/$f" "$tmp"; then
            local content
            content=$(cat "$tmp")
            if [[ -n "$content" ]]; then
                [[ $tcount -gt 0 ]] && template+=$'\n\n'
                template+="$content"
                tcount=$((tcount + 1))
            fi
            rm -f "$tmp"
        else
            log_warn "获取 $f 失败，跳过"
        fi
    done

    if [[ $tcount -eq 0 ]]; then
        log_warn "未获取到任何模板文件"
        return 0
    fi

    # 已有内容时提供交互选择
    if [[ -s "$target" ]]; then
        echo ""
        echo -e "${YELLOW}提示:${NC} 全局 CLAUDE.md 已存在，请选择处理方式"
        echo -e "  ${CYAN}1.${NC} 保留现有内容（不做任何修改）"
        echo -e "  ${CYAN}2.${NC} 替换为模板内容（现有内容将被覆盖）"
        echo -e "  ${CYAN}3.${NC} 智能合并（去重合并现有内容和模板内容）"
        read -p "请选择 [1-3, 默认1]: " choice
        case "${choice:-1}" in
            1) log_info "保留现有 CLAUDE.md，不做修改"; return 0 ;;
            2) echo "$template" > "$target"; log_info "CLAUDE.md 已替换为模板内容（$tcount 个文件）" ;;
            3)
                local existing
                existing=$(cat "$target")
                # 优先使用 claude -p 做智能合并
                if command -v claude &>/dev/null; then
                    log_info "使用 Claude 智能合并..."
                    local merged
                    merged=$(claude -p "将以下两段 CLAUDE.md 内容智能合并为一份，去除重复段落，保持结构清晰，不丢失任何独有内容。直接输出合并结果，不要解释。

--- 现有内容 ---
$existing

--- 模板内容 ---
$template" 2>/dev/null || true)
                    if [[ -n "$merged" ]]; then
                        echo "$merged" > "$target"
                        log_info "CLAUDE.md 已智能合并"
                    else
                        echo -e "${existing}\n\n${template}" > "$target"
                        log_warn "Claude 合并失败，回退为简单追加"
                    fi
                else
                    echo -e "${existing}\n\n${template}" > "$target"
                    log_info "CLAUDE.md 已追加合并（Claude 未安装，无法智能去重）"
                fi
                ;;
            *) log_info "无效选择，保留现有 CLAUDE.md"; return 0 ;;
        esac
        return 0
    fi

    # 全新安装，直接写入
    echo "$template" > "$target"
    log_info "全局 CLAUDE.md 已生成（合并了 $tcount 个文件）"
}

step_hooks() {
    log_step "配置 Claude Code hooks（rtk 集成）"
    local settings="$HOME/.claude/settings.json"
    [[ ! -f "$settings" ]] && echo '{}' > "$settings"

    if command -v rtk &>/dev/null; then
        if jq -e '.hooks.PreToolUse[]?.hooks[]? | select(.command == "rtk hook claude")' "$settings" &>/dev/null; then
            log_info "rtk hook 已存在，跳过"
            return 0
        fi
        local tmp=$(mktemp)
        jq '.hooks.PreToolUse += [{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"}]}]' \
           "$settings" > "$tmp" && mv "$tmp" "$settings"
        log_info "rtk hook 已配置到 Claude Code"
    else
        log_warn "rtk 未安装，跳过 hooks 配置"
    fi
}

step_proxy() {
    log_step "安装 proxy.sh（代理管理工具，可选）"
    local proxy_bin="$LOCAL_BIN/proxy"
    if [[ -x "$proxy_bin" ]]; then
        log_info "proxy.sh 已安装，跳过"
        return 0
    fi

    echo ""
    echo -e "${YELLOW}提示:${NC} proxy.sh 可自动检测 v2ray/clash 代理并配置系统/Docker/应用代理"
    echo -e "  功能: start|stop|restart|status|install|uninstall"
    echo -e "  适用: 需要通过代理访问境外网络的 WSL2/Linux 环境"
    read -p "是否安装 proxy.sh？[y/N]: " confirm
    [[ ! "$confirm" =~ ^[Yy]$ ]] && { log_info "跳过 proxy.sh 安装"; return 0; }

    get_file "bin/proxy.sh" "$proxy_bin"
    chmod +x "$proxy_bin"
    log_info "proxy.sh 已安装到 $proxy_bin"
    echo -e "  使用 ${CYAN}proxy start${NC} 启动代理配置"
}

# ============================================
# 主流程
# ============================================

main() {
    echo -e "${BOLD}=======================================${NC}"
    echo -e "${BOLD} ccenv - Claude Code 研发环境安装${NC}"
    echo -e "${BOLD}=======================================${NC}"
    echo -e "版本: v$VERSION"
    echo -e "日志: $LOG_FILE"
    echo -e "仓库: $CCENV_REPO\n"

    check_environment
    detect_source_mode
    ensure_deps
    ensure_path

    step_chsrc
    step_uv
    step_nvm
    step_claude_code
    step_rtk
    step_cc_switch
    step_docker
    step_claude_md
    step_hooks
    step_proxy

    echo ""
    echo -e "${BOLD}=======================================${NC}"
    echo -e "${GREEN} 安装完成！${NC}"
    echo -e "${BOLD}=======================================${NC}"
    echo ""
    echo -e "下一步:"
    echo -e "  1. ${CYAN}source ~/.bashrc${NC}"
    if command -v docker &>/dev/null; then
        echo -e "  2. ${CYAN}newgrp docker${NC}（或重新登录终端激活 Docker 权限）"
    fi
    echo -e "  3. ${CYAN}cc-switch provider add${NC} 添加 API 供应商"
    echo -e "  4. ${CYAN}cc-switch provider switch <id>${NC} 切换供应商"
    echo -e "  5. ${CYAN}claude${NC} 启动 Claude Code"
    echo ""
    echo -e "${BOLD}常用命令:${NC}"
    if command -v cc-switch &>/dev/null; then
        echo -e "  ${CYAN}cc-switch${NC}                     交互式管理（推荐）"
        echo -e "  ${CYAN}cc-switch provider list${NC}        查看所有供应商"
        echo -e "  ${CYAN}cc-switch provider current${NC}     查看当前供应商"
        echo -e "  ${CYAN}cc-switch provider speedtest <id>${NC} 测试供应商延迟"
        echo -e "  ${CYAN}cc-switch mcp list${NC}             查看 MCP 服务器"
        echo -e "  ${CYAN}cc-switch prompts list${NC}         查看 Prompt 预设"
        echo -e "  ${CYAN}cc-switch env check${NC}            检查环境冲突"
        echo -e "  ${CYAN}cc-switch update${NC}               更新 cc-switch"
    fi
    if [[ -x "$LOCAL_BIN/proxy" ]]; then
        echo -e "  ${CYAN}proxy start${NC}                    启动代理（检测 v2ray/clash）"
        echo -e "  ${CYAN}proxy status${NC}                   查看代理状态"
    else
        echo -e "  ${DIM}proxy start/stop/status${NC}        ${DIM}（未安装，重新运行 install.sh 可选安装）"
    fi
    echo -e "  ${CYAN}sudo chsrc set ubuntu${NC}           对系统换源"
    echo ""
    echo -e "日志: $LOG_FILE"

    # 清理 git clone 临时目录
    if [[ -n "${_CLONE_DIR:-}" && -d "$_CLONE_DIR" ]]; then
        rm -rf "$_CLONE_DIR"
    fi
}

main "$@"
