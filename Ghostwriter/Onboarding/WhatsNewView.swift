import Input
import SwiftUI

enum WhatsNew {
    /// Bump when the window announces something new; users who saw an older one see it once more.
    static let release = "1.4"
}

struct WhatsNewView: View {
    let openSettings: () -> Void
    let close: () -> Void

    @Environment(Preferences.self) private var preferences

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What's new")
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.2)
                .padding(.bottom, 16)

            ProofreadSpecimen(tapKey: preferences.proofreadTapKey.displayName)
                .padding(.bottom, 12)
            Text("Proofread with a tap")
                .font(.system(size: 14, weight: .semibold))
            Text("Tap \(preferences.proofreadTapKey.displayName) to fix the text before the caret. Tap again to undo.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            VStack(spacing: 0) {
                WhatsNewRow(title: "Fixes sit on the words", detail: "Tab applies, Esc dismisses. Esc also undoes an automatic fix.") {
                    FixSpecimen()
                }
                Divider()
                WhatsNewRow(title: "Emoji in a row", detail: "Type : and a name. Arrows choose, Tab inserts.") {
                    EmojiSpecimen()
                }
                Divider()
                WhatsNewRow(title: "Selection actions, labelled", detail: "Number keys still run them.") {
                    ToolbarSpecimen()
                }
            }
            .padding(.top, 20)

            HStack {
                Spacer()
                Button("Open Settings", action: openSettings)
                Button("Continue", action: close)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .padding(.top, 20)
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(Specimen.ground)
    }
}

private struct WhatsNewRow<Specimen: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let specimen: Specimen

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            specimen
                .frame(width: 168, height: 64)
                .background(SpecimenSurface())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
    }
}

/// Colours and shapes of the chrome drawn at the caret, so each specimen looks like the real thing.
private enum Specimen {
    static let ground = dynamic(light: NSColor(white: 0.965, alpha: 1), dark: NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1))
    static let page = dynamic(light: .white, dark: NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1))
    static let chrome = dynamic(light: .white, dark: NSColor(srgbRed: 0.227, green: 0.227, blue: 0.235, alpha: 1))
    static let hairline = dynamic(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.14))
    static let keycapFill = dynamic(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.10))
    static let changedInk = dynamic(light: NSColor(srgbRed: 0.102, green: 0.498, blue: 0.220, alpha: 1), dark: .systemGreen)
    static let changedFill = Color(nsColor: .systemGreen).opacity(0.16)
    static let selectedFill = Color.accentColor.opacity(0.16)
    static let selectedRing = Color.accentColor.opacity(0.45)

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

private struct SpecimenSurface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Specimen.page)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Specimen.hairline, lineWidth: 0.5))
    }
}

private struct ChromeSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Specimen.chrome))
            .overlay(shape.strokeBorder(Specimen.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.14), radius: 7, y: 4)
    }
}

private struct Keycap: View {
    let key: String

    var body: some View {
        Text(key)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(RoundedRectangle(cornerRadius: 4).fill(Specimen.keycapFill))
    }
}

private nonisolated struct Wave: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let period: CGFloat = 6
        let amplitude: CGFloat = 1.2
        var x = rect.minX
        var up = true
        path.move(to: CGPoint(x: x, y: rect.midY))
        while x < rect.maxX {
            let next = min(x + period / 2, rect.maxX)
            let control = CGPoint(x: (x + next) / 2, y: rect.midY + (up ? -amplitude : amplitude) * 2)
            path.addQuadCurve(to: CGPoint(x: next, y: rect.midY), control: control)
            up.toggle()
            x = next
        }
        return path
    }
}

/// A sentence with its fixed words in green, under the badge a proofread leaves.
private struct ProofreadSpecimen: View {
    let tapKey: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                Text("I'll send ")
                changed("their")
                Text(" notes ")
                changed("tomorrow")
                Text(" once ")
                changed("it's")
                Text(" done.")
            }
            .font(.system(size: 15))
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                Text("3 fixed").foregroundStyle(.primary)
                Rectangle().fill(Specimen.hairline).frame(width: 1, height: 12)
                Text("undo").foregroundStyle(.tertiary)
                Keycap(key: tapKey.lowercased())
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .modifier(ChromeSurface(radius: 6))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SpecimenSurface())
    }

    private func changed(_ word: String) -> some View {
        Text(word)
            .padding(.horizontal, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(Specimen.changedFill))
            .overlay(alignment: .bottom) {
                Capsule().fill(Color(nsColor: .systemGreen)).frame(height: 2).offset(y: 1)
            }
    }
}

private struct FixSpecimen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text("I saw ")
                Text("teh")
                    .overlay(alignment: .bottom) {
                        Wave().stroke(Color(nsColor: .systemRed), lineWidth: 1.2).frame(height: 6).offset(y: 4)
                    }
                Text(" cat")
            }
            .font(.system(size: 13))
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    Text("I saw ")
                    Text("the").fontWeight(.bold).foregroundStyle(Specimen.changedInk)
                    Text(" cat")
                }
                Keycap(key: "tab")
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .modifier(ChromeSurface(radius: 7))
        }
    }
}

private struct EmojiSpecimen: View {
    private let emoji = ["🔥", "🚒", "🎆", "🧯"]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                ForEach(Array(emoji.enumerated()), id: \.offset) { index, glyph in
                    Text(glyph)
                        .font(.system(size: 15))
                        .frame(width: 24, height: 24)
                        .background {
                            if index == 0 {
                                RoundedRectangle(cornerRadius: 6).fill(Specimen.selectedFill)
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Specimen.selectedRing))
                            }
                        }
                }
            }
            HStack(spacing: 0) {
                Text(":")
                Text("fi").fontWeight(.semibold).foregroundStyle(.primary)
                Text("re:")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .padding(.leading, 4)
        }
        .padding(3)
        .modifier(ChromeSurface(radius: 9))
    }
}

private struct ToolbarSpecimen: View {
    var body: some View {
        HStack(spacing: 1) {
            ForEach(["Rephrase", "Fix", "Shorten"], id: \.self) { title in
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(title == "Fix" ? Color.primary.opacity(0.07) : .clear))
            }
        }
        .padding(2)
        .modifier(ChromeSurface(radius: 8))
    }
}
