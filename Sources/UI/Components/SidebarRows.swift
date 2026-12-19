import AppKit
import SwiftUI

struct ProfileRow: View {
    let profile: AppEnvProfile
    let effectiveCount: Int
    let icon: NSImage
    let wrapperExists: Bool
    let isRunning: Bool
    var isSelected: Bool = false

    @State private var isHovered: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(.body.weight(.medium))
                        .foregroundColor(isSelected ? .white : .primary)
                        .lineLimit(1)
                    if isRunning {
                        Circle()
                            .fill(isSelected ? Color.white : Color.green)
                            .frame(width: 6, height: 6)
                            .help("正在运行")
                    }
                }
                HStack(spacing: 6) {
                    Text("\(effectiveCount) 个变量")
                        .font(.caption2)
                        .foregroundColor(isSelected ? .white.opacity(0.85) : .secondary)
                    if wrapperExists {
                        Text("已建副本")
                            .font(.caption2)
                            .foregroundColor(isSelected ? .white.opacity(0.95) : .green)
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor
                        : (isHovered ? Color(nsColor: .controlBackgroundColor).opacity(0.85) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeInOut(duration: 0.14), value: isSelected)
        .onHover { isHovered = $0 }
    }
}

struct RunningAppRow: View {
    let app: DiscoveredApp
    let icon: NSImage
    let onAdd: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .font(.body)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text("运行中")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Button(action: onAdd) {
                Image(systemName: "plus.circle")
                    .foregroundColor(.accentColor)
                    .font(.callout)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("添加到已配置应用")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? Color(nsColor: .controlBackgroundColor).opacity(0.75) : Color.clear)
        )
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}
