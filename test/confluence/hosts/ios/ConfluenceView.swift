import SwiftUI
import UIKit

/// Shows the game: Haskell renders the 360x520 frame into an RGBA buffer
/// owned by this view, which hands it to CoreGraphics as a CGImage.  Touches
/// become taps in the 360x520 logical screen; a CADisplayLink ticks the
/// release animation until confluence_tick() reports it has settled.
final class ConfluenceUIView: UIView {
    private let logicalWidth = Int(CONFLUENCE_WIDTH)
    private let logicalHeight = Int(CONFLUENCE_HEIGHT)
    private var pixels: [UInt8]
    private var displayLink: CADisplayLink?
    private var sinceTick: CFTimeInterval = 0
    private let tickSeconds = CFTimeInterval(confluence_tick_millis()) / 1000

    override init(frame: CGRect) {
        pixels = [UInt8](repeating: 0, count: Int(CONFLUENCE_WIDTH) * Int(CONFLUENCE_HEIGHT) * 4)
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = false
        // Scale the frame up with square pixels, keeping its aspect ratio.
        layer.contentsGravity = .resizeAspect
        layer.magnificationFilter = .nearest
        if let facts = confluence_facts() {
            print(String(cString: facts))
        }
        confluence_new(1)
        redraw()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Where `.resizeAspect` puts the frame inside the view.
    private var frameRect: CGRect {
        let scale = min(bounds.width / CGFloat(logicalWidth),
                        bounds.height / CGFloat(logicalHeight))
        let w = CGFloat(logicalWidth) * scale
        let h = CGFloat(logicalHeight) * scale
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2,
                      width: w, height: h)
    }

    private func redraw() {
        pixels.withUnsafeMutableBufferPointer { buffer in
            confluence_render(buffer.baseAddress)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                width: logicalWidth, height: logicalHeight,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: logicalWidth * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)
        else { return }
        layer.contents = image
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let rect = frameRect
        let p = touch.location(in: self)
        guard rect.contains(p) else { return }
        let x = Int((p.x - rect.minX) / rect.width * CGFloat(logicalWidth))
        let y = Int((p.y - rect.minY) / rect.height * CGFloat(logicalHeight))
        confluence_tap(Int32(x), Int32(y))
        redraw()
        if confluence_animating() != 0 {
            startTicking()
        }
    }

    private func startTicking() {
        guard displayLink == nil else { return }
        sinceTick = 0
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        sinceTick += link.targetTimestamp - link.timestamp
        guard sinceTick >= tickSeconds else { return }
        sinceTick = 0
        let more = confluence_tick() != 0
        redraw()
        if !more {
            link.invalidate()
            displayLink = nil
        }
    }
}

struct ConfluenceView: UIViewRepresentable {
    func makeUIView(context: Context) -> ConfluenceUIView {
        ConfluenceUIView(frame: .zero)
    }

    func updateUIView(_ uiView: ConfluenceUIView, context: Context) {}
}
