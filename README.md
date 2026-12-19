# EnvLauncher

macOS 原生单应用环境变量隔离启动器（**方案 A：单应用可见 + 原应用签名零改动**）。

## 核心特性

- **严格单应用隔离（零全局污染）**：通过 macOS 原生 `NSWorkspace.OpenConfiguration.environment` 仅向目标软件进程注入环境变量，**绝不调用 `launchctl setenv`**，其他软件完全无法读取。
- **原应用签名 100% 完整**：**绝不修改**目标 `.app` 内部的 `Info.plist`（`LSEnvironment`）或任何二进制文件，完全保留苹果公证、开发者代码签名、钥匙串权限、TCC 隐私授权及应用内自动更新。
- **一键生成独立启动器 `.app`**：内置预编译原生二进制 `EnvLauncherShim`（Apple Silicon `arm64`），可为目标软件生成可拖入程序坞 / 聚焦搜索的专属启动器（默认保存至 `~/Applications/EnvLaunchers/<软件名> (Env).app`），无 Terminal 黑框、无常驻后台进程；修改 EnvLauncher 变量后下次启动器自动同步生效。
- **全局环境变量池 + 程序坞原位替换**：支持全局统一生效与单软件按需点选两种复用方式，并支持一键将新启动器固定到程序坞或原位替换原应用图标（保持原顺序）。
- **高性能低开销架构**：
  - **主程序与启动器共享唯一 Schema**（`Sources/Shared/EnvLauncherSchema.swift`），杜绝两端数据结构漂移；
  - **防抖异步原子落盘**（`ProfileStore` 专用串行 `ioQueue` 250 ms 合并写入 + 退出/启动前同步 `flushPendingSaves()`），打字零主线程磁盘 I/O；
  - **事件驱动运行监控**（`RunningAppMonitor` 监听 `NSWorkspace` 启停通知，O(1) 集合查询，零定时轮询）；
  - **有界图标内存缓存**（`AppIconCache` `NSCache` 上限 256 项，消除 SwiftUI 渲染期重复 IconServices 查询）。
- **自动编译 Apple Silicon (`arm64`) DMG**：内置 `scripts/package-dmg.sh` 与 GitHub Actions 工作流（`.github/workflows/build-dmg.yml`），每次推送至 `main`/`master` 自动构建并更新 `nightly` 预发布 DMG，推送 `v*` 标签自动发布正式 Release。

## 目录结构

```text
EnvLauncher/
├── .github/workflows/build-dmg.yml       # Push / Tag 自动编译并发布 arm64 DMG
├── Sources/
│   ├── Shared/EnvLauncherSchema.swift    # 主程序与 Shim 共享模型、零分配 POSIX 校验与 .env 解析
│   ├── Storage/ProfileStore.swift        # 线程安全防抖异步原子存储（0700/0600 权限）
│   ├── Core/
│   │   ├── AppContainer.swift            # 统一依赖装配与退出生命周期收口
│   │   ├── AppIconCache.swift            # 有界线程安全应用图标缓存
│   │   └── RunningAppMonitor.swift       # 事件驱动 O(1) 运行中应用监控
│   ├── Engine/
│   │   ├── AppDiscovery.swift            # 异步扫描本机已安装 .app
│   │   ├── IsolatedLauncher.swift        # 方案 A 单进程隔离启动与 open --env 命令生成
│   │   ├── WrapperGenerator.swift        # 原生独立启动器 .app 生成与图标拷贝
│   │   └── DockManager.swift             # 程序坞固定、原位替换与一键还原
│   ├── UI/
│   │   ├── MainViewModel.swift           # 状态机、防抖保存、磁盘/程序坞状态缓存与交互逻辑
│   │   ├── GlobalVariablesView.swift     # 全局环境变量池管理视图
│   │   ├── ContentView.swift             # NavigationSplitView 主壳层
│   │   ├── ProfileEditorView.swift       # 详情编辑、全局变量选用与 LazyVStack 变量表
│   │   └── SheetsAndRows.swift           # 列表行、应用选择器与批量导入弹窗
│   ├── SelfTest.swift                    # 内置单元测试、64 路并发压测与性能基准
│   └── main.swift                        # GUI & CLI 入口
├── Shim/
│   └── EnvLauncherShim.swift             # 独立启动器 .app 轻量原生二进制内核
├── Resources/
│   ├── Info.plist
│   └── AppIcon.icns                      # 纯扁平零渐变原生 macOS 图标
├── scripts/
│   ├── generate-icon.sh                  # 生成零渐变扁平图标 AppIcon.icns
│   ├── package-dmg.sh                    # 编译 arm64 .app 并打包 .dmg + .sha256
│   └── run-tests.sh                      # 编译 + 单元测试 + 端到端隔离与签名零改动测试
├── build.sh                              # 一键编译 Apple Silicon (arm64) .app
└── VERSION
```

## 编译、测试与打包 DMG

要求：macOS 14.0+（Apple Silicon `arm64`）与 Xcode Command Line Tools（`swiftc`）。

```bash
cd /Users/pony/work/tools/EnvLauncher

# 1. 运行全量单元测试、并发压测与端到端隔离验证
./scripts/run-tests.sh

# 2. 编译 arm64 .app（产物：build/EnvLauncher.app）
./build.sh

# 3. 编译 arm64 并打包 DMG + SHA-256（产物：dist/）
./scripts/package-dmg.sh
```

### GitHub 自动编译 DMG

已配置 `.github/workflows/build-dmg.yml`：
- **推送到 `main` / `master`**：自动运行全量测试、编译 Apple Silicon (`arm64`) 并打包 DMG 上传至 Actions Artifacts，同时更新 `nightly` Pre-release。
- **推送 `v*` 标签（如 `v1.0.0`）**：自动创建对应版本的正式 GitHub Release 并附带 `.dmg` 与 `.sha256` 校验文件。
- *(首次在 GitHub 仓库启用时，请在仓库 **Settings → Actions → General → Workflow permissions** 勾选 **Read and write permissions**。)*

## 卸载方式

1. 删除 `EnvLauncher.app`（如果拖入了 `/Applications`）。
2. 如需清除配置与已生成的独立启动器：
   ```bash
   rm -rf ~/Library/Application\ Support/EnvLauncher
   rm -rf ~/Applications/EnvLaunchers
   ```
   （不会对任何原软件或系统全局环境产生残留影响。）
