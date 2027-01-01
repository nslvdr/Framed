import SwiftUI

/// Window that hosts the annotation editor for one capture ("Floating Dock" design).
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let editorDocument: EditorDocument
    var onClose: () -> Void = {}
    private let canvas: CanvasView

    /// `cascadeIndex` offsets the window so several open editors don't stack exactly.
    init(document: EditorDocument, cascadeIndex: Int = 0) {
        self.editorDocument = document
        canvas = CanvasView(document: document)

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty unified toolbar centers the traffic lights 26pt from the top, matching the 52pt title bar below.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary] // open where the user is, even over fullscreen apps
        window.minSize = CGSize(width: 720, height: 460)
        window.title = "Framed"
        super.init(window: window)

        canvas.onCommand = { [weak self] in self?.perform($0) }
        window.contentView = NSHostingView(rootView: EditorView(document: document, canvas: canvas) { [weak self] in self?.perform($0) })
        window.delegate = self
        window.setFrame(Self.initialFrame(cascadeIndex: cascadeIndex), display: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func present() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
    }

    func perform(_ command: EditorCommand) {
        switch command {
        case .undo: return canvas.undo()
        case .redo: return canvas.redo()
        default: break
        }
        canvas.endTextEditing()
        editorDocument.finishCrop() // export what's on screen, including pending crop adjustments
        switch command {
        case .copy:
            // Never close on a failed copy: the annotations would be gone with nothing on the clipboard.
            guard let image = editorDocument.render(), let url = Exporter.copy(image, scale: editorDocument.scale) else {
                report(CocoaError(.fileWriteUnknown))
                return
            }
            EditableCopy.keep(editorDocument, for: url)
            MenuBarController.shared.flashConfirmation()
        case .save:
            guard let image = editorDocument.render() else { return report(CocoaError(.fileWriteUnknown)) }
            do {
                EditableCopy.keep(editorDocument, for: try Exporter.save(image, scale: editorDocument.scale))
                MenuBarController.shared.flashConfirmation()
            } catch {
                report(error)
                return
            }
        case .pin:
            guard let image = editorDocument.render() else { return }
            // The pin holds on to the document, so editing it again picks up where this left off.
            PinnedCapture.pin(image, scale: editorDocument.scale, on: window?.screen) { [editorDocument] in
                CaptureCoordinator.shared.openEditor(editorDocument)
            }
        case .copyText:
            guard let image = editorDocument.render(framed: false), let screen = window?.screen ?? NSScreen.main else { return }
            Task {
                do {
                    CaptureToast.shared.show(text: try await CaptureCoordinator.copyText(in: image), on: screen)
                } catch {
                    report(error)
                }
            }
            return
        case .close:
            window?.performClose(nil) // goes through windowShouldClose's confirmation
            return
        case .undo, .redo:
            return
        }
        close()
    }

    private func report(_ error: Error) {
        if let window { NSAlert(error: error).beginSheetModal(for: window) }
    }

    /// Asks before throwing away annotations (Esc, ⌘W or the close button).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editorDocument.canUndo, sender.attachedSheet == nil else { return sender.attachedSheet == nil }
        let alert = NSAlert()
        alert.messageText = "Discard this screenshot?"
        alert.informativeText = "Your annotations will be lost."
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    /// 75% of the visible area of the screen under the cursor, centered on it, nudged per cascade step.
    private static func initialFrame(cascadeIndex: Int) -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let step = CGFloat(cascadeIndex % 6) * 28
        return visible.insetBy(dx: visible.width * 0.125, dy: visible.height * 0.125).integral.offsetBy(dx: step, dy: -step)
    }
}

// MARK: - Editor chrome

private struct EditorView: View {
    @Bindable var document: EditorDocument
    let canvas: CanvasView
    let perform: (EditorCommand) -> Void

