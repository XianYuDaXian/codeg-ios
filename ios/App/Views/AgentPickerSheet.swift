import SwiftUI

/// Shown before every new chat so the user picks the agent explicitly.
struct AgentPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let folderId: Int?
    let onPick: (String) -> Void

    private var agents: [AcpAgentInfo] {
        let enabled = model.agents.filter { $0.enabled && $0.available }
            .sorted { $0.sortOrder < $1.sortOrder }
        if !enabled.isEmpty { return enabled }
        return model.agents.filter(\.enabled).sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(agents) { agent in
                        Button {
                            onPick(agent.agentType)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.name.isEmpty ? agent.agentType : agent.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text(agent.description ?? agent.agentType)
                                    .font(CodegTheme.caption)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(palette.border, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(CodegButtonStyle())
                        .disabled(!agent.available)
                        .opacity(agent.available ? 1 : 0.45)
                    }
                }
                .padding(14)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("选择智能体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
