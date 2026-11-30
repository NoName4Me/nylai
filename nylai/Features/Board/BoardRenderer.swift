import AppKit

@MainActor
final class BoardNoteTextLayout {
    private static let todoSourceLine = NSAttributedString.Key("BoardTodoSourceLine")
    private let area: CGRect
    private let text: NSTextStorage
    private let layout = NSLayoutManager()
    private let container: NSTextContainer
    private let scale: CGFloat

    private let requestedOffset: CGFloat

    init(item: BoardItem, frame: CGRect, scale: CGFloat, scrollOffset: CGFloat = 0) {
        area = BoardRenderer.noteBodyRect(frame, scale: scale)
        self.scale = scale
        requestedOffset = scrollOffset
        text = NSTextStorage(attributedString: BoardRenderer.noteText(item.text, scale: scale, darkInk: item.color != .clear))
        container = NSTextContainer(size: CGSize(width: area.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        text.addLayoutManager(layout)
        layout.addTextContainer(container)
    }

    private var contentHeight: CGFloat {
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).maxY
    }

    var maximumOffset: CGFloat { max(0, contentHeight - area.height) }
    var scrollOffset: CGFloat { min(maximumOffset, max(0, requestedOffset)) }

    var scrollThumb: (frame: CGRect, travel: CGFloat)? {
        let maximum = maximumOffset
        guard maximum > 0, area.height > 12 else { return nil }
        let height = max(12, area.height * area.height / contentHeight)
        let travel = area.height - height
        let frame = CGRect(x: area.maxX + min(3, 3 * scale), y: area.minY + travel * scrollOffset / maximum,
                           width: min(3, 6 * scale), height: height)
        return (frame, travel)
    }

    func insertionIndex(at point: CGPoint) -> Int {
        let local = CGPoint(x: point.x - area.minX, y: point.y - area.minY + scrollOffset)
        var fraction: CGFloat = 0
        let index = layout.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard index < text.length else { return text.length }
        let character = (text.string as NSString).rangeOfComposedCharacterSequence(at: index)
        return fraction >= 0.5 ? NSMaxRange(character) : character.location
    }

    func todoLine(at point: CGPoint) -> Int? {
        guard area.contains(point), text.length > 0 else { return nil }
        let local = CGPoint(x: point.x - area.minX, y: point.y - area.minY + scrollOffset)
        let index = layout.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < text.length,
              let line = text.attribute(Self.todoSourceLine, at: index, effectiveRange: nil) as? Int else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: container).contains(local) ? line : nil
    }

    static func markTodo(_ text: NSMutableAttributedString, line: Int) {
        text.addAttribute(todoSourceLine, value: line, range: NSRange(location: 0, length: 1))
    }

