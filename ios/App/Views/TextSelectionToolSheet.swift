import SwiftUI
import UIKit

// MARK: - File Link Parsing & Resolution

struct FileLinkTarget: Identifiable, Equatable {
    let id = UUID()
    let rawURL: URL
    let path: String
    let lineStart: Int?
    let lineEnd: Int?

    var fileName: String {
        let norm = path.replacingOccurrences(of: "\\", with: "/")
        return (norm as NSString).lastPathComponent
    }

    var lineBadge: String? {
        guard let start = lineStart else { return nil }
        if let end = lineEnd, end > start {
            return "L\(start)-L\(end)"
        }
        return "L\(start)"
    }

    /// Parses `file:///...`, local absolute paths, or relative workspace file links
    /// (with optional `#L10`, `#L10-L25`, `#L10-25`, or `:10` suffixes).
    static func parse(_ url: URL) -> FileLinkTarget? {
        let scheme = url.scheme?.lowercased()
        if scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel" || scheme == "codeg" {
            return nil
        }

        var rawPath: String
        var fragment = url.fragment

        if scheme == "file" {
            // `url.path` on iOS decodes percent-escapes; Windows file:///C:/... arrives as "/C:/..."
            rawPath = url.path
            if rawPath.count >= 3,
               rawPath.first == "/",
               rawPath[rawPath.index(after: rawPath.startIndex)].isLetter,
               rawPath[rawPath.index(rawPath.startIndex, offsetBy: 2)] == ":" {
                rawPath = String(rawPath.dropFirst())
            }
        } else if scheme == nil || scheme == "" {
            rawPath = url.path
        } else if let s = scheme, s.count == 1, s.first?.isLetter == true {
            // Bare Windows path parsed as single-letter scheme like "C:/Users/..."
            let full = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            if let hashIdx = full.firstIndex(of: "#") {
                rawPath = String(full[..<hashIdx])
                fragment = String(full[full.index(after: hashIdx)...])
            } else {
                rawPath = full
            }
        } else {
            return nil
        }

        rawPath = Self.normalizePath(rawPath.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !rawPath.isEmpty else { return nil }

        var lineStart: Int? = nil
        var lineEnd: Int? = nil

        if let frag = fragment, !frag.isEmpty {
            let parsed = parseLineRange(frag)
            lineStart = parsed.0
            lineEnd = parsed.1
        } else if let colonRange = rawPath.range(of: #":(\d+)(?:-(\d+))?$"#, options: .regularExpression) {
            let suffix = String(rawPath[colonRange]).dropFirst()
            let parsed = parseLineRange(String(suffix))
            lineStart = parsed.0
            lineEnd = parsed.1
            rawPath = String(rawPath[..<colonRange.lowerBound])
        }

        return FileLinkTarget(rawURL: url, path: rawPath, lineStart: lineStart, lineEnd: lineEnd)
    }

