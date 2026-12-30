import CoreText
import UIKit

enum IslandTextFlow {
    struct Line {
        let text: String
        let width: CGFloat
        var fade: Bool
    }

    static func lines(_ raw: String, width: CGFloat, fontSize: CGFloat, fullRows: Int,
                      followTail: Bool = false) -> [Line] {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard width > 0, !text.isEmpty else { return [] }
        let attributed = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: fontSize)])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        func layout(start: Int) -> (rows: [Line], end: Int) {
            var offset = start
            var rows: [Line] = []
            for _ in 0..<fullRows {
                guard offset < attributed.length else { break }
                let length = fullRows == 1
                    ? CTTypesetterSuggestClusterBreak(typesetter, offset, Double(width - 1))
                    : CTTypesetterSuggestLineBreak(typesetter, offset, Double(width - 1))
                guard length > 0 else { break }
                let range = NSRange(location: offset, length: length)
                let line = (text as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
                rows.append(Line(text: line, width: width, fade: false))
                offset += length
            }
            return (rows, offset)
        }
        let initial = layout(start: 0)
        guard initial.end < attributed.length, !initial.rows.isEmpty else { return initial.rows }
        var result = initial.rows
        if followTail {
            // A fixed prefix looks frozen as tokens arrive. Seek the longest fitting suffix at a grapheme boundary.
            let starts = text.indices.map { $0.utf16Offset(in: text) }
            var low = 0, high = starts.count - 1
            while low < high {
                let mid = (low + high) / 2
                if layout(start: starts[mid]).end == attributed.length { high = mid }
                else { low = mid + 1 }
            }
            result = layout(start: starts[low]).rows
            if !result.isEmpty { result[0].fade = true }
        } else { result[result.count - 1].fade = true }
        return result
    }
}