    var body: some View {
        CanvasHost(canvas: canvas)
            .background(CanvasBackground())
            .overlay(alignment: .top) { titleBar }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if document.isOptionsVisible {
                        OptionsPopover(document: document)
                            .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
                    } else if document.showsBackdrop {
                        BackdropPopover(document: document)
                            .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
                    }
                    Dock(document: document, perform: perform)
                }
                .padding(.bottom, 18)
                .animation(.snappy(duration: 0.2), value: document.isOptionsVisible)
                .animation(.snappy(duration: 0.2), value: document.showsBackdrop)
            }
            .overlay {
                if document.showsShortcuts {
                    ZStack {
                        Color.inkDeep.opacity(0.55).contentShape(Rectangle()).onTapGesture { document.showsShortcuts = false }
                        ShortcutSheet().transition(.scale(scale: 0.96).combined(with: .opacity))
                    }
                    .transition(.opacity)
                }
            }
            .animation(.snappy(duration: 0.2), value: document.showsShortcuts)
            .ignoresSafeArea()
            .environment(\.colorScheme, .dark)
    }

    private var titleBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "photo").font(.system(size: 12)).foregroundStyle(Color.sun)
                Text("Screenshot").foregroundStyle(.secondary)
                Text(pixelSize).foregroundStyle(.tertiary).monospacedDigit()
                if let zoom = document.zoomPercent { Text("\(zoom)%").foregroundStyle(.tertiary).monospacedDigit() }
            }
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1)
            .contentShape(Rectangle())
            // Like a document window's title icon: drags the finished picture out, leaving the editor open.
            .onDrag {
                canvas.endTextEditing()
                guard let image = document.render(), let url = Exporter.temporaryFile(image, scale: document.scale) else { return NSItemProvider() }
                return NSItemProvider(contentsOf: url) ?? NSItemProvider()
            }
            .help("Drag into another app")
            .padding(.leading, 90) // clear of the window buttons

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                TitleBarButton(symbol: "keyboard", help: "Shortcuts  ?") { document.showsShortcuts.toggle() }
                TitleBarButton(symbol: "text.viewfinder", help: "Copy Text  ⇧⌘C") { perform(.copyText) }
                TitleBarButton(symbol: "pin", help: "Pin to Screen  ⌘P") { perform(.pin) }
                Button { perform(.copy) } label: { Label("Copy", systemImage: "doc.on.doc").shortcutHint("⌘C") }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help("Copy to clipboard and close (⌘C)")
                Button { perform(.save) } label: { Label("Save", systemImage: "arrow.down.to.line").shortcutHint("⌘S") }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .help("Save to Pictures/Framed and close (⌘S)")
            }
            .fixedSize()
            .padding(.trailing, 14)
            .focusable(false)
        }
        .frame(height: 52)
    }

    private var pixelSize: String {
        let crop = document.tool == .crop ? document.visibleCrop : document.outerRect
        return "\(Int((crop.width * document.scale).rounded())) × \(Int((crop.height * document.scale).rounded()))"
    }
}

/// Ink radial gradient (the icon's wall) with a subtle dot grid behind the image.
private struct CanvasBackground: View {
    var body: some View {
        ZStack {
            RadialGradient(colors: [.ink, .inkDeep], center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: 900)
            DotGrid()
        }
    }
}

private struct Dock: View {
    @Bindable var document: EditorDocument
    let perform: (EditorCommand) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases) { tool in
                DockButton(symbol: document.symbol(for: tool), isOn: document.tool == tool, help: "\(tool.title)  \(String(tool.key).uppercased())") {
                    if document.tool == tool {
                        document.showsOptions.toggle()
                    } else {
                        document.tool = tool
                        document.showsOptions = true
                    }
                }
            }

            DockSeparator()

            Button { document.showsOptions.toggle() } label: {
                Circle()
                    .fill(Color(nsColor: document.color))
                    .frame(width: 20, height: 20)
                    .padding(2.5)
                    .overlay(Circle().strokeBorder(Color.ink, lineWidth: 1.5))
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!document.hasStyleOptions)
            .opacity(document.hasStyleOptions ? 1 : 0.35)
            .accessibilityLabel("Color and size")
            .help("Color & size")

            DockButton(symbol: "photo.artframe", isOn: document.state.backdrop != nil, help: "Frame  F") { document.toggleBackdropOptions() }

            DockSeparator()

            DockButton(symbol: "arrow.uturn.backward", help: "Undo  ⌘Z") { perform(.undo) }
                .disabled(!document.canUndo)
            DockButton(symbol: "arrow.uturn.forward", help: "Redo  ⇧⌘Z") { perform(.redo) }
                .disabled(!document.canRedo)
        }
        .padding(6)
        .framedPanel(cornerRadius: 14)
        .focusable(false)
    }
}

