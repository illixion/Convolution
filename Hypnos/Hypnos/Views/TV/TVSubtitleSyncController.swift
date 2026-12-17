/*
 Hypnos - Apple TV: line subtitles up with the speech without menus

 The Subtitles menu's Earlier / Later moves the timing half a second per
 trip through the transport bar's menu. "Sync Subtitles" instead puts a
 transparent screen over the player (which keeps playing) that takes the
 remote directly:
   - click the pad's right edge: subtitles later by 0.1 s; left edge: earlier
   - swipe along the pad: the same, continuously (one step per ~120 pt of travel)
   - Play/Pause: pause or resume the picture
   - Select or Menu: done (the timing stays)
 A small panel says what the timing is now. It leaves itself after 6 s without a press,
 so forgetting it never blocks the picture.
 */

#if os(tvOS)

import SwiftUI
import UIKit

@MainActor
final class TVSubtitleSyncController: UIViewController {
    private let subtitles: SubtitleController
    private let togglePlayback: @MainActor () -> Void
    private let readout = UILabel()
    private var idleTimer: Timer?
    private var travel: CGFloat = 0

    init(subtitles: SubtitleController, togglePlayback: @escaping @MainActor () -> Void) {
        self.subtitles = subtitles
        self.togglePlayback = togglePlayback
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        panel.layer.cornerRadius = 28
        panel.clipsToBounds = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        readout.font = .monospacedDigitSystemFont(ofSize: 44, weight: .semibold)
        readout.textColor = .white
        readout.textAlignment = .center
        let hint = UILabel()
        hint.text = "◀ earlier   ·   later ▶      Select: done"
        hint.font = .systemFont(ofSize: 26)
        hint.textColor = UIColor.white.withAlphaComponent(0.75)
        hint.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [readout, hint])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(stack)
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            panel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -22),
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 40),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -40),
        ])
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        restartIdleTimer()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        idleTimer?.invalidate()
    }

    private func step(_ seconds: Double) {
        subtitles.delay = ((subtitles.delay + seconds) * 10).rounded() / 10
        refresh()
        restartIdleTimer()
    }

    private func refresh() {
        let delay = subtitles.delay
        readout.text = delay == 0 ? "Subtitle timing: in sync" : String(format: "Subtitles %@ by %.1f s", delay > 0 ? "later" : "earlier", abs(delay))
    }

    private func restartIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    private func finish() { dismiss(animated: true) }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began: travel = 0
        case .changed:
            let x = pan.translation(in: view).x
            let steps = Int((x - travel) / 120)
            if steps != 0 {
                travel += CGFloat(steps) * 120
                step(Double(steps) * 0.1)
            }
        default: break
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            switch press.type {
            case .rightArrow: step(0.1); handled = true
            case .leftArrow: step(-0.1); handled = true
            case .playPause: togglePlayback(); restartIdleTimer(); handled = true
            case .select, .menu: finish(); handled = true
            default: break
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }
}

#endif
