import AppKit
import CoreImage.CIFilterBuiltins
import Observation

/// One screenshot being annotated: the base image, markup, crop, undo history, and the
/// editor's current tool/style/selection. Geometry is in image points (pixels / scale), top-left origin.
@MainActor
@Observable
final class EditorDocument {
    struct State: Codable {
        var annotations: [Annotation] = []
        var crop: CGRect
        /// The wall the picture is shown on, if any.
        var backdrop: Backdrop?
    }

    let image: CGImage
    let scale: CGFloat
    let imageBounds: CGRect
    /// Window captures come with see-through rounded corners.
    @ObservationIgnored let hasClearCorners: Bool
    /// Made on first use: on a large display it would noticeably delay the editor opening.
    @ObservationIgnored private(set) lazy var pixelated = Self.makePixelated(image, blockSize: 12 * scale)

    private(set) var state: State
    private var undoStack: [State] = []
    private var redoStack: [State] = []

    var tool: Tool = .arrow {
        didSet {
            guard tool != oldValue else { return }
            selectedID = nil
            if (tool == .highlighter) != (oldValue == .highlighter) { swap(&color, &otherColor) }
            showsOptions = false
            showsBackdrop = false
            if tool == .crop { toolBeforeCrop = oldValue }
            if oldValue == .crop, let pending = pendingCrop { // leaving crop applies its adjustments
                pendingCrop = nil
                setCrop(pending)
            }
        }
    }
    private(set) var color: NSColor = .systemRed
    /// The highlighter keeps its own color (a red marker makes text hard to read); this holds
    /// whichever of the two isn't in use.
    @ObservationIgnored private var otherColor: NSColor = .systemYellow
    private(set) var size: StrokeSize = .medium
    private var variants: [Tool: Variant] = [.arrow: .arrow, .rect: .rectangle, .text: .plain, .pixelate: .pixelate]
    private(set) var selectedID: UUID?
    /// Whether the card with all shortcuts is up.
    var showsShortcuts = false
    /// The canvas's zoom, shown in the title bar while zoomed in.
    var zoomPercent: Int?
    /// Whether the color/size popover above the dock is open.
    var showsOptions = false { didSet { if showsOptions { showsBackdrop = false } } }
    /// Whether the backdrop popover is open instead.
    var showsBackdrop = false { didSet { if showsBackdrop { showsOptions = false } } }

    /// Edge adjustments made in the current crop session; applied when leaving crop mode,
    /// dropped by `cancelCrop`.
    var pendingCrop: CGRect?
    private(set) var toolBeforeCrop: Tool = .arrow

    /// `state` restores an earlier edit of the same image.
    init(image: CGImage, scale: CGFloat, state: State? = nil) {
        self.image = image
        self.scale = scale
        imageBounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        self.state = state ?? State(crop: imageBounds)
        hasClearCorners = Self.isClear(image, at: .zero)
    }

    var selected: Annotation? { state.annotations.first { $0.id == selectedID } }

    /// Color and size apply to styled tools, or to a selected annotation.
    var hasStyleOptions: Bool { selected.map(\.kind.isStyled) ?? (tool.isStyled && variant != .spotlight) }

    /// The variant in effect: the selected annotation's, or what the tool draws next.
    var variant: Variant? { selected.map(\.kind.variant) ?? variants[tool] }

    /// What the Text tool writes.
    var textVariant: Variant { variants[.text] ?? .plain }

    /// The dock icon for `tool`: what it will draw.
    func symbol(for tool: Tool) -> String { variants[tool]?.symbol ?? tool.symbol }

    /// The choices to offer along with `variant`.
    var variantOptions: [Variant] { variant.map { current in Variant.allCases.filter { $0.tool == current.tool } } ?? [] }

    var isOptionsVisible: Bool { showsOptions && (hasStyleOptions || variant != nil) }

    /// The crop as currently shown, including pending crop-mode adjustments.
    var visibleCrop: CGRect { pendingCrop ?? state.crop }

