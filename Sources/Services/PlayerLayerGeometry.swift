import AVFoundation
import CoreVideo
import QuartzCore
import VideoToolbox

/// Size the surface from the frame actually on screen. HLS decoder/format
/// changes during a GAP must not reshape the last clean frame still displayed.
final class PlayerLayerGeometry {
    private let layer: AVPlayerLayer
    private var player: AVPlayer?
    private var observer: Any?
    private var itemObserver: NSKeyValueObservation?
    /// Format de l'image et sauts : relus même en pause (le minuteur ne
    /// tourne qu'en lecture), sinon un saut en pause vers un autre format
    /// laissait l'image étirée.
    private var presentationObserver: NSKeyValueObservation?
    private var jumpObserver: NSObjectProtocol?
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var displaySize: CGSize?
    private var bounds = CGRect.zero
    private var fill = false
    /// L'image affichée laisse des bandes dans la boîte (autre format, pas
    /// recadrée) : le fond flou du lecteur n'a de sens qu'alors. Faux tant
    /// que la taille de l'image n'est pas connue.
    private(set) var hasBands = false
    /// Appelé (fil principal) quand `hasBands` change.
    var onBandsChange: ((Bool) -> Void)?

    let held = CALayer()
    var keepHeld = false
    private var lastFrame: CVPixelBuffer?

    init(layer: AVPlayerLayer) {
        self.layer = layer
        held.actions = ["contents": NSNull()]
    }

    deinit { stopObserving() }

    func setPlayer(_ player: AVPlayer) {
        guard self.player !== player else { return }
        stopObserving()
        self.player = player
        layer.player = player
        observeItem(player.currentItem)
        itemObserver = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread { self?.refresh() } else { DispatchQueue.main.async { self?.refresh() } }
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                                                  queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func layout(in bounds: CGRect, fill: Bool) {
        self.bounds = bounds
        self.fill = fill
        refresh()
    }

    func stopObserving() {
        if let observer, let player { player.removeTimeObserver(observer) }
        observer = nil
        itemObserver = nil
        presentationObserver = nil
        if let o = jumpObserver { NotificationCenter.default.removeObserver(o); jumpObserver = nil }
        if let item, let output { item.remove(output) }
        item = nil
        output = nil
        displaySize = nil
        lastFrame = nil
        held.contents = nil
        player = nil
    }

    private func observeItem(_ item: AVPlayerItem?) {
        guard self.item !== item else { return }
        if let old = self.item, let output { old.remove(output) }
        self.item = item
        displaySize = nil
        if item == nil { held.contents = nil } else if let lastFrame {
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(lastFrame, options: nil, imageOut: &image)
            held.contents = image
        }
        lastFrame = nil
        presentationObserver = item?.observe(\.presentationSize, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshSoon() }
        }
        if let o = jumpObserver { NotificationCenter.default.removeObserver(o); jumpObserver = nil }
        if let item {
            jumpObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main
            ) { [weak self] _ in self?.refreshSoon() }
        }
        output = item.map { item in
            // Keep the decoder's native pixel format; only inspect dimensions.
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
            return output
        }
    }

    /// Après un saut ou un changement de format : l'image suivante peut
    /// mettre un instant à arriver, surtout en pause.
    private func refreshSoon() {
        refresh()
        for delay in [0.15, 0.4, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
    }

    private func refresh() {
        observeItem(player?.currentItem)
        if let player, let output,
           output.hasNewPixelBuffer(forItemTime: player.currentTime()),
           let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) {
            lastFrame = buffer
            let size = CVImageBufferGetDisplaySize(buffer)
            if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
                displaySize = size
            }
        }
        if !keepHeld, (displaySize != nil && layer.isReadyForDisplay)
            || (player?.timeControlStatus == .playing && item?.status == .readyToPlay && item?.presentationSize == .zero) { held.contents = nil }
        guard bounds.width > 0, bounds.height > 0 else { return }
        var bands = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        held.frame = bounds
        held.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        if let size = displaySize {
            let x = bounds.width / size.width, y = bounds.height / size.height
            let scale = fill ? max(x, y) : min(x, y)
            let width = size.width * scale, height = size.height * scale
            layer.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                 width: width, height: height)
            // The frame above already preserves the displayed image's aspect.
            // Avoid AVPlayer applying newly announced ad geometry to it again.
            layer.videoGravity = .resize
            // Bandes d'au moins 2 pt de chaque côté.
            bands = bounds.width - width > 4 || bounds.height - height > 4
        } else {
            layer.frame = bounds
            layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        }
        CATransaction.commit()
        if bands != hasBands {
            hasBands = bands
            onBandsChange?(bands)
        }
    }
}
