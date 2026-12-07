import AppKit
import Carbon.HIToolbox
import DeskSnapCore
import SwiftUI

/// Native macOS interactive global shortcut recorder pill.
/// Installs a local keyDown monitor strictly while recording and removes it immediately afterwards.
struct HotkeyRecorderView: View {
    @Binding var shortcut: GlobalHotkeyShortcut
    let isEnabled: Bool
    var onRecordingStateChanged: (Bool) -> Void
    var onShortcutChanged: (GlobalHotkeyShortcut) -> Void

    @State private var isRecording = false
    @State private var feedbackMessage: String?
    @State private var eventMonitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isRecording {
                    stopRecording(cancel: true)
                } else {
                    startRecording()
                }
            } label: {
                HStack(spacing: 6) {
                    if isRecording {
                        Circle()
                            .fill(.red)
                            .frame(width: 7, height: 7)
                        Text("请按下新快捷键… (Esc 取消)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    } else {
                        Image(systemName: "keyboard")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(shortcut.displayString)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(isEnabled ? .primary : .secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.065))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isRecording ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isRecording ? 1.3 : 0.8)
                )
            }
            .buttonStyle(.plain)
            .help("点击后直接按下新的快捷键组合（需包含 ⌘ / ⌥ / ⌃ 或 F1–F12）")

            if shortcut != .defaultShortcut && !isRecording {
                Button("恢复默认") {
                    shortcut = .defaultShortcut
                    feedbackMessage = nil
                    onShortcutChanged(.defaultShortcut)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            if let msg = feedbackMessage {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        }
        .onDisappear {
            if isRecording {
                stopRecording(cancel: true)
            }
        }
    }

    private func startRecording() {
        feedbackMessage = nil
        isRecording = true
        onRecordingStateChanged(true)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Esc without modifiers cancels recording
            if event.keyCode == UInt16(kVK_Escape) && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                stopRecording(cancel: true)
                return nil
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= GlobalHotkeyShortcut.cmdMask }
            if flags.contains(.shift) { carbonMods |= GlobalHotkeyShortcut.shiftMask }
            if flags.contains(.option) { carbonMods |= GlobalHotkeyShortcut.optionMask }
            if flags.contains(.control) { carbonMods |= GlobalHotkeyShortcut.controlMask }

            let candidate = GlobalHotkeyShortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            guard candidate.isValid else {
                feedbackMessage = "请组合 ⌘ / ⌥ / ⌃ 键或使用 F1–F12"
                return nil
            }

            shortcut = candidate
            stopRecording(cancel: false)
            onShortcutChanged(candidate)
            return nil
        }
    }

    private func stopRecording(cancel: Bool) {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        isRecording = false
        if cancel {
            feedbackMessage = nil
        }
        onRecordingStateChanged(false)
    }
}
