import SwiftUI
import UIKit

/// Shows the latest core frame, scaled to fit while keeping the core's aspect ratio.
struct EmulatorView: UIViewRepresentable {
    var aspect: CGFloat
    var smooth: Bool

    func makeUIView(context: Context) -> EmulatorUIView {
        EmulatorUIView(frame: .zero)
    }

    func updateUIView(_ view: EmulatorUIView, context: Context) {
        view.aspect = aspect
        view.smooth = smooth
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
