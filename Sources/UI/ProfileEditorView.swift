import AppKit
import SwiftUI

struct ProfileEditorView: View {
    private enum CopiedCommandKind: Equatable {
        case launch
        case uninstall
    }

    let profileIndex: Int
    @Binding var profileBinding: AppEnvProfile
    let icon: NSImage
    let diskStatus: ProfileDiskStatus
    let dockStatus: ProfileDockStatus
    let isRunning: Bool
    @ObservedObject var viewModel: MainViewModel

    @State private var copiedCommand: CopiedCommandKind?
    @State private var copyResetWorkItem: DispatchWorkItem?

    var body: some View {
        let profile = profileBinding
        let effectiveCount = viewModel.effectiveVariableCount(for: profile)
        let canPinToDock = diskStatus.wrapperExists && diskStatus.appExists && !viewModel.isBusy

        VStack(spacing: 0) {
            // MARK: - Single-Row Header: App Identity + Primary Launch Copy & Add-to-Dock Controls
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(profile.name)
                            .font(.title3.weight(.semibold))

                        if isRunning {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                Text("运行中")
                                    .font(.caption2.weight(.medium))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.10))
                            .cornerRadius(5)
                        }

                        if dockStatus.isWrapperPinned {
                            BadgeChip(text: "已添加到程序坞", tint: .accentColor)
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        }
                    }

                    HStack(spacing: 5) {
                        Text(profile.appPath)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if dockStatus.isWrapperPinned, let wrapperPath = profile.wrapperPath, !wrapperPath.isEmpty {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.accentColor)

                            Text(wrapperPath)
                                .font(.caption)
                                .foregroundColor(.accentColor)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(wrapperPath)
                        }
                    }
                }

                Spacer()

                // Prominent Primary Switch + Dependent Add-to-Dock Button
                HStack(spacing: 8) {
                    if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .frame(width: 16, height: 16)
                            .transition(.opacity)
                    }

                    SwitchPill(
                        title: "生成启动副本",
                        isOn: Binding(
                            get: { diskStatus.wrapperExists },
                            set: { viewModel.setWrapperEnabled($0) }
                        ),
                        isActive: diskStatus.wrapperExists,
                        size: .regular,
                        disabled: viewModel.isBusy || !diskStatus.appExists
                    )
                    .help(
                        diskStatus.wrapperExists
                            ? "已生成带 ENV 角标的启动副本（通过它附带环境变量启动原软件）；关闭后将删除副本并自动清理程序坞图标"
                            : "开启后生成一个新的启动副本（右下角带 ENV 角标以区分原应用），打开它即可自动注入环境变量并启动原软件"
                    )

                    Button {
                        viewModel.pinSelectedWrapperToDock()
                    } label: {
                        Label("添加到程序坞", systemImage: dockStatus.isWrapperPinned ? "pin.fill" : "pin")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(
                                !canPinToDock
                                    ? .secondary
                                    : (dockStatus.isWrapperPinned ? .accentColor : .primary)
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(
                        PillActionButtonStyle(
                            isActive: dockStatus.isWrapperPinned,
                            isEnabled: canPinToDock
                        )
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(!canPinToDock)
                    .help(
                        diskStatus.wrapperExists
                            ? (
                                dockStatus.isWrapperPinned
                                    ? "该启动副本已固定在程序坞中（原图标保留，可自行在程序坞移除旧图标）"
                                    : "将启动副本追加添加到程序坞末尾（保留原应用图标，旧图标可自行取消固定）"
                            )
                            : "请先开启左侧「生成启动副本」开关后再添加到程序坞"
                    )
                }
                .animation(.easeInOut(duration: 0.16), value: viewModel.isBusy)

                Button(role: .destructive) {
                    viewModel.deleteProfile(profile)
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("移除此应用配置（不影响原软件）")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 14)

            Divider()

            // MARK: - Main Configuration Body
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("专属环境变量")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Text("共 \(effectiveCount) 项生效（专属 \(profile.enabledVariableCount) 项）")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer()

                            SwitchPill(
                                title: "继承全局环境变量",
                                isOn: Binding(
                                    get: { profileBinding.inheritGlobalVariables },
                                    set: { newValue in
                                        profileBinding.inheritGlobalVariables = newValue
                                        viewModel.saveCurrentChangesDebounced()
                                    }
                                ),
                                isActive: profile.inheritGlobalVariables,
                                size: .compact
                            )
                            .help(
                                profile.inheritGlobalVariables
                                    ? "已开启继承全局环境变量（当前全局生效 \(viewModel.globalApplyToAllCount) 项）；如需修改请前往左侧「全局环境变量」"
                                    : "已关闭继承全局环境变量（当前全局生效 \(viewModel.globalApplyToAllCount) 项）；开启后自动继承"
                            )

                            Button {
                                viewModel.openBatchImport(for: .selectedProfile)
                            } label: {
                                Label("批量粘贴导入", systemImage: "text.badge.plus")
                            }
                            .controlSize(.small)

                            Button {
                                viewModel.addVariableToSelected()
                            } label: {
                                Label("添加变量", systemImage: "plus")
                            }
                            .controlSize(.small)
                        }

                        if profile.variables.isEmpty {
                            Text("暂未配置专属环境变量，点击右上角「添加变量」或「批量粘贴导入」。")
                                .font(.callout)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 22)
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                                .cornerRadius(8)
                        } else {
                            LazyVStack(spacing: 6) {
                                HStack(spacing: 8) {
                                    Text("启用").frame(width: 34, alignment: .center)
                                    Text("变量名 (KEY)").frame(width: EnvTableLayout.keyColumnWidth, alignment: .leading)
                                    Text("变量值 (VALUE)").frame(minWidth: EnvTableLayout.valueMinWidth, maxWidth: .infinity, alignment: .leading)
                                    Text("备注").frame(width: EnvTableLayout.noteColumnWidth, alignment: .leading)
                                    Spacer().frame(width: EnvTableLayout.trailingActionsWidth)
                                }
                                .font(.caption.weight(.medium))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)

                                ForEach($profileBinding.variables) { $item in
                                    EnvVariableRow(
                                        item: $item,
                                        onChanged: { viewModel.saveCurrentChangesDebounced() },
                                        onDelete: { viewModel.removeVariable(id: item.id) }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // MARK: - Pinned Bottom Footer: Launch Copy Status & Terminal Commands
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: diskStatus.wrapperExists ? "checkmark.seal.fill" : "circle.dashed")
                        .foregroundColor(diskStatus.wrapperExists ? .green : .secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        if let wrapperPath = profile.wrapperPath, diskStatus.wrapperExists {
                            Text("启动副本已关联（修改变量后实时生效，无需重新生成）")
                                .font(.caption.weight(.medium))
                            Text(wrapperPath)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        } else {
                            Text("启动副本未启用")
                                .font(.caption.weight(.medium))
                                .foregroundColor(.secondary)
                            Text("打开右上角「生成启动副本」开关，即可生成带 ENV 角标的启动副本（默认保存至 ~/Applications/EnvLaunchers）。")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    if diskStatus.wrapperExists {
                        Button("访达定位") {
                            viewModel.revealWrapperInFinder()
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        viewModel.copyCLICommand()
                        flashCopied(.launch)
                    } label: {
                        Label(
                            copiedCommand == .launch ? "已复制启动命令" : "复制启动命令",
                            systemImage: copiedCommand == .launch ? "checkmark" : "doc.on.doc"
                        )
                        .foregroundColor(copiedCommand == .launch ? .green : .primary)
                    }
                    .controlSize(.small)
                    .help("复制单应用环境变量启动命令到剪贴板")

                    Button {
                        viewModel.copyUninstallCLICommand()
                        flashCopied(.uninstall)
                    } label: {
                        Label(
                            copiedCommand == .uninstall ? "已复制卸载命令" : "复制卸载命令",
                            systemImage: copiedCommand == .uninstall ? "checkmark" : "trash.slash"
                        )
                        .foregroundColor(copiedCommand == .uninstall ? .green : .primary)
                    }
                    .controlSize(.small)
                    .help("复制移除启动副本的终端命令到剪贴板（不影响原应用）")

                    Spacer()
                }
                .animation(.easeInOut(duration: 0.16), value: copiedCommand)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .onChange(of: profile.id) { _, _ in
            copyResetWorkItem?.cancel()
            copiedCommand = nil
        }
        .onDisappear {
            copyResetWorkItem?.cancel()
        }
    }

    private func flashCopied(_ kind: CopiedCommandKind) {
        copyResetWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.16)) {
            copiedCommand = kind
        }
        let work = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.16)) {
                if copiedCommand == kind {
                    copiedCommand = nil
                }
            }
        }
        copyResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
