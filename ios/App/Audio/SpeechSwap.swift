import Foundation

struct SpeechSwap {
    let replacement: String
    let restore: Bool

    init?(text: String, prefix: String, original: String, polished: String?) {
        guard let polished, polished != original,
              !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text == prefix + original || text == prefix + polished else { return nil }
        restore = text == prefix + polished
        replacement = prefix + (restore ? original : polished)
    }
}

/// One immutable pair per card. A manual edit invalidates both alternatives.
struct SpeechVersions: Equatable {
    let original: String
    let polished: String

    func swap(for draft: String) -> SpeechSwap? {
        SpeechSwap(text: draft, prefix: "", original: original, polished: polished)
    }
}