    static func parseLineRange(_ raw: String) -> (Int?, Int?) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "L", with: "")
            .replacingOccurrences(of: "l", with: "")
        let parts = cleaned.split(separator: "-")
        guard let first = parts.first, let start = Int(first), start > 0 else { return (nil, nil) }
        if parts.count >= 2, let end = Int(parts[1]), end >= start {
            return (start, end)
        }
        return (start, nil)
    }

    /// Builds a target from a decoded path plus an optional URL fragment, splitting
    /// `path:12` / `#L12` line suffixes the same way `parse` does.
    static func make(rawURL: URL, rawPath: String, fragment: String?) -> FileLinkTarget? {
        var path = normalizePath(rawPath.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !path.isEmpty else { return nil }
        var lineStart: Int? = nil
        var lineEnd: Int? = nil
        if let frag = fragment, !frag.isEmpty {
            let parsed = parseLineRange(frag)
            lineStart = parsed.0
            lineEnd = parsed.1
        } else if let colonRange = path.range(of: #":(\d+)(?:-(\d+))?$"#, options: .regularExpression) {
            let suffix = String(path[colonRange]).dropFirst()
            let parsed = parseLineRange(String(suffix))
            lineStart = parsed.0
            lineEnd = parsed.1
            path = String(path[..<colonRange.lowerBound])
        }
        return FileLinkTarget(rawURL: rawURL, path: path, lineStart: lineStart, lineEnd: lineEnd)
    }

    /// Resolves into `(rootPath, relPath, isInsideWorkspace)` for Codeg's `read_file_preview` / `read_workspace_file_base64`.
    func resolveForServer(workspaceRoot: String?) -> (rootPath: String, relPath: String, isInsideWorkspace: Bool)? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" || trimmed.hasPrefix("~/") || trimmed.hasPrefix("~\\") { return nil }
        let normPath = Self.normalizePath(trimmed)
        let isAbsolute = normPath.hasPrefix("/") || Self.isWindowsAbsolute(normPath)

        if let root = workspaceRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            let normRoot = Self.normalizePath(root)
            let prefix = normRoot.hasSuffix("/") ? normRoot : normRoot + "/"
            let windows = Self.isWindowsAbsolute(normRoot) || normRoot.hasPrefix("//")
            let options: String.CompareOptions = windows ? [.anchored, .caseInsensitive] : [.anchored]

            let candidate: String
            if isAbsolute {
                candidate = normPath
            } else {
                let joined = normRoot.hasSuffix("/") ? normRoot + normPath : normRoot + "/" + normPath
                candidate = Self.normalizePath(joined)
            }

            // Foundation may escape percent signs again in links mixing escaped spaces and Unicode.
            // Prefer the original name; undo one layer only when it restores the known workspace.
            var effective = candidate
            if isAbsolute, effective.range(of: prefix, options: options) == nil,
               let decoded = effective.removingPercentEncoding,
               decoded.range(of: prefix, options: options) != nil {
                effective = Self.normalizePath(decoded)
            }
            if let match = effective.range(of: prefix, options: options) {
                let rel = String(effective[match.upperBound...])
                if !rel.isEmpty {
                    return (rootPath: normRoot, relPath: rel, isInsideWorkspace: true)
                }
            }
            // Outside the active workspace (or a relative link that climbed out of it):
            // split into (parentDir, fileName) so the server can read any existing file.
            return Self.splitOutside(effective)
        }

        // Outside active workspace (or chat mode without workspace): split into (parentDir, fileName)
        guard isAbsolute else { return nil }
        return Self.splitOutside(normPath)
    }

    private static func splitOutside(_ path: String) -> (rootPath: String, relPath: String, isInsideWorkspace: Bool)? {
        guard let separator = path.lastIndex(of: "/") else { return nil }
        let dir = String(path[...separator])
        let file = String(path[path.index(after: separator)...])
        guard !dir.isEmpty, !file.isEmpty else { return nil }
        return (rootPath: dir, relPath: file, isInsideWorkspace: false)
    }

    static func normalizePath(_ p: String) -> String {
        var s = p.replacingOccurrences(of: "\\", with: "/")
        if s.hasPrefix("/"), isWindowsAbsolute(String(s.dropFirst())) { s.removeFirst() }
        while s.contains("//") && !s.hasPrefix("//") {
            s = s.replacingOccurrences(of: "//", with: "/")
        }
        let hasDrive = isWindowsAbsolute(s)
        let hasUNC = !hasDrive && s.hasPrefix("//")
        let hasRoot = !hasDrive && !hasUNC && s.hasPrefix("/")
        guard hasDrive || hasUNC || hasRoot else { return s }

        let prefix: String
        let body: String
        if hasDrive {
            prefix = String(s.prefix(2)) + "/"
            body = String(s.dropFirst(2))
        } else if hasUNC {
            prefix = "//"
            body = String(s.dropFirst(2))
        } else {
            prefix = "/"
            body = String(s.dropFirst(1))
        }
        let hadTrailingSlash = body.hasSuffix("/") && body.count > 1
        let floor = hasUNC ? 2 : 0
        var parts: [String] = []
        for segment in body.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if parts.count > floor { parts.removeLast() }
                continue
            }
            parts.append(String(segment))
        }
        var out = prefix + parts.joined(separator: "/")
        if hadTrailingSlash && !out.hasSuffix("/") { out += "/" }
        return out
    }

    private static func isWindowsAbsolute(_ p: String) -> Bool {
        guard p.count >= 3, p.first?.isLetter == true, p[p.index(after: p.startIndex)] == ":" else { return false }
        let sep = p[p.index(p.startIndex, offsetBy: 2)]
        return sep == "/" || sep == "\\"
    }
}

// MARK: - Message Interaction Environment

