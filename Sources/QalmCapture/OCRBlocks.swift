import CoreGraphics
import Foundation

/// One detected line (or barcode) in view points, origin top-left. `id` is its index in the
/// overlay's line list.
public struct OCRLine: Sendable, Equatable, Identifiable {
    public var id: Int
    public var text: String
    public var rect: CGRect
    public var isBarcode: Bool

    public init(id: Int, text: String, rect: CGRect, isBarcode: Bool = false) {
        self.id = id
        self.text = text
        self.rect = rect
        self.isBarcode = isBarcode
    }

    /// Average glyph width: the box width over the character count.
    public var characterWidth: CGFloat { rect.width / CGFloat(max(1, text.count)) }
}

/// Pure geometry of the detected text blocks (design spec 7.1): reading order, paragraphs, hit
/// testing, coverage and edge snapping. Everything is in view points, origin top-left.
public enum OCRBlocks {
    /// Padding around a line box when it is lit, selected or snapped to.
    public static let padding: CGFloat = 2
    /// A selection edge within this distance of the selected lines' union snaps to it.
    public static let snapDistance: CGFloat = 6
    /// A line counts as selected when the rectangle covers more than this share of it.
    public static let coverageThreshold = 0.5

    /// Lines and barcodes of `analysis` mapped onto a view of `viewSize`, in reading order (top to
    /// bottom, then left to right), at most `OCRAnalysis.maxBoxes`, numbered from 0.
    public static func lines(from analysis: OCRAnalysis, viewSize: CGSize) -> [OCRLine] {
        let capped = analysis.capped()
        func map(_ unit: CGRect) -> CGRect {
            CGRect(x: unit.minX * viewSize.width, y: unit.minY * viewSize.height,
                   width: unit.width * viewSize.width, height: unit.height * viewSize.height)
        }
        var raw = capped.lines.map { OCRLine(id: 0, text: $0.text, rect: map($0.unitRect)) }
        raw += capped.barcodes.map { OCRLine(id: 0, text: $0.payload, rect: map($0.unitRect), isBarcode: true) }
        let sorted = raw.sorted { a, b in
            // Same row when the vertical centres are within half a line.
            if abs(a.rect.midY - b.rect.midY) < min(a.rect.height, b.rect.height) * 0.5 { return a.rect.minX < b.rect.minX }
            return a.rect.midY < b.rect.midY
        }
        return sorted.enumerated().map { index, line in
            var line = line
            line.id = index
            return line
        }
    }

    /// Paragraphs as lists of line ids, each in reading order, ordered by their first line. A line
    /// joins a paragraph when the vertical gap to that paragraph's last line is under 0.6 × the line
    /// height and the left edges are within 2 character widths. Barcodes are paragraphs of their own.
    public static func paragraphs(from lines: [OCRLine]) -> [[Int]] {
        let ordered = lines.sorted { $0.rect.minY != $1.rect.minY ? $0.rect.minY < $1.rect.minY : $0.rect.minX < $1.rect.minX }
        var groups: [[OCRLine]] = []
        for line in ordered {
            let target = line.isBarcode ? nil : groups.indices.last { index in
                guard let last = groups[index].last, !last.isBarcode else { return false }
                return continues(last, with: line)
            }
            if let target { groups[target].append(line) } else { groups.append([line]) }
        }
        return groups
            .map { group in group.map(\.id) }
            .sorted { ($0.first ?? 0) < ($1.first ?? 0) }
    }

    /// True when `next` continues the paragraph whose last line is `last`.
    public static func continues(_ last: OCRLine, with next: OCRLine) -> Bool {
        let height = max(last.rect.height, next.rect.height)
        let gap = next.rect.minY - last.rect.maxY
        // Overlapping rows (gap well below zero) are side by side, not one under the other.
        guard gap < 0.6 * height, gap > -0.5 * height else { return false }
        let charWidth = max(1, (last.characterWidth + next.characterWidth) / 2)
        return abs(next.rect.minX - last.rect.minX) <= 2 * charWidth
    }

    /// The topmost line whose padded box contains `point`.
    public static func hit(_ point: CGPoint, in lines: [OCRLine]) -> Int? {
        lines.first { $0.rect.insetBy(dx: -padding, dy: -padding).contains(point) }?.id
    }

    /// Share of `box` inside `rect`, 0...1.
    public static func coverage(of box: CGRect, by rect: CGRect) -> Double {
        let area = box.width * box.height
        guard area > 0 else { return 0 }
        let overlap = box.intersection(rect)
        guard !overlap.isNull else { return 0 }
        return Double(overlap.width * overlap.height / area)
    }

    /// Lines covered by more than half.
    public static func covered(_ lines: [OCRLine], by rect: CGRect) -> Set<Int> {
        Set(lines.filter { coverage(of: $0.rect, by: rect) > coverageThreshold }.map(\.id))
    }

    /// Union of the given lines' boxes, padded; nil when none.
    public static func union(of ids: Set<Int>, in lines: [OCRLine]) -> CGRect? {
        let boxes = lines.filter { ids.contains($0.id) }.map(\.rect)
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -padding, dy: -padding)
    }

    /// Each edge of `rect` within `distance` of the same edge of `target` moves onto it.
    /// `snapped` is true when at least one edge now lies on the target (the haptic fires when it
    /// turns true).
    public static func snap(_ rect: CGRect, to target: CGRect?, distance: CGFloat = snapDistance) -> (rect: CGRect, snapped: Bool) {
        guard let target else { return (rect, false) }
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        var snapped = false
        func pull(_ value: inout CGFloat, to edge: CGFloat) {
            if abs(value - edge) <= distance, value != edge {
                value = edge
                snapped = true
            } else if value == edge {
                snapped = true
            }
        }
        pull(&minX, to: target.minX)
        pull(&maxX, to: target.maxX)
        pull(&minY, to: target.minY)
        pull(&maxY, to: target.maxY)
        return (CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)), snapped)
    }

    /// Index of the paragraph Tab (or ⇧Tab when `backward`) moves to from the current selection:
    /// the one after (before) the paragraph holding the first selected line, wrapping; the first
    /// (last) when nothing is selected. Nil when there are no paragraphs.
    public static func paragraphIndex(after selected: Set<Int>, in paragraphs: [[Int]], backward: Bool) -> Int? {
        guard !paragraphs.isEmpty else { return nil }
        let count = paragraphs.count
        guard let first = selected.min(), let current = paragraphs.firstIndex(where: { $0.contains(first) }) else {
            return backward ? count - 1 : 0
        }
        // A selection that is exactly one paragraph steps; a partial one lands on its own paragraph first.
        if Set(paragraphs[current]) != selected { return current }
        return (current + (backward ? count - 1 : 1)) % count
    }

    /// The paragraph containing `line`.
    public static func paragraph(containing line: Int, in paragraphs: [[Int]]) -> [Int]? {
        paragraphs.first { $0.contains(line) }
    }
}
