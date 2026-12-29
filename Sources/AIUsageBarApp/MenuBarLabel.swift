import AppKit
import SwiftUI
import UsageCore

struct MenuBarLabelView: View {
    let segments: [MenuBarTitleSegment]

    var body: some View {
        Group {
            if let image = MenuBarLabelImage.image(for: segments) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .frame(width: image.size.width, height: image.size.height)
            } else {
                Text("AI Usage")
            }
        }
        // Single combined element: empty state is detected via accessibilityValue
        // `"AI Usage"`, not a second identifier (children are ignored).
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(AccessibilityID.menuBarLabel)
        .accessibilityLabel("AI usage")
        .accessibilityValue(MenuBarLabelImage.accessibilityValue(for: segments))
    }
}

enum MenuBarLabelImage {
    /// Two rows at this height total 22 pt, fitting the 24 pt menu bar slot.
    static let rowHeight: CGFloat = 11
    private static let singleRowHeight: CGFloat = 18

    static var rowAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
    }

    private static var singleRowAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
    }

    struct Layout {
        struct Row {
            let text: String
            let textOrigin: NSPoint
            let dimmedCursor: NSRange?
        }

        let size: NSSize
        let rows: [Row]
    }

    static func layout(for segments: [MenuBarTitleSegment]) -> Layout? {
        guard !segments.isEmpty else {
            return nil
        }

        let attributes = attributes(for: segments.count)
        let rowTexts: [String]
        if segments.count <= 2 {
            rowTexts = segments.map(rowLabel(for:))
        } else {
            let labels = segments.map(rowLabel(for:))
            rowTexts = (1..<labels.count).map { split -> [String] in
                [
                    labels[..<split].joined(separator: "  "),
                    labels[split...].joined(separator: "  "),
                ]
            }.min { lhs, rhs in
                let lhsWidth = lhs.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
                let rhsWidth = rhs.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
                return lhsWidth < rhsWidth
            } ?? labels
        }
        let measured = rowTexts.map { text -> (text: String, size: NSSize) in
            return (text, (text as NSString).size(withAttributes: attributes))
        }
        let width = ceil(measured.map(\.size.width).max() ?? 0)
        let resolvedRowHeight = segments.count == 1 ? singleRowHeight : rowHeight
        let height = resolvedRowHeight * CGFloat(measured.count)
        let rows = measured.enumerated().map { index, row in
            let rowMinY = height - resolvedRowHeight * CGFloat(index + 1)
            let staleCursor = segments.first { $0.provider == .cursor && $0.isStale }
            let range = staleCursor.map { (row.text as NSString).range(of: rowLabel(for: $0)) }
            return Layout.Row(
                text: row.text,
                textOrigin: NSPoint(x: 0, y: rowMinY + (resolvedRowHeight - row.size.height) / 2),
                dimmedCursor: range.flatMap { $0.location == NSNotFound ? nil : $0 }
            )
        }

        return Layout(size: NSSize(width: width, height: height), rows: rows)
    }

    @MainActor
    static func image(for segments: [MenuBarTitleSegment]) -> NSImage? {
        guard let layout = layout(for: segments) else {
            return nil
        }

        let attributes = attributes(for: segments.count)
        let image = NSImage(size: layout.size)
        image.lockFocus()
        defer {
            image.unlockFocus()
        }

        for row in layout.rows {
            let text = NSMutableAttributedString(string: row.text, attributes: attributes)
            if let dimmedCursor = row.dimmedCursor {
                // Template images take their shade from alpha, not the drawing color.
                text.addAttribute(.foregroundColor, value: NSColor.white.withAlphaComponent(0.55), range: dimmedCursor)
            }
            text.draw(at: row.textOrigin)
        }

        image.isTemplate = true
        return image
    }

    static func rowLabel(for segment: MenuBarTitleSegment) -> String {
        let prefix = segment.isStale ? "~" : ""
        return "\(abbreviation(for: segment.provider)) \(prefix)\(segment.value)"
    }

    /// Flattened display-row summary for VoiceOver / UI tests (no OCR).
    /// Empty segments match the visible `"AI Usage"` fallback; otherwise joins
    /// layout row texts left-to-right, top-then-bottom, with `" | "`.
    static func accessibilityValue(for segments: [MenuBarTitleSegment]) -> String {
        guard let layout = layout(for: segments) else {
            return "AI Usage"
        }
        return layout.rows.map(\.text).joined(separator: " | ")
    }

    private static func attributes(for segmentCount: Int) -> [NSAttributedString.Key: Any] {
        segmentCount == 1 ? singleRowAttributes : rowAttributes
    }

    private static func abbreviation(for provider: ProviderID) -> String {
        switch provider {
        case .claude:
            return "Cl"
        case .codex:
            return "Cx"
        case .openCodeGo:
            return "Go"
        case .openCodeCredits:
            return "Oc"
        case .miniMax:
            return "Mx"
        case .cursor:
            return "Cu"
        case .kimi:
            return "Km"
        case .xai:
            return "Xa"
        case .cloudflare:
            return "Cf"
        case .gemini:
            return "Gm"
        }
    }
}
