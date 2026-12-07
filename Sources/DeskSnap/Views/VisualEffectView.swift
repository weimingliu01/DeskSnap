import AppKit
import SwiftUI

/// Native AppKit NSVisualEffectView wrapper providing authentic macOS behind-window frosted glass (vibrancy).
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState
    var isEmphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = isEmphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
        nsView.isEmphasized = isEmphasized
    }
}

/// Configures the hosting NSWindow for native transparent titlebar, frosted glass vibrancy,
/// and idle memory cleanup when the window closes.
struct WindowStyler: NSViewRepresentable {
    var onRegister: (NSWindow) -> Void
    var onWillClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onWillClose: onWillClose)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                configure(window: window, coordinator: context.coordinator)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onWillClose = onWillClose
        if let window = nsView.window, context.coordinator.attachedWindow !== window {
            DispatchQueue.main.async {
                configure(window: window, coordinator: context.coordinator)
            }
        }
    }

    @MainActor
    private func configure(window: NSWindow, coordinator: Coordinator) {
        guard coordinator.attachedWindow !== window else { return }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if window.isOpaque {
            window.isOpaque = false
        }
        if window.backgroundColor != .clear {
            window.backgroundColor = .clear
        }
        if !window.isMovableByWindowBackground {
            window.isMovableByWindowBackground = true
        }

        onRegister(window)
        coordinator.observeClose(of: window)
    }

    final class Coordinator: NSObject {
        weak var attachedWindow: NSWindow?
        var onWillClose: () -> Void
        private var observer: NSObjectProtocol?

        init(onWillClose: @escaping () -> Void) {
            self.onWillClose = onWillClose
        }

        func observeClose(of window: NSWindow) {
            guard attachedWindow !== window else { return }
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            attachedWindow = window
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.onWillClose()
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}
