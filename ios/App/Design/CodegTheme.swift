import MarkdownUI
import SwiftUI
import UIKit

enum CodegTheme {
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s24: CGFloat = 24

    static let radiusBubble: CGFloat = 18
    static let radiusCard: CGFloat = 14
    static let radiusInput: CGFloat = 22
    static let radiusSheet: CGFloat = 16

    /// Dynamic Type sizes. Defaults sit next to the 16 / 13 / 12 / 14 spec.
    static let body = Font.system(.body)
    static let secondary = Font.system(.footnote)
    static let caption = Font.system(.caption)
    static let code = Font.system(.footnote, design: .monospaced)

    static let background = dynamic(light: 0xF8FAFC, dark: 0x0F172A)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x1B2336)
    static let surfaceElevated = dynamic(light: 0xF1F5F9, dark: 0x232B3D)
    static let muted = dynamic(light: 0xF1F5F9, dark: 0x272F42)
    static let border = dynamic(light: 0xCBD5E1, dark: 0x334155)
    static let text = dynamic(light: 0x0F172A, dark: 0xF8FAFC)
    static let textSecondary = dynamic(light: 0x64748B, dark: 0x94A3B8)
    static let accent = dynamic(light: 0x16A34A, dark: 0x22C55E)
    static let info = dynamic(light: 0x2563EB, dark: 0x60A5FA)
    static let destructive = dynamic(light: 0xDC2626, dark: 0xEF4444)
    static let warning = dynamic(light: 0xD97706, dark: 0xF59E0B)
    static let userBubble = SwiftUI.Color(hex: 0x2563EB)

    static func Color(hex: UInt32) -> SwiftUI.Color {
        SwiftUI.Color(hex: hex)
    }

    static func phaseColor(_ phase: ShellPhase) -> SwiftUI.Color {
        switch phase {
        case .online:
            return accent
        case .connecting, .recovering:
            return warning
        case .failed:
            return destructive
        case .idle:
            return textSecondary
        }
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> SwiftUI.Color {
        SwiftUI.Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(hex: hex)
        })
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        let value = hex & 0xFFFFFF
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

private extension SwiftUI.Color {
    init(hex: UInt32) {
        let value = hex & 0xFFFFFF
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

struct CodegButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension Theme {
    static let codeg = Theme()
        .text {
            ForegroundColor(CodegTheme.text)
            FontSize(16)
        }
        .strong {
            FontWeight(.semibold)
        }
        .link {
            ForegroundColor(CodegTheme.info)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(14)
            BackgroundColor(CodegTheme.muted)
        }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: 8, bottom: 4)
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(24)
                    ForegroundColor(CodegTheme.text)
                }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: 8, bottom: 4)
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(20)
                    ForegroundColor(CodegTheme.text)
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: 6, bottom: 4)
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(18)
                    ForegroundColor(CodegTheme.text)
                }
        }
        .paragraph { configuration in
            configuration.label
                .relativeLineSpacing(.em(0.2))
                .markdownMargin(top: 0, bottom: 8)
        }
        .blockquote { configuration in
            configuration.label
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(CodegTheme.border)
                        .frame(width: 3)
                }
                .markdownMargin(top: 4, bottom: 8)
        }
        .codeBlock { configuration in
            VStack(alignment: .leading, spacing: 0) {
                if let language = configuration.language, !language.isEmpty {
                    Text(language)
                        .font(CodegTheme.caption)
                        .foregroundStyle(CodegTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    configuration.label
                        .fixedSize(horizontal: false, vertical: true)
                        .markdownTextStyle {
                            FontFamilyVariant(.monospaced)
                            FontSize(14)
                            ForegroundColor(CodegTheme.text)
                        }
                        .padding(10)
                }
            }
            .background(CodegTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .markdownMargin(top: 4, bottom: 8)
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: 2, bottom: 2)
        }
        .thematicBreak {
            Rectangle()
                .fill(CodegTheme.border)
                .frame(height: 1)
                .markdownMargin(top: 8, bottom: 8)
        }
}

struct MarkdownText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Markdown(text)
            .markdownTheme(.codeg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}
