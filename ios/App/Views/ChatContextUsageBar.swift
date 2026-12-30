import SwiftUI

struct ChatContextUsageBar: View {
    @Environment(\.codegPalette) private var palette
    @State private var showingDetails = false
    @ObservedObject var store: ChatContextUsageStore

    private var usage: ChatContextUsage { store.value }

    var body: some View {
        if usage.percent != nil || usage.total != nil {
            Button { showingDetails = true } label: {
                HStack(spacing: 10) {
                    if let percent = usage.percent {
                        Text("上下文")
                        ProgressView(value: percent, total: 100)
                            .progressViewStyle(.linear)
                            .tint(palette.accent)
                        Text(percentText(percent))
                    } else if let total = usage.total {
                        Text("会话 Token 用量")
                        Spacer()
                        Text(total.formatted())
                    }
                    Image(systemName: "chevron.up")
                        .font(.caption2.weight(.semibold))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.textSecondary)
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel(usage.percent != nil ? "上下文使用率" : "会话 Token 用量")
            .accessibilityValue(usage.percent.map(percentText) ?? usage.total?.formatted() ?? "")
            .accessibilityHint("查看用量详情")
            .sheet(isPresented: $showingDetails) {
                details
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var details: some View {
        NavigationStack {
            List {
                if let percent = usage.percent {
                    Section {
                        LabeledContent("上下文使用率", value: percentText(percent))
                        ProgressView(value: percent, total: 100)
                            .tint(palette.accent)
                            .accessibilityHidden(true)
                        if let used = usage.used, let capacity = usage.capacity {
                            LabeledContent("上下文长度", value: "\(used.formatted()) / \(capacity.formatted())")
                        }
                    }
                }
                if let total = usage.total {
                    Section("会话 Token 用量") {
                        if let counts = usage.breakdown {
                            LabeledContent("输入", value: counts.inputTokens.formatted())
                            LabeledContent("输出", value: counts.outputTokens.formatted())
                            LabeledContent("缓存读取", value: counts.cacheReadInputTokens.formatted())
                            LabeledContent("缓存写入", value: counts.cacheCreationInputTokens.formatted())
                        }
                        LabeledContent("合计", value: total.formatted()).fontWeight(.semibold)
                        if let cache = usage.cachePercent {
                            LabeledContent("缓存命中率", value: percentText(cache))
                        }
                    }
                }
            }
            .monospacedDigit()
            .navigationTitle("用量详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingDetails = false }
                }
            }
        }
    }

    private func percentText(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }
}
