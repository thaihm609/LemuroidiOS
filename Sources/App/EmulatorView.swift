import SwiftUI
import UIKit

/// Shows the latest core frame, scaled to fit while keeping the core's aspect ratio.
struct EmulatorView: UIViewRepresentable {
    var aspect: CGFloat
    var smooth: Bool
    var lcd = false
    /// Picture size relative to "fit" (1 = fill as much as the aspect ratio allows).
    var scale: CGFloat = 1
    /// Touches on the picture go to the core as a libretro pointer (Nintendo DS lower screen).
    var touchScreen = false

    func makeUIView(context: Context) -> EmulatorUIView {
        EmulatorUIView(frame: .zero)
    }

    func updateUIView(_ view: EmulatorUIView, context: Context) {
        view.aspect = aspect
        view.smooth = smooth
        view.lcd = lcd
        view.scale = scale
        view.isUserInteractionEnabled = touchScreen
    }
}

final class EmulatorUIView: UIView {
    var aspect: CGFloat = 4.0 / 3.0 {
        didSet { if aspect != oldValue { setNeedsLayout() } }
    }

    var scale: CGFloat = 1 {
        didSet { if scale != oldValue { setNeedsLayout() } }
    }

    var smooth = false {
        didSet {
            imageLayer.magnificationFilter = smooth ? .linear : .nearest
        }
    }

    /// LCD look: a grid over the picture, one cell per core pixel, with darker gaps between cells.
    var lcd = false {
        didSet {
            if lcd != oldValue {
                updateGrid()
            }
        }
    }

    private let imageLayer = CALayer()
    private let gridLayer = CALayer()
    private var sourceWidth = 0
    private var sourceHeight = 0
    private var displayLink: CADisplayLink?
    private var buffer: [UInt32] = []
    private var lastSequence: UInt64 = 0
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
        imageLayer.magnificationFilter = .nearest
        imageLayer.minificationFilter = .linear
        imageLayer.contentsGravity = .resize
        imageLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(imageLayer)
        gridLayer.isHidden = true
        gridLayer.contentsScale = UIScreen.main.scale
        layer.addSublayer(gridLayer)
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
        width *= scale
        height *= scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(
            x: ((bounds.width - width) / 2).rounded(),
            y: ((bounds.height - height) / 2).rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
        gridLayer.frame = imageLayer.frame
        CATransaction.commit()
        updateGrid()
    }

    private var gridKey = ""

    /// Draws one tile (a core pixel) and repeats it over the picture. Only when the picture is big
    /// enough for gaps to be visible (at least 3 device pixels per core pixel).
    private func updateGrid() {
        let frame = imageLayer.frame
        let screenScale = UIScreen.main.scale
        guard lcd, sourceWidth > 0, sourceHeight > 0, frame.width > 0, frame.height > 0 else {
            gridLayer.isHidden = true
            return
        }
        let cellW = frame.width / CGFloat(sourceWidth)
        let cellH = frame.height / CGFloat(sourceHeight)
        guard cellW * screenScale >= 3, cellH * screenScale >= 3 else {
            gridLayer.isHidden = true
            return
        }
        let key = "\(sourceWidth)x\(sourceHeight)@\(Int(frame.width))x\(Int(frame.height))"
        if key != gridKey {
            gridKey = key
            let format = UIGraphicsImageRendererFormat()
            format.scale = screenScale
            format.opaque = false
            let size = CGSize(width: cellW, height: cellH)
            let gap = max(1 / screenScale, min(cellW, cellH) * 0.18)
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.black.withAlphaComponent(0.42).setFill()
                context.cgContext.fill(CGRect(x: size.width - gap, y: 0, width: gap, height: size.height))
                context.cgContext.fill(CGRect(x: 0, y: size.height - gap, width: size.width, height: gap))
            }
            gridLayer.contents = nil
            gridLayer.backgroundColor = UIColor(patternImage: image).cgColor
        }
        gridLayer.isHidden = false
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
        if Int(width) != sourceWidth || Int(height) != sourceHeight {
            sourceWidth = Int(width)
            sourceHeight = Int(height)
            updateGrid()
        }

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