/// Color and size choices for the active tool (or the selected annotation).
private struct OptionsPopover: View {
    @Bindable var document: EditorDocument

    var body: some View {
        HStack(spacing: 14) {
            if !document.variantOptions.isEmpty { variantChoices }
            if document.hasStyleOptions {
                if !document.variantOptions.isEmpty { PopoverSeparator() }
                styleOptions
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .framedPanel(cornerRadius: 12)
        .focusable(false)
    }

    private var variantChoices: some View {
        HStack(spacing: 4) {
            ForEach(document.variantOptions) { variant in
                Button { document.setVariant(variant) } label: {
                    Group {
                        // Named where the difference matters: only Cover makes what's under it unrecoverable.
                        if variant.tool == .pixelate {
                            Label(variant.title, systemImage: variant.symbol).padding(.horizontal, 9)
                        } else {
                            Image(systemName: variant.symbol).frame(width: 30)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .frame(height: 26)
                    .background { if document.variant == variant { ChoiceTile() } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help([.cover: "Solid block: nothing underneath can be recovered", .spotlight: "Spotlight: dims everything around it"][variant] ?? variant.title)
                .accessibilityLabel(variant.title)
                .accessibilityAddTraits(document.variant == variant ? .isSelected : [])
            }
        }
    }

    private var styleOptions: some View {
        HStack(spacing: 14) {
            HStack(spacing: 7) {
                ForEach(Array(zip(Annotation.palette, Annotation.paletteNames)), id: \.1) { color, name in
                    let isOn = document.color == color
                    Button { document.setColor(color) } label: {
                        Circle()
                            .fill(Color(nsColor: color))
                            .overlay(Circle().strokeBorder(Color.ink.opacity(0.2), lineWidth: 0.5))
                            .frame(width: 18, height: 18)
                            .padding(2.5)
                            .overlay(Circle().strokeBorder(Color.ink.opacity(isOn ? 1 : 0), lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }

            PopoverSeparator()

            HStack(spacing: 4) {
                ForEach(StrokeSize.allCases) { size in
                    Button { document.setSize(size) } label: {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.ink)
                            .frame(width: 14, height: [2, 4, 7][size.rawValue])
                            .frame(width: 30, height: 26)
                            .background { if document.size == size { ChoiceTile() } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(size.title)
                    .accessibilityLabel(size.title)
                    .accessibilityAddTraits(document.size == size ? .isSelected : [])
                }
            }
        }
    }
}

/// The wall behind the picture, the room around it, and whether it hangs in a frame.
private struct BackdropPopover: View {
    @Bindable var document: EditorDocument
    private var backdrop: Backdrop { document.state.backdrop ?? .preferred }
    private var isOn: Bool { document.state.backdrop != nil }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 7) {
                Button { document.setBackdrop(nil) } label: {
                    Image(systemName: "circle.slash")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.ink.opacity(0.7))
                        .frame(width: 18, height: 18)
                        .padding(2.5)
                        .overlay(Circle().strokeBorder(Color.ink.opacity(isOn ? 0 : 1), lineWidth: 1.5))
                        .contentShape(Circle())
                }
                .help("No background")
                .accessibilityLabel("No background")

                ForEach(Backdrop.Wall.allCases) { wall in
                    let isChosen = isOn && backdrop.wall == wall
                    Button { change { $0.wall = wall } } label: {
                        Circle()
                            .fill(LinearGradient(colors: [Color(nsColor: wall.colors.lit), Color(nsColor: wall.colors.edge)], startPoint: .top, endPoint: .bottom))
                            .overlay(Circle().strokeBorder(Color.ink.opacity(0.2), lineWidth: 0.5))
                            .frame(width: 18, height: 18)
                            .padding(2.5)
                            .overlay(Circle().strokeBorder(Color.ink.opacity(isChosen ? 1 : 0), lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .help(wall.title)
                    .accessibilityLabel(wall.title)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }

            PopoverSeparator()

            HStack(spacing: 4) {
                ForEach(Backdrop.Room.allCases) { room in
                    Button { change { $0.room = room } } label: {
                        // A picture with more or less wall around it.
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.ink)
                            .frame(width: [14, 11, 7][room.rawValue], height: [9, 7, 4][room.rawValue])
                            .frame(width: 19, height: 14)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.ink.opacity(0.55), lineWidth: 1))
                            .frame(width: 30, height: 26)
                            .background { if isOn, backdrop.room == room { ChoiceTile() } }
                            .contentShape(Rectangle())
                    }
                    .help("\(room.title) margin")
                    .accessibilityLabel("\(room.title) margin")
                }
            }

            PopoverSeparator()

            Button { change { $0.isHung.toggle() } } label: {
                Image(systemName: "photo.artframe")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .frame(width: 32, height: 26)
                    .background { if isOn, backdrop.isHung { ChoiceTile() } }
                    .contentShape(Rectangle())
            }
            .help("Picture frame")
            .accessibilityLabel("Picture frame")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .framedPanel(cornerRadius: 12)
        .focusable(false)
    }

    private func change(_ edit: (inout Backdrop) -> Void) {
        var changed = backdrop
        edit(&changed)
        document.setBackdrop(changed)
    }
}

private struct PopoverSeparator: View {
    var body: some View {
        Rectangle().fill(Color.ink.opacity(0.14)).frame(width: 1, height: 20)
    }
}

/// Marks the chosen option in a popover.
private struct ChoiceTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 7).fill(Color.sand)
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.clay))
    }
}

// MARK: - Components

private struct DockButton: View {
    let symbol: String
    var isOn = false
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    // A StateObject rather than @State: the Command Line Tools ship without SwiftUI's macro plugin.
    @StateObject private var hover = HoverState()
    private var isHovering: Bool { hover.isHovering }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isOn ? Color.cream : Color.ink.opacity(isEnabled ? 1 : 0.3))
                .frame(width: 38, height: 38)
                .background {
                    let tile = RoundedRectangle(cornerRadius: 9, style: .continuous)
                    if isOn {
                        tile.fill(Color.terracotta)
                            .background(tile.fill(Color.terracottaDeep).offset(y: 2)) // raised, pressable edge
                    } else {
                        tile.fill(Color.ink.opacity(isHovering && isEnabled ? 0.07 : 0))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityLabel(help.components(separatedBy: "  ")[0])
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A quiet icon next to Copy and Save.
private struct TitleBarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.cream.opacity(hover.isHovering ? 1 : 0.7))
                .frame(width: 30, height: 30)
                .background(Color.cream.opacity(hover.isHovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityLabel(help.components(separatedBy: "  ")[0])
    }
}

private struct DockSeparator: View {
    var body: some View {
        Rectangle().fill(Color.ink.opacity(0.14)).frame(width: 1, height: 22).padding(.horizontal, 5)
    }
}

/// Title bar buttons: prominent is a framed terracotta button with a raised edge, the other a quiet cream outline.
/// Both are 30pt tall overall; the prominent raised edge sits inside that height rather than below it.
private struct PillButtonStyle: ButtonStyle {
    let prominent: Bool
    private let height: CGFloat = 30
    private let edge: CGFloat = 2

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(prominent ? Color.white : Color.cream)
            .padding(.horizontal, 12)
            .frame(height: prominent ? height - edge : height)
            .background {
                if prominent {
                    shape.fill(Color.terracotta).overlay(shape.strokeBorder(Color.terracottaDeep))
                } else {
                    shape.fill(Color.cream.opacity(0.08))
                        .overlay(shape.strokeBorder(Color.cream.opacity(0.16)))
                }
            }
            .padding(.bottom, prominent ? edge : 0)
            .background { if prominent { shape.fill(Color.terracottaDeep) } }
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private extension Label where Title == Text, Icon == Image {
    /// Appends a dimmed keyboard shortcut after the title.
    func shortcutHint(_ hint: String) -> some View {
        HStack(spacing: 5) {
            self
            Text(hint).font(.system(size: 11, weight: .medium)).opacity(0.55)
        }
    }
}

private struct CanvasHost: NSViewRepresentable {
    let canvas: CanvasView
    func makeNSView(context: Context) -> CanvasView { canvas }
    func updateNSView(_ nsView: CanvasView, context: Context) {}
}
