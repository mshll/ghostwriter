import SwiftUI

struct TourBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let wash = colorScheme == .dark ? Self.dark : Self.light
        MeshGradient(
            width: 3,
            height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.72], [0.5, 0.8], [1, 0.66],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                wash.blue.opacity(wash.top), wash.blue.opacity(wash.top * 0.85), wash.indigo.opacity(wash.top),
                wash.blue.opacity(wash.middle), wash.blue.opacity(wash.middle * 0.8), wash.indigo.opacity(wash.middle),
                wash.blue.opacity(0), wash.blue.opacity(0), wash.indigo.opacity(0),
            ]
        )
        .accessibilityHidden(true)
    }

    private struct Wash {
        let blue: Color
        let indigo: Color
        let top: Double
        let middle: Double
    }

    private static let light = Wash(
        blue: Color(red: 0.04, green: 0.52, blue: 1.0),
        indigo: Color(red: 0.35, green: 0.42, blue: 1.0),
        top: 0.15,
        middle: 0.07
    )

    private static let dark = Wash(
        blue: Color(red: 0.04, green: 0.52, blue: 1.0),
        indigo: Color(red: 0.42, green: 0.45, blue: 1.0),
        top: 0.22,
        middle: 0.10
    )
}
