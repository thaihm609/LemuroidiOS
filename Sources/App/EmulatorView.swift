import SwiftUI
import UIKit

/// Shows the latest core frame, scaled to fit while keeping the core's aspect ratio.
struct EmulatorView: UIViewRepresentable {
    var aspect: CGFloat
    var smooth: Bool
    /// Touches on the picture go to the core as a libretro pointer (Nintendo DS lower screen).
    var touchScreen = false

    func makeUIView(context: Context) -> EmulatorUIView {
        EmulatorUIView(frame: .zero)
    }

    func updateUIView(_ view: EmulatorUIView, context: Context) {
        view.aspect = aspect
        view.smooth = smooth
        view.isUserInteractionEnabled = touchScreen
    }
}

final class EmulatorUIView: UIView {
    var aspect: CGFloat = 4.0 / 3.0 {
        didSet { if aspect != oldValue { setNeedsLayout() } }
    }

    var smooth = false {
        didSet {
            imageLayer.magnificationFilter = smooth ? .linear : .nearest
        }
    }

    private let imageLayer = CALayer()
    private var displayLink: CADisplayLink?
    private var buffer: [UInt32] = []
    private var lastSequence: UInt64 = 0
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        imageLayer.magnificationFilter = .nearest
        imageLayer.minificationFilter = .linear
        imageLayer.contentsGravity = .resize
        imageLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(imageLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = self.bounds
        guard bounds.width > 0, bounds.height > 0, aspect > 0 else { return }
        var width = bounds.width
        var height = width / aspect
        if height > bounds.height {
            height = bounds.height
            width = height * aspect
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(
            x: ((bounds.width - width) / 2).rounded(),
            y: ((bounds.height - height) / 2).rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
        CATransaction.commit()
    }

    // MARK: Touch screen

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendPointer(touches.first, pressed: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendPointer(touches.first, pressed: true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendPointer(touches.first, pressed: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendPointer(touches.first, pressed: false)
    }

    /// Maps the touch to -0x7fff..0x7fff over the displayed frame; the core picks the screen it hits.
    private func sendPointer(_ touch: UITouch?, pressed: Bool) {
        guard let touch else { return }
        let frame = imageLayer.frame
        guard frame.width > 0, frame.height > 0 else { return }
        let point = touch.location(in: self)
        let nx = min(max((point.x - frame.minX) / frame.width, 0), 1) * 2 - 1
        let ny = min(max((point.y - frame.minY) / frame.height, 0), 1) * 2 - 1
        let inside = frame.contains(point)
        lr_set_pointer(Int16(nx * 0x7fff), Int16(ny * 0x7fff), pressed && inside)
    }

    @objc private func tick() {
        var width: UInt32 = 0
        var height: UInt32 = 0
        let capacity = buffer.count
        let sequence = buffer.withUnsafeMutableBufferPointer { pointer in
            lr_copy_frame(pointer.baseAddress, capacity, &width, &height)
        }
        guard sequence != 0, sequence != lastSequence, width > 0, height > 0 else { return }

        let pixels = Int(width) * Int(height)
        if pixels > capacity {
            // Grow and copy again on the next tick.
            buffer = [UInt32](repeating: 0, count: pixels)
            return
        }
        lastSequence = sequence

        let data = buffer.withUnsafeBytes { raw in
            Data(bytes: raw.baseAddress!, count: pixels * 4)
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        )
        guard let image = CGImage(
            width: Int(width),
            height: Int(height),
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: Int(width) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }
}
