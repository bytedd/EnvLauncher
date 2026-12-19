import AppKit
import SwiftUI

/// Shared column geometry for both per-app and global environment variable tables.
enum EnvTableLayout {
    static let keyColumnWidth: CGFloat = 175
    static let valueMinWidth: CGFloat = 180
    static let noteColumnWidth: CGFloat = 105
    static let trailingActionsWidth: CGFloat = 48
}

/// Shared KEY / VALUE / NOTE + Secret Toggle + Delete row body used by both
/// `EnvVariableRow` and `GlobalEnvVariableRow`, guaranteeing identical alignment,
/// validation borders, and macOS focus resignation.
struct EnvVariableFieldsRow<LeadingControl: View>: View {
    @Binding var key: String
    @Binding var value: String
    @Binding var note: String
    @Binding var isSecret: Bool
    let keyPlaceholder: String
    let keyHelp: String
    let deleteHelp: String
    let isKeyValid: Bool
    let isHighlighted: Bool
    let onChanged: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let leadingControl: () -> LeadingControl

    private var showInvalidKey: Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isKeyValid
    }

    var body: some View {
        HStack(spacing: 8) {
            leadingControl()

            TextField(keyPlaceholder, text: $key)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(width: EnvTableLayout.keyColumnWidth)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(showInvalidKey ? Color.red : Color.clear, lineWidth: 1)
                )
                .help(showInvalidKey ? "变量名仅支持字母、数字和下划线，且不能以数字开头" : keyHelp)
                .onChange(of: key) { _, _ in onChanged() }
                .onSubmit { NSApp.keyWindow?.makeFirstResponder(nil) }

            Group {
                if isSecret {
                    SecureField("变量值", text: $value)
                } else {
                    TextField("变量值", text: $value)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            .frame(minWidth: EnvTableLayout.valueMinWidth, maxWidth: .infinity)
            .onChange(of: value) { _, _ in onChanged() }
            .onSubmit { NSApp.keyWindow?.makeFirstResponder(nil) }

            TextField("可选备注", text: $note)
                .textFieldStyle(.roundedBorder)
                .frame(width: EnvTableLayout.noteColumnWidth)
                .onChange(of: note) { _, _ in onChanged() }
                .onSubmit { NSApp.keyWindow?.makeFirstResponder(nil) }

            Button {
                isSecret.toggle()
                onChanged()
            } label: {
                Image(systemName: isSecret ? "eye.slash" : "eye")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .frame(width: 20)
            .help(isSecret ? "显示明文" : "隐藏为密文")

            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .frame(width: 20)
            .help(deleteHelp)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor).opacity(isHighlighted ? 0.85 : 0.40))
        .cornerRadius(6)
    }
}

struct EnvVariableRow: View {
    @Binding var item: EnvVariableItem
    let onChanged: () -> Void
    let onDelete: () -> Void

    var body: some View {
        EnvVariableFieldsRow(
            key: $item.key,
            value: $item.value,
            note: $item.note,
            isSecret: $item.isSecret,
            keyPlaceholder: "例如 CODEX_FORCE_CLI",
            keyHelp: "环境变量名",
            deleteHelp: "删除此环境变量",
            isKeyValid: item.isKeyValid,
            isHighlighted: item.isEnabled,
            onChanged: onChanged,
            onDelete: onDelete
        ) {
            Toggle("", isOn: $item.isEnabled)
                .labelsHidden()
                .frame(width: 34)
                .onChange(of: item.isEnabled) { _, _ in onChanged() }
        }
    }
}