enum WorkspacePreviewKind: Equatable {
    case text, image, pdf, media, document, archive
    static func classify(_ path: String) -> WorkspacePreviewKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "webp", "gif", "bmp", "heic", "heif", "tif", "tiff", "svg"].contains(ext) { return .image }
        if ext == "pdf" { return .pdf }
        if ["mp4", "mov", "m4v", "webm", "mkv", "mp3", "wav", "m4a", "aac", "ogg"].contains(ext) { return .media }
        if ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf"].contains(ext) { return .document }
        if [
            "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "zst",
            "deb", "rpm", "pkg", "apk", "aab", "ipa", "msi", "exe", "dmg", "iso",
            "dll", "so", "dylib", "o", "a", "bin", "wasm", "jar", "class", "pyc",
            "sqlite", "db", "woff", "woff2", "ttf", "otf", "eot",
        ].contains(ext) { return .archive }
        return .text
    }
}

enum AssistantPaths {
    struct Match: Equatable { let path: String; let lineStart: Int?; let lineEnd: Int? }
    private struct ScannedMatch { let match: Match; let range: NSRange }
    private struct MarkdownLinkSpan {
        let fullRange: NSRange
        let destinationRange: NSRange
        let destination: String
        let isImage: Bool
    }
    private struct Edit { let range: NSRange; let replacement: String }
    private static let scheme = "codeg-path"
    private static let boundary = #"(?=$|[\s，。；;、`\)])"#
    private static let lineSuffix = #"(?:#L(\d+)(?:-L?(\d+))?)?"#
    private static let pattern = [
        #"(?:[A-Za-z]:[\\/]|/(?!/)|\.{1,2}/)[^\n`<>"'，。；;()\[\]]*[\\/](?=$|[\s，。；;、`\)])"#,
        #"(?:[A-Za-z]:[\\/]|/(?!/)|\.{1,2}/)[^\n`<>"'，。；;()\[\]]*?\.(?:[A-Za-z][A-Za-z0-9]{0,11})"# + lineSuffix + boundary,
        #"(?:[A-Za-z0-9_.-]+/)+[^\n`<>"'，。；;()\[\]]*?\.(?:[A-Za-z][A-Za-z0-9]{0,11})"# + lineSuffix + boundary,
        #"[^\s`<>"'，。；;()\[\]/]+\.(?:[A-Za-z][A-Za-z0-9]{0,11})"# + lineSuffix + boundary
    ].joined(separator: "|")
    private static let webSuffixes: Set<String> = [
        "com", "net", "org", "io", "dev", "ai", "app", "co", "cn",
        "me", "xyz", "info", "edu", "gov", "uk", "de", "jp", "kr", "tw", "hk"
    ]

