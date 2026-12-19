import SwiftUI

struct OperationLogSheet: View {
    @ObservedObject var viewModel: MainViewModel
    @State private var selectedAppFilter: String = ""
    @State private var searchQuery: String = ""
    @State private var showingClearConfirm: Bool = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private var availableAppFilters: [String] {
        var seen = Set<String>()
        var names: [String] = []
        // Always put Global Variables first if present in logs
        if viewModel.config.operationLogs.contains(where: { $0.appName == EnvLauncherConfig.globalAppLogName }) {
            seen.insert(EnvLauncherConfig.globalAppLogName)
            names.append(EnvLauncherConfig.globalAppLogName)
        }
        // Add configured profiles
        for p in viewModel.config.profiles where !seen.contains(p.name) {
            seen.insert(p.name)
            names.append(p.name)
        }
        // Add any historical app names still referenced in logs
        for log in viewModel.config.operationLogs where !seen.contains(log.appName) {
            seen.insert(log.appName)
            names.append(log.appName)
        }
        return names
    }

    private var filteredLogs: [OperationLogEntry] {
        viewModel.config.filteredOperationLogs(
            appName: selectedAppFilter.isEmpty ? nil : selectedAppFilter,
            query: searchQuery
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("操作记录")
                        .font(.headline)
                    Text("共 \(viewModel.config.operationLogs.count) 条（最多保留 \(EnvLauncherConfig.maxOperationLogCount) 条）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if !viewModel.config.operationLogs.isEmpty {
                    Button(role: .destructive) {
                        showingClearConfirm = true
                    } label: {
                        Label("清空记录", systemImage: "trash")
                    }
                    .controlSize(.small)
                }

                Button("关闭") {
                    viewModel.showingOperationLogs = false
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            // Filter Bar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text("按软件筛选")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Picker("", selection: $selectedAppFilter) {
                        Text("全部软件").tag("")
                        ForEach(availableAppFilters, id: \.self) { appName in
                            Text(appName).tag(appName)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                        .font(.caption)
                    TextField("搜索变量名或操作内容…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(6)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)

            Divider()

            // Log List
            if filteredLogs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(viewModel.config.operationLogs.isEmpty ? "暂无操作记录" : "没有符合筛选条件的记录")
                        .font(.callout.weight(.medium))
                        .foregroundColor(.secondary)
                    Text("添加/删除环境变量、批量导入、隔离启动或调整程序坞图标时会自动记录。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let logs = filteredLogs
                    let lastID = logs.last?.id
                    LazyVStack(spacing: 0) {
                        ForEach(logs) { entry in
                            OperationLogRow(
                                entry: entry,
                                formattedTime: Self.dateFormatter.string(from: entry.timestamp),
                                onSelectApp: {
                                    selectedAppFilter = entry.appName
                                }
                            )
                            if entry.id != lastID {
                                Divider()
                                    .padding(.horizontal, 16)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .frame(width: 660, height: 520)
        .confirmationDialog(
            "确定要清空全部操作记录吗？",
            isPresented: $showingClearConfirm
        ) {
            Button("清空全部记录", role: .destructive) {
                viewModel.clearOperationLogs()
                selectedAppFilter = ""
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清空操作历史，不会影响已配置的应用和环境变量。")
        }
    }
}

private struct OperationLogRow: View {
    let entry: OperationLogEntry
    let formattedTime: String
    let onSelectApp: () -> Void

    @State private var isAppHovered: Bool = false

    private var badgeColor: Color {
        switch entry.action {
        case .launchApp:
            return .green
        case .addApp, .addVariable, .batchImport:
            return .blue
        case .updateVariable:
            return .teal
        case .removeApp, .removeVariable:
            return .red
        case .toggleGlobalVar:
            return .purple
        case .generateWrapper, .dockAction:
            return .orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(entry.action.displayName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(0.14))
                    .foregroundColor(badgeColor)
                    .cornerRadius(4)

                Button(action: onSelectApp) {
                    Text(entry.appName)
                        .font(.callout.weight(.semibold))
                        .foregroundColor(isAppHovered ? .accentColor : .primary)
                        .underline(isAppHovered)
                }
                .buttonStyle(.plain)
                .onHover { isAppHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isAppHovered)
                .help("点击仅查看「\(entry.appName)」的操作记录")

                Spacer()
            }

            Text(entry.summary)
                .font(.callout)
                .foregroundColor(.primary)

            HStack(alignment: .bottom, spacing: 8) {
                if !entry.variableKeys.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(entry.variableKeys.prefix(6), id: \.self) { key in
                            Text(key)
                                .font(.system(.caption2, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12))
                                .foregroundColor(.secondary)
                                .cornerRadius(4)
                        }
                        if entry.variableKeys.count > 6 {
                            Text("+\(entry.variableKeys.count - 6)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                Text(formattedTime)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }
}
