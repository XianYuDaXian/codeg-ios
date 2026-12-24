import SwiftUI

private struct OverviewPreferencesKey: EnvironmentKey {
    static let defaultValue = OverviewPreferences()
}

extension EnvironmentValues {
    var overviewPreferences: OverviewPreferences {
        get { self[OverviewPreferencesKey.self] }
        set { self[OverviewPreferencesKey.self] = newValue }
    }
}

struct OverviewSettings: View {
    @Binding var settings: OverviewPreferences
    let rearrange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.codegPalette) private var palette
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("默认卡片大小  \(settings.cardPercent)%", value: $settings.cardPercent, in: 65...150, step: 5)
                    Button("按默认大小重排全部卡片") { confirm = true }
                } footer: {
                    Text("默认大小用于新卡片。已有卡片保留当前位置和尺寸。")
                }
                Section {
                    Stepper("正文字号  \(settings.fontSize) pt", value: $settings.fontSize, in: 11...19)
                    Stepper("每行最多  \(settings.characterLimit) 字", value: $settings.characterLimit, in: 8...80, step: 2)
                    Stepper("完成摘要  \(settings.summaryLines) 行", value: $settings.summaryLines, in: 1...8)
                } header: {
                    Text("卡片内容")
                } footer: {
                    Text("步骤与发言各占一行。超过字数上限或卡片宽度时渐隐，完整内容可在会话中查看。")
                }
                Section("画布") {
                    Stepper("手柄不透明度  \(settings.gripOpacity)%", value: $settings.gripOpacity, in: 15...90, step: 5)
                    Toggle("显示点阵背景", isOn: $settings.showGrid)
                }
                Button("恢复默认设置") { settings = OverviewPreferences() }
            }
            .navigationTitle("全览设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("重排将替换所有卡片的位置和尺寸", isPresented: $confirm, titleVisibility: .visible) {
                Button("确认重排") { rearrange(); dismiss() }
                Button("取消", role: .cancel) {}
            }
        }
        .tint(palette.accent)
        .preferredColorScheme(palette.appearance == .paper ? .light : .dark)
        .presentationDetents([.large])
    }
}
