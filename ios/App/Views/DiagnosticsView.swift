import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @ObservedObject private var log = ClientLog.shared
    @ObservedObject private var lab = IslandLab.shared
    @State private var folderID: Int?
    @State private var preview = ""
    @State private var export: ShareURLItem?
    @State private var confirmClear = false
    @State private var issue: String?

    private var workspace: FolderDetail? { model.folders.first { $0.id == folderID } }

    var body: some View {
        List {
            Section {
                Toggle("记录本机操作", isOn: Binding(get: { log.collecting }, set: { log.setEnabled($0) }))
                    .disabled(log.testing)
                Button { Task { await share() } } label: { Label("导出日志", systemImage: "square.and.arrow.up") }
                Button(role: .destructive) { confirmClear = true } label: { Label("清空日志", systemImage: "trash") }
                    .disabled(log.testing)
            } footer: {
                Text(log.testing ? "测试期间持续记录，停止后恢复原设置。" : "日志保存在本机，最多约 4 MB。导出前可查看记录。")
            }
            Section {
                if !model.liveActivityEnabled {
                    Text("灵动岛 / 实时活动总开关已关闭，请先在「设置中心 → 本机 iOS 客户端」开启后再运行实验室。")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                Picker("脚本来源", selection: $folderID) {
                    Text("内置演示").tag(Int?.none)
                    ForEach(model.folders) { folder in
                        Text(folder.alias ?? folder.name).tag(Optional(folder.id))
                    }
                }.disabled(lab.running || !model.liveActivityEnabled)
                if workspace != nil {
                    Text("ios/IslandLab/scenario.json").font(.caption.monospaced()).textSelection(.enabled)
                }
                LabeledContent("提交", value: lab.status)
                LabeledContent("系统回读", value: lab.readback.isEmpty ? "暂无" : lab.readback)
                if !lab.backgroundFrame.isEmpty {
                    LabeledContent("后台回读", value: lab.backgroundFrame)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(lab.backgroundFrame)
                        .accessibilityIdentifier("lab.backgroundFrame")
                }
                if !lab.widgetStatus.isEmpty { LabeledContent("扩展回执", value: lab.widgetStatus) }
                if let error = lab.issue { Text(error).font(.caption).foregroundStyle(palette.destructive) }
                if lab.running {
                    Button { lab.replay() } label: { Label("重播当前脚本", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { lab.stop() } label: { Label("停止测试", systemImage: "stop.fill") }
                } else {
                    Button { lab.start(model: model, folder: workspace) } label: {
                        Label(workspace == nil ? "运行演示" : "开始热加载", systemImage: "play.fill")
                    }.disabled(!model.liveActivityEnabled || (folderID != nil && workspace == nil))
                }
            } header: {
                Text("灵动岛实验室")
            }
            Section("最近记录") {
                if preview.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                else { Text(verbatim: preview).font(.caption2.monospaced()).textSelection(.enabled) }
            }
        }
        .tint(palette.accent)
        .navigationTitle("调试日志")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                let entries = await log.contents()
                preview = entries.split(separator: "\n").suffix(50).reversed().joined(separator: "\n")
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in lab.inspectActivity() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in lab.inspectActivity() }
        .alert("清空本机调试日志？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { Task { await log.clear(); preview = "" } }
        }
        .alert("导出日志失败", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(issue ?? "") }
        .sheet(item: $export) { item in
            ShareFileActivitySheet(url: item.url).onDisappear { try? FileManager.default.removeItem(at: item.url) }
        }
    }

    private func share() async {
        do {
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            let header = "Codeg \(build) · iOS \(UIDevice.current.systemVersion) · UTC\n"
            let file = URL.temporaryDirectory.appendingPathComponent("Codeg-\(build)-\(Int(Date().timeIntervalSince1970)).log")
            let text = await log.contents()
            try Data((header + text).utf8).write(to: file, options: [.atomic, .completeFileProtection])
            export = ShareURLItem(url: file)
        } catch { issue = error.localizedDescription }
    }
}
