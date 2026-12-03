import Overlay
import SwiftUI

/// A window of pages stepped through with Next, Back and the dots. Return goes on, Esc closes.
enum TourLayout {
    static let width: CGFloat = 560
    static let pageHeight: CGFloat = 366
    static let stageHeight: CGFloat = 280
    static let titlebarHeight: CGFloat = 28
}

struct TourView<Page: View>: View {
    let pageCount: Int
    let close: () -> Void
    @ViewBuilder let page: (Int) -> Page

    @State private var index = 0
    @State private var forward = true

    var body: some View {
        VStack(spacing: 0) {
            page(index)
                .id(index)
                .transition(.asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
                ))
                .frame(width: TourLayout.width, height: TourLayout.pageHeight, alignment: .top)
                .clipped()
                .background(alignment: .top) { TourBackdrop().frame(height: TourLayout.stageHeight) }
            TourFooter(index: index, count: pageCount, show: show, close: close)
        }
        .frame(width: TourLayout.width)
        .ignoresSafeArea()
    }

    private func show(_ target: Int) {
        guard target != index, (0..<pageCount).contains(target) else { return }
        forward = target > index
        Task { withAnimation(.smooth(duration: 0.35)) { index = target } }
    }
}

private struct TourFooter: View {
    let index: Int
    let count: Int
    let show: (Int) -> Void
    let close: () -> Void

    private var isLast: Bool { index == count - 1 }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if index == 0 {
                    Button("Skip", action: close)
                } else {
                    Button("Back") { show(index - 1) }
                }
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)

            if count > 1 {
                PageDots(index: index, count: count, show: show)
            }

            Button(isLast ? "Done" : "Next") { isLast ? close() : show(index + 1) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .background {
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

private struct PageDots: View {
    let index: Int
    let count: Int
    let show: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { dot in
                Button { show(dot) } label: {
                    Circle()
                        .fill(dot == index ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                        .frame(width: 7, height: 7)
                        .padding(3)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Page \(dot + 1) of \(count)")
            }
        }
    }
}

/// A feature: a demo on a stage, a title and one line.
struct TourFeaturePage<Demo: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let demo: Demo

    var body: some View {
        VStack(spacing: 0) {
            demo
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, TourLayout.titlebarHeight)
                .frame(height: TourLayout.stageHeight)
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.2)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 20)
            .padding(.horizontal, 40)
        }
    }
}

struct TourChange: Identifiable {
    let symbol: String
    let text: String

    var id: String { text }
}

/// Smaller changes as a list, one line each.
struct TourChangesPage: View {
    let title: String
    let changes: [TourChange]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.4)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 6)
            ForEach(changes) { change in
                HStack(spacing: 16) {
                    Image(systemName: change.symbol)
                        .font(.system(size: 22))
                        .foregroundStyle(.tint)
                        .frame(width: 32)
                    Text(change.text)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 64)
        .padding(.top, 64)
    }
}

/// A demo's frames, each held for its time, played in a loop. With Reduce Motion it shows `still` only.
protocol DemoPhase: CaseIterable, Equatable, Sendable where AllCases == [Self] {
    static var still: Self { get }
    var hold: Duration { get }
}

struct DemoLoop<Phase: DemoPhase, Content: View>: View {
    @ViewBuilder let content: (Phase) -> Content

    @State private var phase = Phase.allCases[0]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content(reduceMotion ? Phase.still : phase)
            .task(id: reduceMotion) {
                guard !reduceMotion else { return }
                while true {
                    for next in Phase.allCases {
                        withAnimation(.snappy(duration: 0.25)) { phase = next }
                        do {
                            try await Task.sleep(for: next.hold)
                        } catch {
                            return
                        }
                    }
                }
            }
    }
}

/// A sheet of paper on the stage that the demo's text is written on.
struct DemoPaper<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.system(size: 15))
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(width: 400, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
    }
}

/// A word with a mark under it, drawn as the overlay draws it.
struct DemoWord: View {
    let text: String
    var mark: MarkStyle?

    var body: some View {
        Text(text)
            .overlay {
                if let mark { ChromeSample.mark(mark) }
            }
    }
}

/// A key on the keyboard, pressed while `isDown`, with a chevron when clicking it opens a menu.
struct DemoKey: View {
    let name: String
    var isDown = false
    var opensMenu = false

    var body: some View {
        HStack(spacing: 6) {
            Text(name)
            if opensMenu {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(minWidth: 44, minHeight: 32)
        .background(.background, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isDown ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator)))
        .shadow(color: .black.opacity(isDown ? 0.04 : 0.12), radius: 0, y: isDown ? 0.5 : 2)
        .offset(y: isDown ? 1.5 : 0)
        .scaleEffect(isDown ? 0.96 : 1)
    }
}
