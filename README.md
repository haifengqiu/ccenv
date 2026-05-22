# ccenv

Claude Code 研发环境一键安装 + 模型/供应商切换工具。

## 快速安装

```bash
curl -fsSL https://raw.githubusercontent.com/YOUR_ORG/ccenv/main/install.sh | bash
```

指定仓库：
```bash
CCENV_REPO=your_org/ccenv curl -fsSL https://raw.githubusercontent.com/your_org/ccenv/main/install.sh | bash
```

## 安装内容

| # | 工具 | 说明 |
|---|------|------|
| 1 | chsrc | 换源工具 |
| 2 | uv | Python 包管理器 |
| 3 | nvm | Node 版本管理器 |
| 4 | Claude Code | AI 编程助手 |
| 5 | rtk | Token 优化工具 |
| 6 | cc-switch | 模型/供应商管理（[cc-switch-cli](https://github.com/SaladDay/cc-switch-cli)） |
| 7 | Docker | 容器运行时 |
| 8 | CLAUDE.md | 全局指令模板 |
| 9 | hooks | rtk hook 集成 |

> proxy.sh 默认不安装，安装时可选择是否包含。

## cc-switch 使用

[cc-switch-cli](https://github.com/SaladDay/cc-switch-cli) 是功能完善的 CLI 工具，支持 Claude Code / Codex / Gemini / OpenCode / OpenClaw 多应用管理。

```bash
cc-switch                                  # 交互式管理（推荐）
cc-switch provider list                    # 查看所有供应商
cc-switch provider add                     # 添加供应商（交互式引导）
cc-switch provider switch <id>             # 切换供应商
cc-switch provider current                 # 查看当前供应商
cc-switch provider speedtest <id>          # 测试供应商延迟
cc-switch provider stream-check <id>       # 流式健康检查
cc-switch provider fetch-models <id>       # 远程拉取模型列表
cc-switch mcp list                         # 查看 MCP 服务器
cc-switch prompts list                     # 查看 Prompt 预设
cc-switch env check                        # 检查环境冲突
cc-switch update                           # 更新 cc-switch
```

### 多应用支持

```bash
cc-switch --app claude provider list       # Claude Code（默认）
cc-switch --app codex provider list        # Codex
cc-switch --app gemini provider list       # Gemini
cc-switch --app opencode provider list     # OpenCode
```

### 安全须知

- **API Key 由 cc-switch 自行管理**，存储在 `~/.cc-switch/cc-switch.db`（SQLite），不进入本仓库。
- 请勿在项目内任何文件中硬编码 API Key。

## 项目结构

```
ccenv/
├── install.sh          # 一键安装脚本
├── bin/
│   └── proxy.sh        # 代理管理工具（可选）
├── templates/          # CLAUDE.md 模板
│   ├── CLAUDE-me.md
│   └── CLAUDE-Karpathy.md
└── .gitignore
```

## 适配环境

- WSL2 Ubuntu 22.04 / 24.04
- 纯 Linux Ubuntu/Debian（无需 WSL2）

## License

MIT