    func draw(selection: NSRange?, showsScrollIndicator: Bool) {
        if let selection, selection.length > 0, NSMaxRange(selection) <= text.length {
            layout.addTemporaryAttributes([
                .backgroundColor: NSColor.selectedTextBackgroundColor,
                .foregroundColor: NSColor.selectedTextColor
            ], forCharacterRange: selection)
        }
        let offset = scrollOffset
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: area).addClip()
        let glyphs = layout.glyphRange(forBoundingRect: CGRect(origin: CGPoint(x: 0, y: offset), size: area.size), in: container)
        let origin = CGPoint(x: area.minX, y: area.minY - offset)
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
        NSGraphicsContext.restoreGraphicsState()
        if showsScrollIndicator, let thumb = scrollThumb {
            let ink = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? .labelColor
            ink.withAlphaComponent(0.4).setFill()
            NSBezierPath(roundedRect: thumb.frame, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

@MainActor
enum BoardRenderer {
    static func draw(_ item: BoardItem, in frame: CGRect, scale: CGFloat, store: BoardStore,
                     showsNoteControls: Bool = false, hidesNoteText: Bool = false, selectedNoteText: NSRange? = nil,
                     noteScrollOffset: CGFloat = 0) {
        let context = NSGraphicsContext.current
        context?.saveGraphicsState()
        defer { context?.restoreGraphicsState() }
        if item.kind.isAnnotation, item.angle != 0 {
            context?.cgContext.concatenate(BoardGeometry.transform(frame, angle: item.angle))
        }
        switch item.kind {
        case .note:
            drawNote(item, frame: frame, scale: scale, showsControls: showsNoteControls,
                     hidesText: hidesNoteText, selection: selectedNoteText, scrollOffset: noteScrollOffset)
        case .image:
            if let asset = item.asset, let image = store.image(asset) {
                image.draw(in: BoardGeometry.imageRect(frame, imageSize: image.size), from: CGRect(origin: .zero, size: image.size), operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(rect: frame).fill()
                (L10n.shared.string("图片不可用") as NSString).draw(at: frame.origin, withAttributes: [.foregroundColor: NSColor.labelColor])
            }
        case .rectangle, .ellipse, .triangle, .diamond, .star:
            guard let shape = AnnotationShape(rawValue: item.kind.rawValue), let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.addPath(AnnotationGeometry.shape(shape, in: frame, cornerRadius: item.radius * scale))
            cg.setStrokeColor(item.color.ink.withAlphaComponent(item.strokeOpacity).cgColor)
            let width = max(0.8, item.effectiveStrokeWidth * scale)
            cg.setLineWidth(width)
            if item.dashed == true { cg.setLineDash(phase: 0, lengths: [width * 3, width * 2]) }
            cg.setLineJoin(.round)
            if item.filled == true {
                if item.translucent == true {
                    cg.saveGState()
                    cg.setAlpha(item.strokeOpacity)
                    cg.beginTransparencyLayer(auxiliaryInfo: nil)
                    cg.setFillColor(item.color.ink.cgColor)
                    cg.setStrokeColor(item.color.ink.cgColor)
                    cg.drawPath(using: .fillStroke)
                    cg.endTransparencyLayer()
                    cg.restoreGState()
                } else {
                    cg.setFillColor(item.color.ink.cgColor)
                    cg.drawPath(using: .fillStroke)
                }
            } else { cg.strokePath() }
        case .pen, .marker, .line, .arrow:
            let points = item.points.map { CGPoint(x: frame.minX + $0.x * frame.width,
                                                   y: frame.minY + $0.y * frame.height) }
            guard let last = points.last, let cg = NSGraphicsContext.current?.cgContext else { return }
            let path = CGMutablePath()
            AnnotationGeometry.appendPolyline(points, to: path)
            let width = max(0.8, item.effectiveStrokeWidth * scale)
            if item.kind == .arrow, points.count >= 2 {
                let previous = points[points.count - 2]
                let angle = atan2(last.y - previous.y, last.x - previous.x)
                let length = max(9 * scale, width * 4)
                path.move(to: CGPoint(x: last.x - length * cos(angle - .pi / 6), y: last.y - length * sin(angle - .pi / 6)))
                path.addLine(to: last)
                path.addLine(to: CGPoint(x: last.x - length * cos(angle + .pi / 6), y: last.y - length * sin(angle + .pi / 6)))
            }
            cg.addPath(path)
            cg.setLineWidth(width)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.setStrokeColor(item.color.ink.withAlphaComponent(item.strokeOpacity).cgColor)
            if item.dashed == true { cg.setLineDash(phase: 0, lengths: [width * 3, width * 2]) }
            cg.strokePath()
        }
    }

    static func noteColorRect(_ frame: CGRect, scale: CGFloat = 1) -> CGRect {
        CGRect(x: frame.minX + 8 * scale, y: frame.minY + 7 * scale, width: 20 * scale, height: 20 * scale)
    }
    static func noteCollapseRect(_ frame: CGRect, scale: CGFloat = 1) -> CGRect {
        CGRect(x: frame.maxX - 29 * scale, y: frame.minY + 7 * scale, width: 22 * scale, height: 22 * scale)
    }

    static func noteHeaderRect(_ frame: CGRect, scale: CGFloat = 1) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(frame.height, 32 * scale))
    }

    static func noteBodyRect(_ frame: CGRect, scale: CGFloat = 1) -> CGRect {
        let top = noteHeaderRect(frame, scale: scale).maxY
        return CGRect(x: frame.minX + 12 * scale, y: top, width: max(1, frame.width - 24 * scale),
                      height: max(1, frame.maxY - top - 10 * scale))
    }

    private static func drawNote(_ item: BoardItem, frame: CGRect, scale: CGFloat, showsControls: Bool,
                                 hidesText: Bool, selection: NSRange?, scrollOffset: CGFloat) {
        let colored = item.color != .clear
        if colored {
            let fold = item.isCollapsed ? 0 : min(13 * scale, frame.width / 5, frame.height / 5)
            let paper = NSBezierPath()
            paper.move(to: frame.origin)
            paper.line(to: CGPoint(x: frame.maxX, y: frame.minY))
            paper.line(to: CGPoint(x: frame.maxX, y: frame.maxY - fold))
            paper.line(to: CGPoint(x: frame.maxX - fold, y: frame.maxY))
            paper.line(to: CGPoint(x: frame.minX, y: frame.maxY))
            paper.close()
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
            shadow.shadowBlurRadius = 5 * scale
            shadow.shadowOffset = CGSize(width: scale, height: -2 * scale)
            shadow.set()
            item.color.paper.setFill()
            paper.fill()
            NSGraphicsContext.restoreGraphicsState()
            if fold > 0 {
                let corner = NSBezierPath()
                corner.move(to: CGPoint(x: frame.maxX - fold, y: frame.maxY - fold))
                corner.line(to: CGPoint(x: frame.maxX, y: frame.maxY - fold))
                corner.line(to: CGPoint(x: frame.maxX - fold, y: frame.maxY))
                corner.close()
                item.color.ink.withAlphaComponent(0.18).setFill()
                corner.fill()
            }
        }
        NSBezierPath(rect: frame).addClip()
        let ink = colored ? NSColor(calibratedWhite: 0.22, alpha: 1) : NSColor.labelColor
        if showsControls && frame.width >= 50 * scale {
            let circle = noteColorRect(frame, scale: scale).insetBy(dx: 4 * scale, dy: 4 * scale)
            item.color.ink.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: circle).fill()
            let control = noteCollapseRect(frame, scale: scale)
            let delta: CGFloat = item.isCollapsed ? 3 * scale : -3 * scale
            let arrow = NSBezierPath()
            arrow.move(to: CGPoint(x: control.midX - 4 * scale, y: control.midY - delta))
            arrow.line(to: CGPoint(x: control.midX, y: control.midY + delta))
            arrow.line(to: CGPoint(x: control.midX + 4 * scale, y: control.midY - delta))
            ink.withAlphaComponent(0.7).setStroke()
            arrow.lineWidth = 1.4 * scale
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.stroke()
            if !item.isCollapsed {
                ink.withAlphaComponent(0.25).setFill()
                let grip = CGRect(x: frame.midX - 9 * scale, y: frame.minY + 16 * scale, width: 18 * scale, height: 2 * scale)
                NSBezierPath(roundedRect: grip, xRadius: scale, yRadius: scale).fill()
            }
        }
        if hidesText { return }
        if item.isCollapsed {
            let text = item.text.components(separatedBy: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? L10n.shared.string("便签")
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let inset = showsControls ? 32 * scale : 12 * scale
            let area = CGRect(x: frame.minX + inset, y: frame.minY + 10 * scale, width: max(1, frame.width - 2 * inset), height: 20 * scale)
            (text as NSString).draw(in: area, withAttributes: [.font: NSFont.systemFont(ofSize: 13 * scale), .foregroundColor: ink, .paragraphStyle: paragraph])
        } else {
            BoardNoteTextLayout(item: item, frame: frame, scale: scale, scrollOffset: scrollOffset)
                .draw(selection: selection, showsScrollIndicator: showsControls)
        }
    }

    static func noteText(_ markdown: String, scale: CGFloat, darkInk: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        let ink = darkInk ? NSColor(calibratedWhite: 0.16, alpha: 1) : NSColor.labelColor
        let lines = markdown.components(separatedBy: "\n")
        var code = false
        for (index, raw) in lines.enumerated() {
            var line = raw
            var font = NSFont.systemFont(ofSize: 14 * scale)
            var strike = false
            var todo = false
            if line.hasPrefix("```") {
                code.toggle()
                continue
            }
            if code {
                font = NSFont.monospacedSystemFont(ofSize: 13 * scale, weight: .regular)
            } else if line.hasPrefix("# ") {
                font = .systemFont(ofSize: 21 * scale, weight: .semibold)
                line.removeFirst(2)
            } else if line.hasPrefix("## ") || line.hasPrefix("### ") {
                font = .systemFont(ofSize: 17 * scale, weight: .semibold)
                line = String(line.drop(while: { $0 == "#" || $0 == " " }))
            } else if line.hasPrefix("- [ ] ") {
                line = "☐ " + line.dropFirst(6)
                todo = true
            } else if line.lowercased().hasPrefix("- [x] ") {
                line = "☑ " + line.dropFirst(6)
                strike = true
                todo = true
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                line = "• " + line.dropFirst(2)
            } else if line.hasPrefix("> ") {
                line = "│ " + line.dropFirst(2)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2 * scale
            paragraph.paragraphSpacing = 3 * scale
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
            if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let formatted = NSMutableAttributedString(string: line, attributes: attributes)
            if !code {
                // Apply inline Markdown in reverse so replacing markers never shifts earlier ranges.
                let patterns: [(String, NSAttributedString.Key, Any)] = [
                    ("\\*\\*(.+?)\\*\\*", .font, NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)),
                    ("(?<!\\*)\\*([^*]+)\\*(?!\\*)", .font, NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)),
                    ("`([^`]+)`", .font, NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)),
                    ("~~(.+?)~~", .strikethroughStyle, NSUnderlineStyle.single.rawValue),
                    ("\\[([^\\]]+)\\]\\([^)]+\\)", .foregroundColor, NSColor.systemBlue)
                ]
                for (pattern, key, value) in patterns {
                    guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                    let matches = regex.matches(in: formatted.string, range: NSRange(location: 0, length: formatted.length))
                    for match in matches.reversed() {
                        let content = (formatted.string as NSString).substring(with: match.range(at: 1))
                        formatted.replaceCharacters(in: match.range, with: content)
                        formatted.addAttribute(key, value: value, range: NSRange(location: match.range.location, length: (content as NSString).length))
                    }
                }
            }
            if todo { BoardNoteTextLayout.markTodo(formatted, line: index) }
            result.append(formatted)
            if index < lines.count - 1 { result.append(NSAttributedString(string: "\n", attributes: attributes)) }
        }
        return result
    }

    static func export(_ items: [BoardItem], store: BoardStore) -> NSImage? {
        let bounds = items.map(\.rotatedBounds).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -20, dy: -20)
        guard !bounds.isNull, bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              bounds.width <= 12_000, bounds.height <= 12_000,
              bounds.width * bounds.height <= 40_000_000 else { return nil }
        let image = NSImage(size: CGSize(width: ceil(bounds.width), height: ceil(bounds.height)))
        image.lockFocusFlipped(true)
        defer { image.unlockFocus() }
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: image.size)).fill()
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            for item in items {
                draw(item, in: item.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY), scale: 1, store: store)
            }
        }
        return image
    }
}
