import SwiftUI

/// Toggles endless motion the accessibility tree cannot see, so only screenshots show it; the toggle count appears only on request.
struct MotionTestView: View {
    @State private var moving = false
    @State private var toggles = 0
    @State private var shownToggles: Int?
    @State private var slideStart: Date?
    @State private var slideTaps = 0

    var body: some View {
        VStack(spacing: 16) {
            Text("Motion Playground")
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityIdentifier("motion-test-title")

            Button("Toggle Motion") {
                toggles += 1
                moving.toggle()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("motion-toggle")

            Button("Show Toggles") {
                shownToggles = toggles
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("motion-show-toggles")

            Text(shownToggles.map { "Toggles: \($0)" } ?? "Toggles: hidden")
                .font(.headline)
                .accessibilityIdentifier("motion-toggles")

            TimelineView(.animation(paused: !moving)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate / 6
                Rectangle()
                    .fill(Color(hue: phase - phase.rounded(.down), saturation: 0.8, brightness: 0.9))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .accessibilityHidden(true)

            HStack {
                Button("Slide In Later") {
                    slideTaps = 0
                    slideStart = Date().addingTimeInterval(SlideLane.delay)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("motion-slide-in")

                Text("Slide taps: \(slideTaps)")
                    .accessibilityIdentifier("motion-slide-taps")
            }

            GeometryReader { lane in
                TimelineView(.animation(paused: slideStart == nil)) { context in
                    if let x = SlideLane.centre(at: context.date, start: slideStart, width: lane.size.width) {
                        Button("Go") { slideTaps += 1 }
                            .frame(width: SlideLane.size, height: SlideLane.size)
                            .background(Color.orange)
                            .position(x: x, y: lane.size.height / 2)
                            .accessibilityIdentifier("motion-slide-target")
                    }
                }
            }
            .frame(height: SlideLane.size)

            Spacer()
        }
        .padding()
        .navigationTitle("Motion Test")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A small target that comes up well after the tap that asks for it, then slides across the lane by layout, so the accessibility tree reports every step of the slide.
enum SlideLane {
    static let delay: TimeInterval = 0.8
    static let duration: TimeInterval = 1.6
    static let size: CGFloat = 44

    /// The target's centre at `date`: nil before it comes up, then from half off the left edge to its rest at the right.
    static func centre(at date: Date, start: Date?, width: CGFloat) -> CGFloat? {
        guard let start, date >= start else { return nil }
        let progress = min(1, date.timeIntervalSince(start) / duration)
        let from = 0.0
        let to = width - size
        return from + (to - from) * progress
    }
}
