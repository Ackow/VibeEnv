# VibeEnv（macOS + Windows 双端纯原生开发环境助手）

面向国内网络环境的 **全机开发环境管理 + 课程资源热更新** 双端原生工具：
- **macOS 原生版**：SwiftUI + AppKit（macOS 13–26，支持 macOS 26 原生 Liquid Glass 侧边栏与工具栏）
- **Windows 原生版**：C# WPF（.NET Framework 4.8，Win10/11 系统预装零依赖，单文件约 **1.1 MB**，支持 Windows 11 Mica 材质与圆角窗口）

## 核心特性（双端功能与视觉保持一致）

1. **全机多版本环境管理（非隔离，可持续扩展更多语言/工具）**
   - **Python**：国内镜像（淘宝 `npmmirror` / 华为云）下载官方安装包全机安装，支持扫描全机已有版本，一键切换全局默认版本并自动维护 PATH 优先级（Windows 端自动把 Python 置顶在 `WindowsApps` 之前）。
   - **Node.js**：淘宝 `npmmirror` 下载官方包全机部署，支持纳管 NVM / Homebrew，一键切换全机默认 `node` / `npm` / `npx`。
   - 支持一键打开原生终端（macOS `Terminal` / Windows `PowerShell`）验证全机版本与生效源。
2. **国内镜像全机默认写入 + 设置页可视化切换**
   - 首次启动自动写入 **pip 清华大学源** 与 **npm 淘宝 `npmmirror` 源**（含 `electron_mirror`）。
   - 「镜像设置」页可随时切换清华 / 阿里云 / 华为云 / 中科大 / 腾讯云 / 官方源，并支持同步全机用户、并发测速、清理缓存与一键复制脱敏诊断报告。
3. **Trae CN、插件与 Git 一键部署**
   - **Trae CN**：通过官方国内版本接口与国内 CDN（`lf-cdn.trae.com.cn`）直连下载安装，自动注册 `trae-cn` 命令，支持从「下载」文件夹自动接管已下载安装包。
   - **Trae CN 插件**：一键安装 **DBCode (`DBCode.dbcode`)**，支持导入离线 `.vsix`。
   - **Git**：Windows 走淘宝 `git-for-windows` 国内镜像静默安装；macOS 检测并唤起命令行工具安装器。
4. **内置「团团笔记」2 天课程资源包（离线可用、零密钥泄露）**
   - 直接释放 `01-starter` 初始空壳工程（含 `AGENTS.md`、`.agents/skills/liquid-glass/`、图标素材）、分阶段提示词练习单（HTML 一键复制版 + Markdown）、1.5 天二次开发指南，并自动安装 `flask`、`requests`。
   - 内置口令保护的 `02-complete` 教师完整参考版（默认口令 `tuantuan2026`，自动排除密钥与本地库）。
5. **自动更新检测 + 热更新（GitHub 主仓 + Gitee 国内 Release 阵地）**
   - 启动静默检测 & 设置页手动检查更新：按 **Gitee Raw → jsDelivr 国内镜像 → GitHub Raw** 多源拉取 `updates/latest.json`。
   - **资源热更新**：无需重装软件即可热更新最新课程包与 `defaults.json` 环境配置。
   - **软件本体更新**：支持 Gitee Release 优先 + GitHub 反代池自动回退 + SHA-256 校验，下载后自动替换并重启。

## GitHub + Gitee 自动发版配置

推送标签（如 `git tag v1.1.0 && git push origin v1.1.0`）或在 GitHub Actions 手动运行 `Release VibeEnv`，会自动完成 macOS/Windows 双端构建、生成 `updates/latest.json`、发布 GitHub Release 并同步代码与附件到 Gitee Release。

只需在 GitHub 仓库 `Settings -> Secrets and variables -> Actions` 添加 2 个 Secret：
- `GITEE_REPO`：你的 Gitee 仓库路径，例如 `你的用户名/VibeEnv`
- `GITEE_TOKEN`：Gitee 私人令牌（勾选 `projects` 与 `pull_requests` 权限）

## 成品与本地构建

当前已编译产物位于 `dist/`：
- macOS：`dist/VibeEnv.app`
- Windows（Win10/11 零依赖单文件）：`dist/VibeEnv-win.exe`

```zsh
# macOS 本机架构 / Universal (arm64 + x86_64)
./macos/scripts/build-app.sh
./macos/scripts/build-app.sh --universal

# Windows (.NET Framework 4.8 单文件，可在 macOS 交叉编译，或在 Windows 运行 build-win.ps1)
./windows/scripts/build-win.sh
```
