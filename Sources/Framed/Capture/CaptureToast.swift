import AppKit
import SwiftUI

/// Confirms a capture that went straight to the clipboard: its picture, framed, in the corner of the
/// screen for a few seconds. Click it to annotate after all, or drag it into another app.
@MainActor
final class CaptureToast {
    static let shared = CaptureToast()
    private static let visibleTime: Duration = .seconds(4)

    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(_ image: CGImage, url: URL, on screen: NSScreen) {
        close()
        let view = CaptureToastView(image: image, url: url,
                                    onOpen: { [weak self] in
                                        self?.close()
                                        CaptureCoordinator.shared.openFile(url)
                                    },
                                    onHover: { [weak self] hovering in
                                        // Stays for as long as the mouse is on it.
                                        if hovering { self?.dismissal?.cancel() } else { self?.scheduleDismissal() }
                                    })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let visible = screen.visibleFrame
        let panel = NSPanel(contentRect: CGRect(x: visible.maxX - size.width, y: visible.minY, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // the frame draws its own
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = .none // never part of the next capture
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
        self.panel = panel
        scheduleDismissal()
    }

    func close() {
        dismissal?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: Self.visibleTime)
            guard !Task.isCancelled, let self, let panel else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }
            try? await Task.sleep(for: .milliseconds(320))
            if !Task.isCancelled { close() } else { panel.alphaValue = 1 } // hovered while fading: keep it
        }
    }
}

struct CaptureToastView: View {
    let image: CGImage
    let url: URL
    var onOpen: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    @StateObject private var hover = HoverState()

    /// Fits the picture in 190 × 130 points, without letting very long or tall captures get too thin.
    private var size: CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let fit = min(190 / width, 130 / height)
        return CGSize(width: max(width * fit, 84), height: max(height * fit, 48))
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 7) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .overlay(Rectangle().strokeBorder(Color.ink.opacity(0.12)))
                Label(hover.isHovering ? "Click to annotate" : "Copied", systemImage: hover.isHovering ? "pencil" : "checkmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hover.isHovering ? Color.terracottaDeep : Color.ink)
                    .frame(minWidth: 118)
            }
            .padding(8)
            .framedPanel(cornerRadius: 5, frameWidth: 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover {
            hover.isHovering = $0
            onHover($0)
        }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .accessibilityLabel("Screenshot copied. Open it in the editor.")
        .padding(24) // room for the shadow
        .environment(\.colorScheme, .light)
    }
}