    static func parse(_ url: URL) -> FileLinkTarget? {
        guard let scheme = url.scheme?.lowercased() else {
            let path = url.path
            guard !path.isEmpty, !path.hasPrefix("#") else { return nil }
            return FileLinkTarget.make(rawURL: url, rawPath: path, fragment: url.fragment)
        }
        if scheme == Self.scheme {
            let host = url.host?.lowercased() ?? ""
            if host == "relative" || host == "home" || host == "unc" {
                guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      let raw = components.queryItems?.first(where: { $0.name == "p" })?.value else { return nil }
                let path: String
                if host == "home" { path = "~/" + raw }
                else if host == "unc" { path = "//" + raw }
                else { path = raw }
                return FileLinkTarget.make(rawURL: url, rawPath: path, fragment: url.fragment)
            }
            let abs = url.absoluteString
            if abs.lowercased().hasPrefix("\(Self.scheme):") {
                let raw = "file:" + String(abs.dropFirst(Self.scheme.count + 1))
                return FileLinkTarget.parse(URL(string: raw) ?? url)
            }
            return nil
        }
        if scheme == "file" {
            if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
                return FileLinkTarget.make(rawURL: url, rawPath: "//" + host + url.path, fragment: url.fragment)
            }
            return FileLinkTarget.parse(url)
        }
        if scheme.count == 1, let first = scheme.first, first.isLetter {
            return FileLinkTarget.parse(url)
        }
        return nil
    }

    static func matches(in source: String) -> [Match] {
        scan(source, excluding: []).map(\.match)
    }

    private static func scan(_ source: String, excluding: [NSRange]) -> [ScannedMatch] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = source as NSString
        var directory: String?
        var results: [ScannedMatch] = []
        for result in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            if excluding.contains(where: { NSIntersectionRange($0, result.range).length > 0 }) { continue }
            let rawMatch = ns.substring(with: result.range)
            let startUTF16 = result.range.location
            if startUTF16 > 0 {
                let previous = ns.substring(with: NSRange(location: startUTF16 - 1, length: 1))
                if previous == "/" || previous == ":" || previous == "@" || previous.rangeOfCharacter(from: .alphanumerics) != nil { continue }
            }
            var raw = rawMatch.replacingOccurrences(of: "\\", with: "/")
            var start: Int?
            var end: Int?
            if let suffix = raw.range(of: #"#L(\d+)(?:-L?(\d+))?$"#, options: .regularExpression) {
                let values = raw[suffix].dropFirst(2).split(separator: "-").compactMap { Int($0.replacingOccurrences(of: "L", with: "")) }
                start = values.first
                end = values.count > 1 ? values[1] : nil
                raw.removeSubrange(suffix)
            }
            raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,，。；;"))
            if !raw.contains("/"), let directory {
                raw = directory.hasSuffix("/") ? directory + raw : directory + "/" + raw
            } else if raw.hasSuffix("/") {
                directory = raw
            } else if raw.contains("/") {
                let parent = (raw as NSString).deletingLastPathComponent
                directory = parent.isEmpty ? nil : parent + "/"
            }
            results.append(ScannedMatch(match: Match(path: raw, lineStart: start, lineEnd: end), range: result.range))
        }
        return results
    }

    static func markdown(_ source: String) -> String {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        var inFence = false
        let result = lines.map { line -> String in
            let text = String(line)
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                return text
            }
            if inFence { return text }
            return linkLine(text)
        }
        return result.joined(separator: "\n")
    }

    private static let inlineCode = try! NSRegularExpression(pattern: #"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let webToken = try! NSRegularExpression(
        pattern: #"(?i)(?<![a-z0-9_.@/\\:-])(?:https?://[^\s`<>\"，。；、！？]+|(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:[/?#][^\s`<>\"，。；、！？]*)?)(?![a-z0-9_-])"#
    )

    private static func webLink(_ value: String) -> String? {
        let explicit = value.lowercased().hasPrefix("http://") || value.lowercased().hasPrefix("https://")
        let address = explicit ? value : "https://" + value
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, explicit || isWebHost(host) else { return nil }
        if explicit { return "<\(url.absoluteString)>" }
        return "[\(value)](\(url.absoluteString))"
    }

    private static func linkLine(_ source: String) -> String {
        let spans = markdownLinkSpans(in: source)
        let ns = source as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var exclusions = spans.map(\.fullRange)
        var edits: [Edit] = []
        func excluded(_ range: NSRange) -> Bool {
            exclusions.contains { NSIntersectionRange($0, range).length > 0 }
        }

        // A complete URL or path is actionable. Never insert Markdown into a command.
        var protectedCode: [NSRange] = []
        for code in inlineCode.matches(in: source, range: whole) {
            let body = code.range(at: 2)
            let value = ns.substring(with: body)
            if !excluded(code.range), webToken.firstMatch(in: value, range: NSRange(location: 0, length: body.length))?.range.length == body.length,
               let link = webLink(value) {
                edits.append(Edit(range: code.range, replacement: link))
            } else if code.range(at: 1).length == 1, !excluded(code.range),
                      scan(value, excluding: []).first?.range == NSRange(location: 0, length: body.length) {
                continue
            }
            protectedCode.append(code.range)
        }
        exclusions += protectedCode
        for token in webToken.matches(in: source, range: whole) where !excluded(token.range) {
            let value = ns.substring(with: token.range)
            // MarkdownUI already autolinks plain HTTP(S); keep file scanning away from the URL.
            if value.contains("://") {
                exclusions.append(token.range)
            } else if let link = webLink(value) {
                exclusions.append(token.range)
                edits.append(Edit(range: token.range, replacement: link))
            }
        }
        for span in spans where !span.isImage && !protectedCode.contains(where: { NSIntersectionRange($0, span.destinationRange).length > 0 }) {
            if let url = destinationURL(span.destination) {
                edits.append(Edit(range: span.destinationRange, replacement: url))
            }
        }

        for item in scan(source, excluding: exclusions) {
            var range = item.range
            if range.location > 0,
               ns.substring(with: NSRange(location: range.location - 1, length: 1)) == "`",
               range.location + range.length < ns.length,
               ns.substring(with: NSRange(location: range.location + range.length, length: 1)) == "`" {
                range = NSRange(location: range.location - 1, length: range.length + 2)
            }
            if edits.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) { continue }
            if exclusions.contains(where: { NSIntersectionRange($0, range).length > 0 }) { continue }
            let rawText = ns.substring(with: range)
            let label = rawText.hasPrefix("`") && rawText.hasSuffix("`") ? String(rawText.dropFirst().dropLast()) : rawText
            let url = fileURL(path: item.match.path, lineStart: item.match.lineStart, lineEnd: item.match.lineEnd)
            edits.append(Edit(range: range, replacement: "[\(label)](\(url))"))
        }

        guard !edits.isEmpty else { return source }
        let mutable = NSMutableString(string: source)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            mutable.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return mutable as String
    }

    private static func markdownLinkSpans(in source: String) -> [MarkdownLinkSpan] {
        let ns = source as NSString
        let len = ns.length
        var spans: [MarkdownLinkSpan] = []
        var i = 0
        while i < len {
            let c = ns.character(at: i)
            var isImage = false
            var bracket = i
            if c == 0x21, i + 1 < len, ns.character(at: i + 1) == 0x5B {
                isImage = true
                bracket = i + 1
            } else if c != 0x5B {
                i += 1
                continue
            }
            guard let closeBracket = matchClosing(ns, open: bracket, openChar: 0x5B, closeChar: 0x5D),
                  closeBracket + 1 < len,
                  ns.character(at: closeBracket + 1) == 0x28,
                  let closeParen = matchClosing(ns, open: closeBracket + 1, openChar: 0x28, closeChar: 0x29) else {
                i += 1
                continue
            }
            var destRange = NSRange(location: closeBracket + 2, length: closeParen - closeBracket - 2)
            let rawDest = ns.substring(with: destRange)
            let trimmed = rawDest.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, let rangeInRaw = rawDest.range(of: trimmed) {
                let loc = destRange.location + rawDest.utf16.distance(from: rawDest.startIndex, to: rangeInRaw.lowerBound)
                destRange = NSRange(location: loc, length: trimmed.utf16.count)
            }
            spans.append(MarkdownLinkSpan(
                fullRange: NSRange(location: i, length: closeParen - i + 1),
                destinationRange: destRange,
                destination: trimmed,
                isImage: isImage
            ))
            i = closeParen + 1
        }
        return spans
    }

    private static func matchClosing(_ ns: NSString, open: Int, openChar: unichar, closeChar: unichar) -> Int? {
        var depth = 0
        var i = open
        while i < ns.length {
            let ch = ns.character(at: i)
            if ch == 0x5C { i += 2; continue }
            if ch == openChar { depth += 1 }
            else if ch == closeChar {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    private static func destinationURL(_ raw: String) -> String? {
        var dest = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty, !dest.hasPrefix("#") else { return nil }
        if dest.hasPrefix("<"), dest.hasSuffix(">") {
            dest = String(dest.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        } else {
            dest = stripTitle(dest)
        }
        guard !dest.isEmpty else { return nil }
        if dest.lowercased().hasPrefix("file://") {
            guard let components = URLComponents(string: dest) else { return nil }
            let path: String
            if let host = components.host, !host.isEmpty, host.lowercased() != "localhost" {
                path = "//" + host + components.path
            } else {
                path = components.path
            }
            let decoded = path.removingPercentEncoding ?? path
            return fileURL(path: decoded, fragment: components.fragment)
        }
        if dest.lowercased().hasPrefix("\(scheme):") { return nil }
        if dest.hasPrefix("//") { return nil }
        if !isWindowsAbsolute(dest), dest.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil {
            return nil
        }
        var base = dest
        var fragment: String? = nil
        if let hash = base.firstIndex(of: "#") {
            fragment = String(base[base.index(after: hash)...])
            base = String(base[..<hash])
        }
        let decoded = base.removingPercentEncoding ?? base
        guard isLocalPath(decoded) else { return nil }
        return fileURL(path: decoded, fragment: fragment)
    }

    private static func stripTitle(_ raw: String) -> String {
        guard let range = raw.range(of: #"\s+(?:"[^"]*"|'[^']*')\s*$"#, options: .regularExpression) else { return raw }
        return String(raw[..<range.lowerBound])
    }

    private static func isLocalPath(_ raw: String) -> Bool {
        if raw.hasPrefix("\\\\") { return true }
        let p = raw.replacingOccurrences(of: "\\", with: "/")
        if p.isEmpty || p.hasPrefix("//") { return false }
        if p.hasPrefix("~/") { return p.count > 2 }
        if p.hasPrefix("/") { return true }
        if isWindowsAbsolute(raw) { return true }
        if p.hasPrefix("./") || p.hasPrefix("../") { return true }
        let first = p.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if isWebHost(first) { return false }
        if p.contains("/") { return true }
        return isFileName(p)
    }

    private static func isWebHost(_ segment: String) -> Bool {
        let host = segment.lowercased()
        if host.isEmpty { return false }
        if host == "localhost" || host.hasPrefix("www.") { return true }
        if host.range(of: #"^\d{1,3}(?:\.\d{1,3}){3}$"#, options: .regularExpression) != nil { return true }
        guard host.first != ".", let dot = host.lastIndex(of: ".") else { return false }
        return webSuffixes.contains(String(host[host.index(after: dot)...]))
    }

    private static func isFileName(_ name: String) -> Bool {
        guard !name.isEmpty, !isWebHost(name) else { return false }
        if name.hasPrefix("."), !name.hasPrefix(".."), name.count > 1 { return true }
        if name.range(of: #"\.[A-Za-z0-9]*[A-Za-z][A-Za-z0-9]*$"#, options: .regularExpression) != nil { return true }
        return ["DOCKERFILE", "MAKEFILE", "JUSTFILE", "README", "LICENSE", "CHANGELOG", "PROCFILE", "GEMFILE"].contains(name.uppercased())
    }

    private static func isWindowsAbsolute(_ p: String) -> Bool {
        guard p.count >= 3, p.first?.isLetter == true, p[p.index(after: p.startIndex)] == ":" else { return false }
        let sep = p[p.index(p.startIndex, offsetBy: 2)]
        return sep == "/" || sep == "\\"
    }

    private static func fileURL(path raw: String, lineStart: Int?, lineEnd: Int?) -> String {
        var fragment: String? = nil
        if let start = lineStart {
            fragment = lineEnd.map { "L\(start)-L\($0)" } ?? "L\(start)"
        }
        return fileURL(path: raw, fragment: fragment)
    }

    private static func fileURL(path raw: String, fragment: String?) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let kind: String
        let body: String
        if normalized.hasPrefix("//") {
            kind = "unc"; body = String(normalized.dropFirst(2))
        } else if normalized.hasPrefix("~/") {
            kind = "home"; body = String(normalized.dropFirst(2))
        } else if normalized.hasPrefix("/") {
            kind = "abs"; body = normalized
        } else if isWindowsAbsolute(normalized) {
            kind = "abs"; body = normalized
        } else {
            kind = "relative"; body = normalized
        }
        var url: String
        if kind == "abs" {
            var allowed = CharacterSet.urlPathAllowed
            allowed.insert(":")
            let encoded = body.addingPercentEncoding(withAllowedCharacters: allowed) ?? body
            url = "\(scheme)://" + (body.hasPrefix("/") ? "" : "/") + encoded
        } else {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+#?")
            let encoded = body.addingPercentEncoding(withAllowedCharacters: allowed) ?? body
            url = "\(scheme)://\(kind)?p=\(encoded)"
        }
        if let fragment, !fragment.isEmpty {
            let encoded = fragment.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? fragment
            url += "#" + encoded
        }
        return url
    }
}

struct ImageGalleryPayload: Identifiable {
    let id = UUID()
    let images: [UIImage]
    let titles: [String]
    let initialIndex: Int
    var origin: PhotoOrigin?
}

struct MessageInteractionActions {
    var onQuote: ((String) -> Void)?
    var onAsk: ((String) -> Void)?
    var onSelectText: ((String) -> Void)?
    var onOpenFile: ((FileLinkTarget) -> Void)?
    var onOpenImages: ((ImageGalleryPayload) -> Void)?
    var onCheckMessage: ((_ message: String, _ asked: String?, _ quote: String?) -> Void)?
    var onOpenCheckDetail: ((_ check: MessageCheckView, _ message: String, _ asked: String?) -> Void)?
    var onForkTurn: ((_ turnId: String) -> Void)?
    var onRewindTurn: ((_ turnId: String) -> Void)?
    var onJumpToTurn: ((_ turnId: String) -> Void)?
    var isForkBusy: Bool = false
    var isCheckingBusy: Bool = false
}

private struct MessageInteractionActionsKey: EnvironmentKey {
    static let defaultValue = MessageInteractionActions()
}

extension EnvironmentValues {
    var messageActions: MessageInteractionActions {
        get { self[MessageInteractionActionsKey.self] }
        set { self[MessageInteractionActionsKey.self] = newValue }
    }
}

// MARK: - Native Free Text Selection Tool + Codeg Action Bubble

struct TextSelectionToolSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let rawText: String
    var onQuote: (String) -> Void
    var onAskSubmit: (_ excerpt: String, _ question: String) -> Void
    var onCheckSelection: ((_ quote: String?) -> Void)? = nil

    @State private var showRawMarkdown = false
    @State private var selectedText = ""
    @State private var isAsking = false
    @State private var askQuestion = ""
    @State private var toastMessage: String?
    @State private var sharePayload: ShareTextItem?

    private var displayText: String {
        showRawMarkdown ? rawText : Self.readablePlainText(rawText)
    }

    private static let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^\)]+\)"#)
    private static let imageRegex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^\)]+\)"#)
    private static let headingRegex = try? NSRegularExpression(pattern: #"(?m)^\s{0,3}#{1,6}\s+"#)
    private static let fenceRegex = try? NSRegularExpression(pattern: #"(?m)^```[a-zA-Z0-9_-]*\s*$"#)

    private static func readablePlainText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if let r = imageRegex {
            text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "$1")
        }
        if let r = linkRegex {
            text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "$1")
        }
        if let r = headingRegex {
            text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
        }
        if let r = fenceRegex {
            text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
        }
        text = text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
            .replacingOccurrences(of: "`", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveTargetText: String {
        let sel = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        return sel.isEmpty ? displayText : sel
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Status hint banner
                HStack(spacing: 8) {
                    Image(systemName: selectedText.isEmpty ? "text.cursor" : "selection.pin.in.out")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text(selectedText.isEmpty ? "长按任意文字并拖动蓝点自由选词，或直接操作全文" : "已选中 \(selectedText.count) 个字符")
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if let toastMessage {
                        Text(toastMessage)
                            .font(CodegTheme.micro.weight(.semibold))
                            .foregroundStyle(palette.success)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(palette.surface)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.border).frame(height: 0.5)
                }

                // Real UIKit selectable text view with custom edit menu actions
                SelectableTextViewRepresentable(
                    text: displayText,
                    textColor: UIColor(palette.text),
                    tintColor: UIColor(palette.accent),
                    isMonospace: showRawMarkdown,
                    isTtsAvailable: model.isTtsAvailable,
                    onSelectionChanged: { sel in
                        selectedText = sel
                    },
                    onQuoteAction: { sel in
                        performQuote(sel)
                    },
                    onAskAction: { sel in
                        selectedText = sel
                        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                            isAsking = true
                        }
                    },
                    onSpeakAction: { sel in
                        performSpeak(sel)
                    }
                )
                .background(palette.background)

                // Floating Codeg Selection Action Bubble (mirrors web SelectionActionBubble)
                selectionActionBar
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("选择文字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(showRawMarkdown ? "纯文本" : "源码") {
                        showRawMarkdown.toggle()
                        selectedText = ""
                    }
                    .font(CodegTheme.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .sheet(item: $sharePayload) { item in
                ShareActivitySheet(text: item.text)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var selectionActionBar: some View {
        VStack(spacing: 8) {
            if isAsking {
                HStack(spacing: 8) {
                    TextField("针对选中内容提问…", text: $askQuestion, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.6))

                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            isAsking = false
                            askQuestion = ""
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 34, height: 34)
                            .background(palette.elevated, in: Circle())
                    }
                    .buttonStyle(CodegButtonStyle())

                    let canSubmit = !askQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        let q = askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty else { return }
                        onAskSubmit(effectiveTargetText, q)
                        dismiss()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(palette.sendForeground)
                            .frame(width: 34, height: 34)
                            .background(palette.accent, in: Circle())
                            .opacity(canSubmit ? 1 : 0.35)
                    }
                    .buttonStyle(CodegButtonStyle())
                    .disabled(!canSubmit)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        actionPill(icon: "doc.on.doc", title: selectedText.isEmpty ? "复制全文" : "复制") {
                            UIPasteboard.general.string = effectiveTargetText
                            flashToast("已复制")
                        }
                        actionPill(icon: "text.quote", title: "引用", accent: true) {
                            performQuote(effectiveTargetText)
                        }
                        actionPill(icon: "questionmark.circle", title: "旁问", accent: true) {
                            withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
                                isAsking = true
                            }
                        }
                        if let onCheckSelection {
                            actionPill(icon: "checkmark.shield", title: "核查", accent: true) {
                                let sel = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                                onCheckSelection(sel.isEmpty ? nil : sel)
                                dismiss()
                            }
                        }
                        if model.isTtsAvailable {
                            actionPill(icon: "speaker.wave.2", title: "朗读") {
                                performSpeak(effectiveTargetText)
                            }
                        }
                        actionPill(icon: "square.and.arrow.up", title: "分享") {
                            sharePayload = ShareTextItem(text: effectiveTargetText)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    private func actionPill(icon: String, title: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(accent ? palette.accent : palette.text)
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(accent ? palette.accentSoft : palette.elevated, in: Capsule())
            .overlay(Capsule().stroke(accent ? palette.accent.opacity(0.35) : palette.border, lineWidth: 0.6))
        }
        .buttonStyle(CodegButtonStyle())
    }

    private func performQuote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onQuote(trimmed)
        dismiss()
    }

    private func performSpeak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.speak(trimmed, turnId: nil)
        flashToast("开始朗读")
    }

    private func flashToast(_ msg: String) {
        withAnimation { toastMessage = msg }
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            withAnimation {
                if toastMessage == msg { toastMessage = nil }
            }
        }
    }
}

