import SwiftUI

struct BatchImportSheet: View {
    @ObservedObject var viewModel: MainViewModel

    private var titleText: String {
        switch viewModel.batchImportTarget {
        case .selectedProfile:
            return "批量粘贴环境变量（当前应用）"
        case .globalVariables:
            return "批量粘贴到全局环境变量池"
        }
    }

    private var parsedCount: Int {
        EnvBatchParser.parse(viewModel.batchImportText).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(titleText)
                .font(.headline)
            Text("每行一条 KEY=VALUE（自动支持 export 前缀、引号与 # 注释行）：")
                .font(.caption)
                .foregroundColor(.secondary)

            TextEditor(text: $viewModel.batchImportText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 180)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )

            HStack {
                if parsedCount > 0 {
                    Text("已识别 \(parsedCount) 条有效变量")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
                Spacer()
                Button("取消") {
                    viewModel.showingBatchImport = false
                }
                .keyboardShortcut(.cancelAction)
                Button("导入") {
                    viewModel.importBatchVariablesFromText()
                }
                .buttonStyle(.borderedProminent)
                .disabled(parsedCount == 0)
            }
        }
        .padding(20)
        .frame(width: 480, height: 320)
    }
}
