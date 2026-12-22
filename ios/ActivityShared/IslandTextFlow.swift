import CoreText
import UIKit

/// Two full rows, then up to two shorter rows beside the trailing controls.
enum IslandTextFlow {
    struct Line {
        let text: String
        let width: CGFloat
        var fade: Bool
    }

    static func recordingLine(_ text: String, width: CGFloat, fontSize: CGFloat) -> Line {
        let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let font = UIFont.systemFont(ofSize: fontSize)
        var low = 0, high = clean.count
        while low < high {
            let n = (low + high + 1) / 2
            let tail = String(clean.suffix(n)) as NSString
            if tail.size(withAttributes: [.font: font]).width <= width { low = n }
            else { high = n - 1 }
        }
        return Line(text: String(clean.suffix(low)), width: width, fade: low < clean.count)
    }

    static func lines(_ raw: String, width: CGFloat, fontSize: CGFloat, fullRows: Int, buttons: CGFloat?) -> [Line] {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard width > 0, !text.isEmpty else { return [] }
        var widths = Array(repeating: width, count: fullRows)
        if let buttons, width - buttons >= 58 {
            widths += Array(repeating: width - buttons - 10, count: 2)
        }
        let attributed = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: fontSize)])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var offset = 0
        var result: [Line] = []
        for available in widths {
            guard offset < attributed.length else { break }
            let length = CTTypesetterSuggestLineBreak(typesetter, offset, Double(available - 1))
            guard length > 0 else { break }
            let range = NSRange(location: offset, length: length)
            let line = (text as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
            result.append(Line(text: line, width: available, fade: false))
            offset += length
        }
        if offset < attributed.length, !result.isEmpty { result[result.count - 1].fade = true }
        return result
    }
}
