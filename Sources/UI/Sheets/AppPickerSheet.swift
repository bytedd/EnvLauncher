import AppKit
import SwiftUI

struct AppPickerSheet: View {
    @ObservedObject var viewModel: MainViewModel
    @State private var query: String = ""

    private var filteredApps: [DiscoveredApp] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.installedApps }
        return viewModel.installedApps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.path.localizedCaseInsensitiveContains(q)
                || ($0.bundleIdentifier?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("选择已安装的 macOS 应用")
                    .font(.headline)
                Spacer()
                Button {
                    viewModel.refreshInstalledApps()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(viewModel.isScanningApps)
                .help("重新扫描应用程序目录")
                Button("浏览其他路径…") {
                    viewModel.showingAppPicker = false
                    viewModel.browseAndAddApp()
                }
                Button("关闭") {
                    viewModel.showingAppPicker = false
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding()

            TextField("搜索应用名称或 Bundle ID…", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
                .padding(.bottom, 10)

            Divider()

            if viewModel.isScanningApps && viewModel.installedApps.isEmpty {
                ProgressView("正在扫描应用程序目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredApps) { app in
                    Button {
                        viewModel.addProfile(for: app)
                        viewModel.showingAppPicker = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: viewModel.iconForApp(path: app.path))
                                .resizable()
                                .frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                    .font(.body.weight(.medium))
                                Text(app.path)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: 520, height: 460)
        .onAppear {
            viewModel.refreshInstalledAppsIfNeeded()
        }
    }
}
