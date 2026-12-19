import AppKit
import SwiftUI

struct GlobalVariablesView: View {
    @ObservedObject var viewModel: MainViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 48, height: 48)
                    Image(systemName: "globe")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("全局环境变量池")
                            .font(.title3.weight(.semibold))

                        BadgeChip(
                            text: "全局生效 \(viewModel.globalApplyToAllCount) 项 · 共 \(viewModel.validGlobalVariableCount) 项",
                            tint: .accentColor,
                            horizontalPadding: 7
                        )
                    }

                    Text("不写入 macOS 系统 launchctl：打开「全局生效」后对所有开启继承的软件生效。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            // Action Bar
            HStack(spacing: 10) {
                Button {
                    viewModel.addGlobalVariable()
                } label: {
                    Label("添加全局变量", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    viewModel.openBatchImport(for: .globalVariables)
                } label: {
                    Label("批量粘贴导入", systemImage: "text.badge.plus")
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundColor(.blue)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("优先级与同步规则")
                                    .font(.caption.weight(.semibold))
                                Text("同名 Key 优先级：软件专属变量 > 全局统一生效变量。修改变量值或开关后，所有关联软件及已生成的启动副本下次启动即自动生效。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        .padding(4)
                    }

                    if viewModel.config.globalVariables.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tray")
                                .font(.system(size: 30))
                                .foregroundColor(.secondary)
                            Text("暂未设置全局环境变量")
                                .font(.callout.weight(.medium))
                                .foregroundColor(.secondary)
                            Text("可预先添加常用代理（如 HTTP_PROXY）、调试开关或 Token，再一键赋予全部开启继承的软件。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 420)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        .cornerRadius(8)
                    } else {
                        LazyVStack(spacing: 6) {
                            HStack(spacing: 8) {
                                Text("全局生效").frame(width: 56, alignment: .center)
                                Text("变量名 (KEY)").frame(width: EnvTableLayout.keyColumnWidth, alignment: .leading)
                                Text("变量值 (VALUE)").frame(minWidth: EnvTableLayout.valueMinWidth, maxWidth: .infinity, alignment: .leading)
                                Text("备注").frame(width: EnvTableLayout.noteColumnWidth, alignment: .leading)
                                Spacer().frame(width: EnvTableLayout.trailingActionsWidth)
                            }
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)

                            ForEach($viewModel.config.globalVariables) { $item in
                                GlobalEnvVariableRow(
                                    item: $item,
                                    onChanged: { viewModel.saveCurrentChangesDebounced() },
                                    onDelete: { viewModel.removeGlobalVariable(id: item.id) }
                                )
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }
}

struct GlobalEnvVariableRow: View {
    @Binding var item: GlobalEnvVariableItem
    let onChanged: () -> Void
    let onDelete: () -> Void

    var body: some View {
        EnvVariableFieldsRow(
            key: $item.key,
            value: $item.value,
            note: $item.note,
            isSecret: $item.isSecret,
            keyPlaceholder: "例如 HTTP_PROXY",
            keyHelp: "全局环境变量名",
            deleteHelp: "删除此全局变量",
            isKeyValid: item.isKeyValid,
            isHighlighted: item.applyToAll,
            onChanged: onChanged,
            onDelete: onDelete
        ) {
            Toggle("", isOn: $item.applyToAll)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .frame(width: 56)
                .help(item.applyToAll ? "已对所有开启继承的软件全局生效" : "关闭全局统一生效")
                .onChange(of: item.applyToAll) { _, _ in onChanged() }
        }
    }
}