    /// What ends up in the exported file, in image points: the crop plus the backdrop around it.
    var outerRect: CGRect { state.backdrop?.outerRect(around: state.crop, scale: scale) ?? state.crop }

    /// Whether the crop still has any of the see-through corners. Without, it's a picture like any other.
    var showsClearCorners: Bool {
        let crop = state.crop, all = imageBounds
        return hasClearCorners && (crop.minX == all.minX || crop.maxX == all.maxX) && (crop.minY == all.minY || crop.maxY == all.maxY)
    }

    /// Puts the picture on a backdrop (or takes it off), and remembers the look for the next capture.
    func setBackdrop(_ backdrop: Backdrop?) {
        guard backdrop != state.backdrop else { return }
        apply { $0.backdrop = backdrop }
        if let backdrop { Backdrop.preferred = backdrop }
    }

    /// The Frame button: the first click frames the picture as last time and offers the options.
    func toggleBackdropOptions() {
        if showsBackdrop {
            showsBackdrop = false
        } else {
            finishCrop()
            if state.backdrop == nil { setBackdrop(.preferred) }
            showsBackdrop = true
        }
    }

    /// Applies pending crop adjustments and returns to the previous tool.
    func finishCrop() {
        if tool == .crop { tool = toolBeforeCrop }
    }

    /// Leaves crop mode, discarding adjustments that weren't applied.
    func cancelCrop() {
        pendingCrop = nil
        finishCrop()
    }

    /// Whether anything sets the result apart from the plain image.
    var isEdited: Bool { !state.annotations.isEmpty || state.crop != imageBounds || state.backdrop != nil }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// One past the highest step number, so deleting a step never produces duplicates.
    var nextStepNumber: Int {
        state.annotations.reduce(0) { highest, annotation in
            if case .step(_, let number) = annotation.kind { max(highest, number) } else { highest }
        } + 1
    }

    func add(_ annotation: Annotation) {
        apply { $0.annotations.append(annotation) }
    }

    /// Topmost annotation under `p`.
    func annotation(at p: CGPoint, tolerance: CGFloat) -> Annotation? {
        state.annotations.last { $0.contains(p, tolerance: tolerance) }
    }

    /// Selects an annotation (or clears the selection) and shows its style in the dock.
    func select(_ annotation: Annotation?) {
        selectedID = annotation?.id
        if let annotation { adoptStyle(of: annotation) }
    }

    /// Makes `annotation`'s color and size the current drawing style, without changing anything.
    func adoptStyle(of annotation: Annotation) {
        if let variant = annotation.kind.variant { variants[variant.tool] = variant }
        guard annotation.kind.isStyled else { return }
        remember(annotation.color, for: annotation)
        size = annotation.size
    }

    /// The color to show as chosen: the selected annotation's, or what the tool draws with.
    var shownColor: NSColor { selected.flatMap { $0.kind.isStyled ? $0.color : nil } ?? color }

    /// Keeps a color for the next annotation like `annotation`. A highlight's isn't for arrows, and the other way around.
    private func remember(_ color: NSColor, for annotation: Annotation?) {
        let isHighlight = annotation.map { if case .highlighter = $0.kind { true } else { false } } ?? (tool == .highlighter)
        if isHighlight == (tool == .highlighter) { self.color = color } else { otherColor = color }
    }

    /// Sets the drawing color, and recolors the selected annotation if any.
    func setColor(_ color: NSColor) {
        remember(color, for: selected)
        if selected?.color != color { updateSelected { $0.color = color } }
    }

    /// Sets the drawing size, and resizes the selected annotation if any.
    func setSize(_ size: StrokeSize) {
        self.size = size
        if selected?.size != size { updateSelected { $0.size = size } }
    }

    /// Sets what the variant's tool draws, and converts the selected annotation if it was drawn with it.
    func setVariant(_ variant: Variant) {
        variants[variant.tool] = variant
        guard let current = selected?.kind.variant, current != variant, current.tool == variant.tool else { return }
        updateSelected { $0.kind = $0.kind.converted(to: variant) }
    }

