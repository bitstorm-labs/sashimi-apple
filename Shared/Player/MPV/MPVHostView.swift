#if os(tvOS) && canImport(Libmpv)
import QuartzCore
import UIKit

/// The layer mpv renders into (its `wid`). MoltenVK sometimes sets a zero or
/// 1-pixel drawable size while the swapchain is rebuilt; applying it breaks
/// presentation, so sizes of 1 or less are ignored (from the #941 spike, which
/// played 4K DV/HDR10 smoothly on an Apple TV 4K).
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue } }
    }
}

/// Black view hosting `MPVMetalLayer`, kept the size of its bounds.
final class MPVHostView: UIView {
    let metalLayer = MPVMetalLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        layer.addSublayer(metalLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let screen = window?.screen { metalLayer.contentsScale = screen.nativeScale }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        metalLayer.frame = bounds
    }
}
#endif
