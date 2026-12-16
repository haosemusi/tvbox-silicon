#if os(iOS)
import SwiftUI
import TVCore

/// Now Playing's backdrop, as Music draws it (#3664): the cover itself, blurred far past recognition, in two layers that
/// turn slowly against each other while the song plays, over the cover's average colour, dimmed toward the controls so
/// white text stays clear. A new song's cover fades in over the last. Still under Reduce Motion.
struct MusicArtworkBackdrop: View {
    let url: URL?
    let tint: Color
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// The cover, shrunk to a few dozen pixels: blurred and stretched, it looks the same, and costs far less to draw.
    @State private var thumbnail: (url: URL, image: CGImage)?
    /// One turn of the layers, in seconds.
    private static let period: Double = 80

    var body: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.25
            ZStack {
                LinearGradient(colors: [tint.blend(with: .black, by: 0.15), tint.blend(with: .black, by: 0.6)], startPoint: .top, endPoint: .bottom)
                if let thumbnail {
                    let moving = playing && !reduceMotion && scenePhase == .active
                    ZStack {
                        layer(thumbnail.image, side: side, moving: moving, period: Self.period)
                            .offset(x: -side * 0.18, y: -side * 0.22)
                        layer(thumbnail.image, side: side * 0.85, moving: moving, period: -Self.period / 1.3)
                            .rotationEffect(.degrees(180))
                            .offset(x: side * 0.22, y: side * 0.24)
                            .opacity(0.85)
                    }
                    .id(thumbnail.url)
                    .transition(.opacity)
                }
                // Darker toward the foot, where the controls are, and a little overall so a light cover keeps white text clear.
                LinearGradient(stops: [.init(color: .black.opacity(0.12), location: 0), .init(color: .black.opacity(0.22), location: 0.45),
                                       .init(color: .black.opacity(0.5), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .animation(.easeInOut(duration: 0.9), value: thumbnail?.url)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: url) {
            guard let url, thumbnail?.url != url else { return }
            guard let image = await PosterPalette.image(url), !Task.isCancelled else { return }
            let cover = Cover(image)
            let small = await Task.detached(priority: .utility) { Self.shrink(cover.image).map(Cover.init) }.value
            guard !Task.isCancelled, let small else { return }
            thumbnail = (url, small.image)
        }
    }

    private func layer(_ image: CGImage, side: CGFloat, moving: Bool, period: Double) -> some View {
        // Include the transparent blur margin without enlarging the artwork itself.
        let padded = side * CGFloat(image.width) / CGFloat(Self.coverSide)
        return RotatingCover(image: image, moving: moving, period: period)
            .saturation(1.35)
            .frame(width: padded, height: padded)
            .frame(width: side, height: side)
    }

    /// The compositor rotates the prepared image without waking SwiftUI every frame.
    private struct RotatingCover: UIViewRepresentable {
        let image: CGImage
        let moving: Bool
        let period: Double

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.layer.contents = image
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            let layer = view.layer
            let key = "coverRotation"
            if moving {
                guard layer.animation(forKey: key) == nil else { return }
                let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                turn.byValue = period.sign == .minus ? -2 * Double.pi : 2 * Double.pi
                turn.duration = abs(period)
                turn.repeatCount = .infinity
                turn.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 12, preferred: 12)
                layer.add(turn, forKey: key)
            } else if layer.animation(forKey: key) != nil {
                // Freeze the current angle when playback pauses or the app leaves the screen.
                if let shown = layer.presentation() { layer.transform = shown.transform }
                layer.removeAnimation(forKey: key)
            }
        }
    }

    /// A cover handed to and from the shrinking task: a CGImage is immutable.
    private final class Cover: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    nonisolated private static let coverSide = 48

    /// Blur the thumbnail once per cover on the CPU. Transparent padding lets the edges
    /// feather into the other layer without a full-screen blur pass on every animation frame.
    nonisolated private static func shrink(_ image: CGImage) -> CGImage? {
        let margin = 10
        let side = coverSide + 2 * margin
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: margin, y: margin, width: coverSide, height: coverSide))
        guard let small = context.makeImage() else { return nil }
        return DiscoverPainter.blurred(small, sigma: 0.06 * Double(coverSide) / Double(side), space: space)
    }
}
#endif