    /// Moves the current tool on to its next variant, if it has any.
    func switchVariant() {
        guard let current = variants[tool] else { return }
        let options = Variant.allCases.filter { $0.tool == tool }
        guard let index = options.firstIndex(of: current) else { return }
        setVariant(options[(index + 1) % options.count])
    }

    /// Selects the annotation drawn after the selected one (or before it), wrapping around.
    func selectNext(backwards: Bool = false) {
        let all = state.annotations
        guard !all.isEmpty else { return }
        let current = all.firstIndex { $0.id == selectedID }
        let next = current.map { ($0 + (backwards ? all.count - 1 : 1)) % all.count } ?? (backwards ? all.count - 1 : 0)
        select(all[next])
    }

    /// Moves the selected annotation; `continuing` extends the previous nudge's undo step (key repeat).
    func nudgeSelected(dx: CGFloat, dy: CGFloat, continuing: Bool) {
        guard let selected else { return }
        let moved = selected.offsetBy(dx: dx, dy: dy)
        // Stops at the edge, where it could no longer be seen or grabbed.
        guard isVisible(moved) || !isVisible(selected) else { return }
        if !continuing { beginLiveEdit() }
        replaceLive(moved)
    }

    private func isVisible(_ annotation: Annotation) -> Bool {
        let shown = annotation.bounds.intersection(state.crop)
        return shown.width >= 1 && shown.height >= 1
    }

    /// Adds a copy of the selected annotation, `offset` away from it, and selects that. A step gets the next number.
    func duplicateSelected(offset: CGFloat = 14) {
        guard let selected else { return }
        var moved = selected.offsetBy(dx: offset, dy: offset)
        if !isVisible(moved) { moved = selected.offsetBy(dx: -offset, dy: -offset) } // at the bottom-right corner
        var copy = Annotation(kind: moved.kind, color: selected.color, size: selected.size)
        if case .step(let center, _) = copy.kind { copy.kind = .step(center: center, number: nextStepNumber) }
        add(copy)
        select(copy)
    }

    /// Draws the selected annotation over all others, or under them.
    func moveSelected(toFront: Bool) {
        guard let selected, (toFront ? state.annotations.last : state.annotations.first)?.id != selected.id else { return }
        apply { state in
            state.annotations.removeAll { $0.id == selected.id }
            state.annotations.insert(selected, at: toFront ? state.annotations.count : 0)
        }
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        remove(id)
    }

    /// Removes an annotation. Later steps move up a number, so the sequence never has a gap.
    func remove(_ id: UUID) {
        guard let removed = state.annotations.first(where: { $0.id == id }) else { return }
        apply { state in
            state.annotations.removeAll { $0.id == id }
            guard case .step(_, let gap) = removed.kind else { return }
            for index in state.annotations.indices {
                if case .step(let center, let number) = state.annotations[index].kind, number > gap {
                    state.annotations[index].kind = .step(center: center, number: number - 1)
                }
            }
        }
        if selectedID == id { selectedID = nil }
    }

    /// Changes one annotation as a single undo step.
    func update(_ id: UUID, _ change: (inout Annotation) -> Void) {
        guard let index = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        apply { change(&$0.annotations[index]) }
    }

    /// Starts a continuous edit (e.g. a drag); the whole gesture becomes one undo step.
    func beginLiveEdit() {
        undoStack.append(state)
        redoStack.removeAll()
    }

    /// Abandons a continuous edit, restoring the state from before `beginLiveEdit`.
    func cancelLiveEdit() {
        guard let previous = undoStack.popLast() else { return }
        state = previous
        dropStaleSelection()
    }

    /// Replaces an annotation in place without recording undo; pair with `beginLiveEdit`.
    func replaceLive(_ annotation: Annotation) {
        guard let index = state.annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        state.annotations[index] = annotation
    }

    private func updateSelected(_ change: (inout Annotation) -> Void) {
        if let selectedID { update(selectedID, change) }
    }

