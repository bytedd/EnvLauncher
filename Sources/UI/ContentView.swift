import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: MainViewModel
    @ObservedObject var runningMonitor: RunningAppMonitor
    var toolbarHeight: CGFloat = 34
    @State private var isSidebarVisible: Bool = true

    private let sidebarWidth: CGFloat = 276

    var body: some View {
        VStack(spacing: 0) {
            topToolbarView
            Divider()
            HStack(spacing: 0) {
                if isSidebarVisible {
                    sidebarView
                        .frame(width: sidebarWidth)
                        .background(Color(nsColor: .textBackgroundColor))
                        .transition(.move(edge: .leading))
                    Divider()
                }
                detailContainerView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 880, minHeight: 580)
        .sheet(isPresented: $viewModel.showingAppPicker) {
            AppPickerSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showingBatchImport) {
            BatchImportSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showingOperationLogs) {
            OperationLogSheet(viewModel: viewModel)
        }
        .onAppear {
            viewModel.refreshDiskStatusCache()
            runningMonitor.refreshSnapshot()
        }
    }

    // MARK: - Top Unified Toolbar
    // `toolbarHeight` is measured directly from `closeButton.frame.midY * 2` in AppDelegate,
    // guaranteeing that the traffic lights, app title, sidebar toggle, and Operation Log button
    // sit on the exact same horizontal centerline across all macOS versions.

    private var topToolbarView: some View {
        HStack(spacing: 0) {
            // Fixed-width left zone aligned pixel-for-pixel with the sidebar right edge
            HStack(spacing: 8) {
                Spacer().frame(width: 72) // Space for macOS traffic lights
                Text("EnvLauncher")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.primary)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isSidebarVisible.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(isSidebarVisible ? "隐藏左侧面板" : "显示左侧面板")
            }
            .padding(.trailing, 10)
            .frame(width: sidebarWidth, height: toolbarHeight)

            if isSidebarVisible {
                Divider()
                    .frame(height: 16)
            }

            // Right detail toolbar zone: Operation Log pinned to the far right
            HStack(spacing: 8) {
                Spacer()
                Button {
                    viewModel.flushAndOpenOperationLogs()
                } label: {
                    Label("操作记录", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("查看环境变量变更与启动操作记录（最多保留 300 条）")
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: toolbarHeight, maxHeight: toolbarHeight)
        }
        .frame(height: toolbarHeight)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        let profiles = viewModel.config.profiles
        let runningUnconfigured = viewModel.runningUnconfiguredApps(from: runningMonitor.runningRegularApps)

        return VStack(spacing: 0) {
            // Pinned Global Variables entry (stays fixed above the scrollable app list)
            Button {
                viewModel.sidebarSelection = .globalVariables
            } label: {
                let isSelected = viewModel.isShowingGlobalVariables
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? Color.white.opacity(0.22) : Color.accentColor.opacity(0.14))
                            .frame(width: 28, height: 28)
                        Image(systemName: "globe")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(isSelected ? .white : .accentColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("全局环境变量")
                            .font(.body.weight(.medium))
                            .foregroundColor(isSelected ? .white : .primary)
                        Text("全局生效 \(viewModel.globalApplyToAllCount) / 共 \(viewModel.validGlobalVariableCount) 项")
                            .font(.caption2)
                            .foregroundColor(isSelected ? .white.opacity(0.85) : .secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color(nsColor: .controlBackgroundColor).opacity(0.65))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            // Scrollable app list matching right-hand background + guaranteed scroll-to-top on add
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        Color.clear
                            .frame(height: 1)
                            .id("sidebar-list-top")

                        if !profiles.isEmpty {
                            Text("已配置应用 (\(profiles.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 6)
                                .padding(.bottom, 4)

                            ForEach(profiles) { profile in
                                let isSelected = viewModel.selectedProfileId == profile.id
                                Button {
                                    viewModel.sidebarSelection = .profile(profile.id)
                                } label: {
                                    ProfileRow(
                                        profile: profile,
                                        effectiveCount: viewModel.effectiveVariableCount(for: profile),
                                        icon: viewModel.iconForApp(path: profile.appPath),
                                        wrapperExists: viewModel.diskStatus(for: profile).wrapperExists,
                                        isRunning: runningMonitor.isRunning(profile: profile),
                                        isSelected: isSelected
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("移除配置", role: .destructive) {
                                        viewModel.deleteProfile(profile)
                                    }
                                }
                            }
                        }

                        if !runningUnconfigured.isEmpty {
                            Text("当前运行中 (\(runningUnconfigured.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, profiles.isEmpty ? 6 : 12)
                                .padding(.bottom, 4)

                            ForEach(runningUnconfigured) { app in
                                RunningAppRow(
                                    app: app,
                                    icon: viewModel.iconForApp(path: app.path),
                                    onAdd: {
                                        viewModel.addProfile(for: app)
                                    }
                                )
                                .padding(.horizontal, 10)
                            }
                        }

                        if profiles.isEmpty && runningUnconfigured.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "app.badge.plus")
                                    .font(.system(size: 26))
                                    .foregroundColor(.secondary)
                                Text("暂无已配置的应用")
                                    .font(.callout)
                                    .foregroundColor(.secondary)
                                Text("点击下方「添加应用」或打开软件")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: viewModel.sidebarScrollTopToken) { _, _ in
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo("sidebar-list-top", anchor: .top)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    viewModel.showingAppPicker = true
                } label: {
                    Label("添加应用", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Detail Container

    private var detailContainerView: some View {
        VStack(spacing: 0) {
            if viewModel.isShowingGlobalVariables {
                GlobalVariablesView(viewModel: viewModel)
                if let banner = viewModel.banner {
                    StatusBannerBar(banner: banner) {
                        viewModel.banner = nil
                    }
                }
            } else if let idx = viewModel.selectedProfileIndex {
                let profile = viewModel.config.profiles[idx]
                // ProfileEditorView renders StatusBannerBar directly above its pinned bottom footer
                // so the launcher status + copy command bar always stays anchored at the very bottom.
                ProfileEditorView(
                    profileIndex: idx,
                    profileBinding: $viewModel.config.profiles[idx],
                    icon: viewModel.iconForApp(path: profile.appPath),
                    diskStatus: viewModel.diskStatus(for: profile),
                    dockStatus: viewModel.dockStatus(for: profile),
                    isRunning: runningMonitor.isRunning(profile: profile),
                    viewModel: viewModel
                )
            } else {
                emptyDetailView
                if let banner = viewModel.banner {
                    StatusBannerBar(banner: banner) {
                        viewModel.banner = nil
                    }
                }
            }
        }
    }

    private var emptyDetailView: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 42))
                .foregroundColor(.accentColor)
            Text("单应用环境变量隔离启动器")
                .font(.title2.weight(.semibold))
            Text("仅为指定软件注入启动环境变量，不污染系统全局环境，不修改原应用包与代码签名。")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button {
                    viewModel.showingAppPicker = true
                } label: {
                    Label("从已安装应用选择", systemImage: "plus.app")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    viewModel.browseAndAddApp()
                } label: {
                    Label("手动选择 .app 文件", systemImage: "folder")
                }

                Button {
                    viewModel.sidebarSelection = .globalVariables
                } label: {
                    Label("管理全局环境变量", systemImage: "globe")
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct StatusBannerBar: View {
    let banner: StatusBanner
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: banner.style.iconName)
                    .foregroundColor(banner.style.color)
                Text(banner.message)
                    .font(.callout)
                    .lineLimit(2)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(banner.style.color.opacity(0.08))
        }
    }
}
