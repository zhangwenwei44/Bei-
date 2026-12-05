import SwiftUI
import UIKit

/// 🔴 v3.2.5：用 Core Animation 直接转图层（不再用 SwiftUI 的 repeatForever）。
///
/// 之前两版的问题：SwiftUI 的隐式无限动画只要上层重绘（推荐页定时换随机封面、
/// 播放状态每秒刷新、列表滚动复用……）就可能被打断并**从 0 度重新开始**，
/// 用户看到的就是「转一会又回正、一圈都转不满」。
///
/// 现在把唱片内容塞进一个 UIView，旋转交给 `CABasicAnimation(repeatCount: .infinity)`：
/// 动画挂在图层上，SwiftUI 怎么重绘都不会动它，只有明确暂停 / 切歌时才停。
struct SpinningDisc<Content: View>: UIViewRepresentable {
    var isSpinning: Bool
    var duration: Double = 24
    /// 内容指纹：只有内容真的变了才重新灌入 hosting controller，避免每次重绘都换一棵视图树。
    var contentKey: String
    @ViewBuilder var content: () -> Content

    func makeUIView(context: Context) -> SpinningDiscView {
        let view = SpinningDiscView()
        view.setContent(AnyView(content()), key: contentKey)
        view.setSpinning(isSpinning, duration: duration)
        return view
    }

    func updateUIView(_ view: SpinningDiscView, context: Context) {
        view.setContent(AnyView(content()), key: contentKey)
        view.setSpinning(isSpinning, duration: duration)
    }
}

final class SpinningDiscView: UIView {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private var spinning = false
    private var currentDuration: Double = 24
    private var contentKey: String = ""
    private let animationKey = "aurora.disc.spin"

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        host.view.backgroundColor = .clear
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(host.view)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setContent(_ content: AnyView, key: String) {
        guard key != contentKey || host.view.superview == nil else { return }
        contentKey = key
        host.rootView = content
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.view.frame = bounds
    }

    /// 图层动画在「还没上屏」时添加有可能被系统丢掉；进窗口后再确认一次。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, spinning else { return }
        layer.removeAnimation(forKey: animationKey)
        addSpinAnimation(duration: currentDuration)
    }

    func setSpinning(_ on: Bool, duration: Double) {
        // 若已经在转且时长没变，什么都不做 —— 绝不能碰正在跑的图层动画。
        if on == spinning && duration == currentDuration { return }
        spinning = on
        currentDuration = duration
        layer.removeAnimation(forKey: animationKey)
        guard on else { return }
        addSpinAnimation(duration: duration)
    }

    private func addSpinAnimation(duration: Double) {
        guard duration > 0 else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0
        anim.toValue = CGFloat.pi * 2
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(anim, forKey: animationKey)
    }
}
