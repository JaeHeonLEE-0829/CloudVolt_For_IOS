import ImageIO
import SwiftUI
import UIKit

/// 움직이는 이미지(GIF, WebP, APNG) 원본입니다. 내용 대신 객체로 같은지 비교합니다.
final class AnimatedImageSource {
    let data: Data

    init(data: Data) {
        self.data = data
    }
}

/// 사진 한 장을 확대하고 옮기는 화면입니다. 시스템 스크롤 뷰를 써서 사진 앱처럼 움직입니다.
struct ZoomableImageView: UIViewRepresentable {
    let name: String
    let image: UIImage
    var animation: AnimatedImageSource?
    /// 지금 보고 있는 사진인지 여부입니다. 다른 사진으로 넘어가면 확대를 풉니다.
    let isCurrent: Bool
    let onZoom: () -> Void
    let onTap: () -> Void
    /// 확대 상태가 바뀔 때 부릅니다(확대 중에는 위쪽 막대 쓸기를 받지 않습니다).
    var onZoomChanged: (Bool) -> Void = { _ in }

    func makeUIView(context _: Context) -> ZoomingImageScrollView {
        ZoomingImageScrollView()
    }

    func updateUIView(_ view: ZoomingImageScrollView, context _: Context) {
        view.onZoom = onZoom
        view.onTap = onTap
        view.onZoomChanged = onZoomChanged
        view.accessibilityLabel = name
        view.show(image, animation: isCurrent ? animation : nil)
        if !isCurrent, view.zoomScale != 1 {
            // 다른 사진으로 넘어가면 확대를 풀고, 지금 사진의 확대 보고는 항목 이동에서 이미 풀립니다.
            view.resetZoomSilently()
        }
    }

    static func dismantleUIView(_ view: ZoomingImageScrollView, coordinator _: ()) {
        view.stopAnimation()
    }
}

final class ZoomingImageScrollView: UIScrollView, UIScrollViewDelegate {
    var onZoom: () -> Void = {}
    var onTap: () -> Void = {}
    var onZoomChanged: (Bool) -> Void = { _ in }

    private let imageView = UIImageView()
    private var stillImage: UIImage?
    private var animation: AnimatedImageSource?
    private var fittedBounds = CGSize.zero
    private var fittedImage = CGSize.zero
    private var reportedZoomed = false
    private var ignoresZoomReports = false

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(didDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap))
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)

        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "확대 또는 원래 크기") { [weak self] _ in
                guard let self else {
                    return false
                }
                toggleZoom(at: CGPoint(x: imageView.bounds.midX, y: imageView.bounds.midY))
                return true
            },
        ]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("스토리보드에서는 쓰지 않습니다.")
    }

    func show(_ image: UIImage, animation newAnimation: AnimatedImageSource?) {
        if stillImage !== image {
            stillImage = image
            if animation == nil {
                imageView.image = image
            }
            setNeedsLayout()
        }
        guard animation !== newAnimation else {
            return
        }
        animation = newAnimation
        guard let newAnimation else {
            imageView.image = stillImage
            return
        }
        // 프레임을 하나씩 풀어 보여 주므로 긴 GIF도 메모리를 많이 쓰지 않습니다.
        CGAnimateImageDataWithBlock(newAnimation.data as CFData, nil) { [weak self] _, frame, stop in
            guard let self, animation === newAnimation else {
                stop.pointee = true
                return
            }
            imageView.image = UIImage(cgImage: frame)
        }
    }

    func stopAnimation() {
        animation = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitImageIfNeeded()
        // 화면보다 작은 쪽은 가운데에 둡니다.
        imageView.frame.origin = CGPoint(
            x: max(0, (bounds.width - imageView.frame.width) / 2),
            y: max(0, (bounds.height - imageView.frame.height) / 2)
        )
    }

    /// 화면이 돌아가거나 비율이 다른 사진이 오면 다시 맞춥니다. 같은 사진이 더
    /// 선명해진 경우에는 확대 상태를 그대로 둡니다.
    private func fitImageIfNeeded() {
        guard let size = stillImage?.size, size.width > 0, size.height > 0, bounds.width > 0 else {
            return
        }
        let sameShape = fittedImage.height > 0
            && abs(size.width / size.height - fittedImage.width / fittedImage.height) < 0.01
        guard fittedBounds != bounds.size || !sameShape else {
            return
        }
        fittedBounds = bounds.size
        fittedImage = size
        zoomScale = 1
        reportZoomState()
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        imageView.frame = CGRect(origin: .zero, size: fitted)
        contentSize = fitted
    }

    /// 확대 상태(1배를 넘었는지)를 바뀔 때만 알립니다.
    private func reportZoomState() {
        guard !ignoresZoomReports else {
            return
        }
        let zoomed = zoomScale > 1.01
        guard zoomed != reportedZoomed else {
            return
        }
        reportedZoomed = zoomed
        onZoomChanged(zoomed)
    }

    /// 다른 사진으로 넘어갈 때 확대를 풀고 보고도 바꾸지 않습니다(뷰 모델 상태는 항목 이동에서 이미 풀림).
    func resetZoomSilently() {
        ignoresZoomReports = true
        zoomScale = 1
        reportedZoomed = false
        ignoresZoomReports = false
    }

    private func toggleZoom(at point: CGPoint) {
        guard zoomScale == 1 else {
            setZoomScale(1, animated: true)
            return
        }
        onZoom()
        let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(
            to: CGRect(
                origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2),
                size: size
            ),
            animated: true
        )
    }

    @objc private func didDoubleTap(_ recognizer: UITapGestureRecognizer) {
        toggleZoom(at: recognizer.location(in: imageView))
    }

    @objc private func didTap() {
        onTap()
    }

    func viewForZooming(in _: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_: UIScrollView) {
        reportZoomState()
    }

    func scrollViewWillBeginZooming(_: UIScrollView, with _: UIView?) {
        onZoom()
    }
}