struct ShareTextItem: Identifiable {
    let id = UUID()
    let text: String
}

struct ShareActivitySheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ShareURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareFileActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Quick Quote Ask Sheet (Long-press -> 旁问)

struct QuickQuoteAskSheet: View {
    @Environment(\.codegPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let excerpt: String
    var onSubmit: (_ question: String) -> Void

    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("引用内容", systemImage: "text.quote")
                        .font(CodegTheme.micro.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Text(CodegPlainText.cleanSummary(excerpt, maxChars: 240))
                        .font(CodegTheme.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(4)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.border, lineWidth: 0.5))

                TextField("输入你想旁问的问题…", text: $question, axis: .vertical)
                    .lineLimit(3...6)
                    .focused($focused)
                    .font(CodegTheme.body)
                    .foregroundStyle(palette.text)
                    .padding(12)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(palette.borderStrong, lineWidth: 0.6))

                Spacer()
            }
            .padding(16)
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("针对消息旁问")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty else { return }
                        onSubmit(q)
                        dismiss()
                    }
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Selectable UITextView with Custom iOS Edit Menu

private final class CodegSelectableTextView: UITextView {
    var isTtsAvailable = false
    var onQuoteSelection: ((String) -> Void)?
    var onAskSelection: ((String) -> Void)?
    var onSpeakSelection: ((String) -> Void)?