    /// Sets the crop, snapped to whole pixels and clamped to the image.
    func setCrop(_ rect: CGRect) {
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        let snapped = CGRect(x: pixels.minX / scale, y: pixels.minY / scale, width: pixels.width / scale, height: pixels.height / scale)
            .intersection(imageBounds)
        guard !snapped.isEmpty, snapped != state.crop else { return }
        apply { $0.crop = snapped }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        state = previous
        dropStaleSelection()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        state = next
        dropStaleSelection()
    }

    private func dropStaleSelection() {
        if selected == nil { selectedID = nil }
    }

    private func apply(_ change: (inout State) -> Void) {
        undoStack.append(state)
        redoStack.removeAll()
        change(&state)
    }

    // MARK: Rendering

    // All of these draw in image-point space, in a flipped context with a flipped current
    // NSGraphicsContext; `shadowScale` is the size of an image point in it. `draft` is an in-progress
    // annotation to add, `hiding` one to leave out while its text is re-edited.

    /// Draws the picture as it will be exported, backdrop included.
    private func drawFramed(in ctx: CGContext, shadowScale: CGFloat) {
        let content = { self.drawContent(in: ctx, shadowScale: shadowScale) }
        guard let backdrop = state.backdrop else { return content() }
        backdrop.draw(around: state.crop, scale: scale, shadowScale: shadowScale, hasClearCorners: showsClearCorners, in: ctx, content: content)
    }

    /// The image and markup alone.
    private func drawContent(in ctx: CGContext, shadowScale: CGFloat) {
        AnnotationRenderer.drawImage(image, in: imageBounds, ctx: ctx)
        drawMarkup(in: ctx, shadowScale: shadowScale)
    }

    /// Everything that stays put while annotating: the image on its backdrop, without markup.
    func drawBase(in ctx: CGContext, shadowScale: CGFloat) {
        let picture = { AnnotationRenderer.drawImage(self.image, in: self.imageBounds, ctx: ctx) }
        guard let backdrop = state.backdrop else { return picture() }
        backdrop.draw(around: state.crop, scale: scale, shadowScale: shadowScale, hasClearCorners: showsClearCorners, in: ctx, content: picture)
    }

    func drawMarkup(in ctx: CGContext, shadowScale: CGFloat, draft: Annotation? = nil, hiding hiddenID: UUID? = nil) {
        let annotations = state.annotations + [draft].compactMap { $0 }
        let spotlights = annotations.compactMap { if case .spotlight(let rect) = $0.kind { rect } else { nil } }
        if !spotlights.isEmpty { AnnotationRenderer.dim(imageBounds, around: spotlights, in: ctx) }
        for annotation in annotations where annotation.id != hiddenID {
            AnnotationRenderer.draw(annotation, in: ctx, pixelated: pixelated, imageBounds: imageBounds, shadowScale: shadowScale)
            // Pixelated and covered parts belong to the picture, so they're dimmed along with it.
            if !spotlights.isEmpty, annotation.kind.variant?.tool == .pixelate {
                AnnotationRenderer.dim(annotation.bounds, around: spotlights, in: ctx)
            }
        }
    }

    /// Renders the cropped, annotated and framed result at full pixel resolution (`framed: false` leaves the backdrop out).
    func render(framed: Bool = true) -> CGImage? {
        let outer = framed ? outerRect : state.crop
        let width = Int((outer.width * scale).rounded()), height = Int((outer.height * scale).rounded())
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -outer.minX, y: -outer.minY)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        if framed { drawFramed(in: ctx, shadowScale: scale) } else { drawContent(in: ctx, shadowScale: scale) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// Whether the pixel at `p` is see-through.
    private static func isClear(_ image: CGImage, at p: CGPoint) -> Bool {
        var pixel: [UInt8] = [0, 0, 0, 255]
        guard let corner = image.cropping(to: CGRect(origin: p, size: CGSize(width: 1, height: 1))) else { return false }
        pixel.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
            ctx?.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel[3] < 128
    }

    private static func makePixelated(_ image: CGImage, blockSize: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.pixellate()
        filter.inputImage = input.clampedToExtent()
        filter.scale = Float(blockSize)
        filter.center = .zero
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext().createCGImage(output, from: input.extent)
    }
}
