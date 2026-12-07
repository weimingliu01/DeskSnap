import DeskSnapCore
import SwiftUI

struct QuitConflictSheetView: View {
    let confirmation: PendingQuitConfirmation

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    @State private var choices: [String: QuitConflictAction] = [:]
    @State private var rememberChoices = false

    private var quitAppCount: Int {
        confirmation.conflicts.filter { choice(for: $0) == .forceQuitApp }.count
    }

    private var closeOnlyCount: Int {
        confirmation.conflicts.count - quitAppCount
    }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .sheet, blendingMode: .behindWindow)

            VStack(spacing: 0) {
                // Header
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.orange.opacity(0.16))
                            .frame(width: 42, height: 42)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(.orange)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("检测到工作区之外的打开窗口")
                            .font(.system(size: 16, weight: .bold))
                        Text("退出「\(confirmation.workspaceName)」时，以下 \(confirmation.conflicts.count) 个软件还有其它窗口不在本工作区内。请为每个软件选择处理方式：")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 15)

                Divider().opacity(0.6)

                // Batch action bar when multiple apps conflict
                if confirmation.conflicts.count > 1 {
                    HStack(spacing: 8) {
                        Text("共 \(confirmation.conflicts.count) 个冲突软件：\(closeOnlyCount) 个仅关窗口 · \(quitAppCount) 个直接退出")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("全部只关对应窗口") {
                            for c in confirmation.conflicts {
                                choices[c.id] = .closeWorkspaceWindowsOnly
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5))

                        Button("全部无视其它直接退出") {
                            for c in confirmation.conflicts {
                                choices[c.id] = .forceQuitApp
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.025))
                    Divider().opacity(0.55)
                }

                // Multi-app conflict table
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(confirmation.conflicts.enumerated()), id: \.element.id) { idx, conflict in
                            HStack(spacing: 12) {
                                AppIconView(bundleID: conflict.bundleID, fallbackSymbol: "app.fill", size: 28)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(conflict.appName)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text("另有 \(conflict.unrelatedCount) \(conflict.unitName)")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.orange.opacity(0.14))
                                            .clipShape(Capsule())
                                    }

                                    Text(conflict.summaryDescription)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }

                                Spacer(minLength: 10)

                                Picker("", selection: binding(for: conflict)) {
                                    Text("只关对应窗口").tag(QuitConflictAction.closeWorkspaceWindowsOnly)
                                    Text("直接退出软件").tag(QuitConflictAction.forceQuitApp)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 210)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)

                            if idx < confirmation.conflicts.count - 1 {
                                Divider().opacity(0.55).padding(.leading, 54)
                            }
                        }
                    }
                    .background(.ultraThinMaterial)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.primary.opacity(0.09), lineWidth: 0.8)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .padding(18)
                }

                Divider().opacity(0.6)

                // Remember preference + footer actions
                VStack(alignment: .leading, spacing: 11) {
                    Toggle(isOn: $rememberChoices) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("记住我当前针对以上软件的选择")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("勾选后，下次遇到这些软件存在工作区外窗口时将直接按本次选择执行；随时可在「设置 → 操作偏好」中修改或移除。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)

                    HStack {
                        Button("取消") {
                            appState.cancelPendingQuitConfirmation()
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)

                        Spacer()

                        Button {
                            var finalMap: [String: QuitConflictAction] = [:]
                            for c in confirmation.conflicts {
                                finalMap[c.id] = choice(for: c)
                            }
                            appState.resolvePendingQuitConfirmation(
                                userChoices: finalMap,
                                remember: rememberChoices
                            )
                            dismiss()
                        } label: {
                            Label("确认执行", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(quitAppCount > 0 ? .red : .accentColor)
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 13)
            }
        }
        .frame(width: 650, height: min(540, max(310, CGFloat(240 + confirmation.conflicts.count * 74))))
        .onAppear {
            let fallback = store.settings.defaultQuitConflictPolicy
            var initial: [String: QuitConflictAction] = [:]
            for c in confirmation.conflicts {
                initial[c.id] = fallback
            }
            choices = initial
        }
    }

    private func choice(for conflict: QuitAppConflict) -> QuitConflictAction {
        choices[conflict.id] ?? store.settings.defaultQuitConflictPolicy
    }

    private func binding(for conflict: QuitAppConflict) -> Binding<QuitConflictAction> {
        Binding(
            get: { choice(for: conflict) },
            set: { choices[conflict.id] = $0 }
        )
    }
}
