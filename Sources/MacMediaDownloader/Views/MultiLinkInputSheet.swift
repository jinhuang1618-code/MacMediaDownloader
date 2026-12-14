import SwiftUI

struct MultiLinkInputSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DownloaderViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("填写链接地址，多条链接以空格或回车分隔")
                .font(.headline)

            HStack(alignment: .top, spacing: 10) {
                Text("链接地址：")
                    .font(.subheadline)
                    .padding(.top, 6)

                TextEditor(text: $viewModel.multiLinkText)
                    .font(.system(.body))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 110, maxHeight: 180)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            }

            HStack {
                Button("粘贴剪贴板") {
                    if let text = NSPasteboard.general.string(forType: .string) {
                        if viewModel.multiLinkText.isEmpty {
                            viewModel.multiLinkText = text
                        } else {
                            viewModel.multiLinkText.append("\n\(text)")
                        }
                    }
                }

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.escape, modifiers: [])

                Button("打开") {
                    viewModel.submitMultiLinks()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.multiLinkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(.ultraThinMaterial)
    }
}