    private var currentSelectedString: String {
        guard let range = selectedTextRange, let s = text(in: range) else { return "" }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    override func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let selected = (text(in: textRange) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else { return UIMenu(children: suggestedActions) }

        var custom: [UIAction] = [
            UIAction(title: "引用", image: UIImage(systemName: "text.quote")) { [weak self] _ in
                self?.onQuoteSelection?(selected)
            },
            UIAction(title: "旁问", image: UIImage(systemName: "questionmark.circle")) { [weak self] _ in
                self?.onAskSelection?(selected)
            },
        ]
        if isTtsAvailable {
            custom.append(
                UIAction(title: "朗读", image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
                    self?.onSpeakSelection?(selected)
                }
            )
        }
        return UIMenu(children: custom + suggestedActions)
    }
}

private struct SelectableTextViewRepresentable: UIViewRepresentable {
    let text: String
    let textColor: UIColor
    let tintColor: UIColor
    let isMonospace: Bool
    let isTtsAvailable: Bool
    let onSelectionChanged: (String) -> Void
    let onQuoteAction: (String) -> Void
    let onAskAction: (String) -> Void
    let onSpeakAction: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectionChanged: onSelectionChanged)
    }

    func makeUIView(context: Context) -> CodegSelectableTextView {
        let tv = CodegSelectableTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        tv.alwaysBounceVertical = true
        tv.delegate = context.coordinator
        applyStyle(to: tv)
        return tv
    }

    func updateUIView(_ tv: CodegSelectableTextView, context: Context) {
        context.coordinator.onSelectionChanged = onSelectionChanged
        tv.isTtsAvailable = isTtsAvailable
        tv.onQuoteSelection = onQuoteAction
        tv.onAskSelection = onAskAction
        tv.onSpeakSelection = onSpeakAction
        if tv.text != text {
            tv.text = text
        }
        applyStyle(to: tv)
    }

    private func applyStyle(to tv: CodegSelectableTextView) {
        tv.tintColor = tintColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        let font: UIFont = isMonospace
            ? .monospacedSystemFont(ofSize: 13.5, weight: .regular)
            : .systemFont(ofSize: 16, weight: .regular)
        let selectedRange = tv.selectedRange
        tv.typingAttributes = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]
        tv.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )
        if selectedRange.location + selectedRange.length <= (text as NSString).length {
            tv.selectedRange = selectedRange
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onSelectionChanged: (String) -> Void

        init(onSelectionChanged: @escaping (String) -> Void) {
            self.onSelectionChanged = onSelectionChanged
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let range = textView.selectedTextRange, let sel = textView.text(in: range) else {
                onSelectionChanged("")
                return
            }
            onSelectionChanged(sel)
        }
    }
}
