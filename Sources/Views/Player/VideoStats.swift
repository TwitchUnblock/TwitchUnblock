import SwiftUI
import AVFoundation
import CoreMedia

// ═══════════════════════════════════════════════════════════════════════════
//  « Statistiques vidéo » (menu du lecteur), comme celles de Twitch : un petit
//  panneau posé sur l'image, relu chaque seconde tant qu'il est ouvert.
//  Tout vient d'AVPlayer (élément en cours, pistes, journal d'accès) et de ce
//  que la liste maîtresse disait de la qualité lue (VariantInfo) ; rien n'est
//  demandé au réseau. Partagé par l'iPhone (lecteur immersif) et l'Apple TV.
// ═══════════════════════════════════════════════════════════════════════════

/// Une relève : des nombres bruts, mis en forme par le panneau dans la langue
/// de l'app. nil : inconnu pour l'instant (affiché « – »).
struct VideoStatsSnapshot: Equatable {
    var width = 0
    var height = 0
    var fps: Double?
    var codecs: String?
    /// Débit de la qualité en cours (bits/s) : celui annoncé par la liste.
    var bitrate: Double?
    /// Débit mesuré des derniers téléchargements (bits/s).
    var bandwidth: Double?
    /// Secondes chargées devant la position lue.
    var buffer: Double?
    /// Direct seulement : écart entre l'heure et celle de l'image affichée.
    var latency: Double?
    var dropped: Int?
    var source = ""
}

final class VideoStatsSampler: ObservableObject {
    @Published private(set) var snapshot = VideoStatsSnapshot()
    private weak var player: AVPlayer?
    private var timer: Timer?
    /// Ce que le lecteur sait en plus d'AVPlayer, redonné à chaque relève.
    var isLive = false
    var variant: VariantInfo?
    var source = ""

    /// Relève tout de suite, puis chaque seconde, jusqu'à `stop`.
    func start(player: AVPlayer) {
        self.player = player
        timer?.invalidate()
        sample()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    deinit { timer?.invalidate() }

    private func sample() {
        guard let player, let item = player.currentItem else {
            snapshot = VideoStatsSnapshot(source: source)
            return
        }
        var s = VideoStatsSnapshot(source: source)
        let size = item.presentationSize
        if size.width > 0, size.height > 0 {
            s.width = Int(size.width.rounded())
            s.height = Int(size.height.rounded())
        }

        // Pistes de la qualité en cours : cadence réelle et codecs.
        var fourCCs: [String] = []
        for track in item.tracks where track.isEnabled {
            if track.assetTrack?.mediaType == .video, track.currentVideoFrameRate > 0 {
                s.fps = Double(track.currentVideoFrameRate)
            }
            for desc in (track.assetTrack?.formatDescriptions as? [CMFormatDescription]) ?? [] {
                let name = Self.fourCC(CMFormatDescriptionGetMediaSubType(desc))
                if !name.isEmpty, !fourCCs.contains(name) { fourCCs.append(name) }
            }
        }
        if s.fps == nil, let fps = variant?.fps, fps > 0 { s.fps = fps }
        // Codecs de la liste maîtresse (« avc1.4D402A,mp4a.40.2 », comme
        // Twitch) s'ils sont connus ; sinon ceux des pistes (« avc1, mp4a »).
        if let codecs = variant?.codecs, !codecs.isEmpty {
            s.codecs = codecs.replacingOccurrences(of: ",", with: ", ")
        } else if !fourCCs.isEmpty {
            s.codecs = fourCCs.joined(separator: ", ")
        }

        // Journal d'accès : débit annoncé, débit mesuré, images perdues.
        let events = item.accessLog()?.events ?? []
        if let last = events.last {
            if last.indicatedBitrate > 0 { s.bitrate = last.indicatedBitrate }
            if last.observedBitrate > 0 { s.bandwidth = last.observedBitrate }
        }
        if s.bitrate == nil, let bw = variant?.bandwidth, bw > 0 { s.bitrate = Double(bw) }
        let dropped = events.map(\.numberOfDroppedVideoFrames).filter { $0 >= 0 }
        if !dropped.isEmpty { s.dropped = dropped.reduce(0, +) }

        // Mémoire tampon : ce qui est chargé devant la position lue.
        let now = item.currentTime()
        if now.isNumeric {
            for value in item.loadedTimeRanges {
                let range = value.timeRangeValue
                guard range.start.isNumeric, range.duration.isNumeric,
                      CMTimeRangeContainsTime(range, time: now) || abs((range.start - now).seconds) < 0.5 else { continue }
                s.buffer = max(0, (range.end - now).seconds)
                break
            }
        }

        if isLive, let date = item.currentDate() {
            let late = Date().timeIntervalSince(date)
            if late.isFinite, late >= 0, late < 3600 { s.latency = late }
        }
        if s != snapshot { snapshot = s }
    }

    /// « avc1 », « hvc1 », « mp4a »… ; vide si ce n'est pas du texte lisible.
    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
                     UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "" }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

/// Le panneau : libellés traduits, valeurs alignées, croix pour le fermer.
struct VideoStatsPanel: View {
    let snapshot: VideoStatsSnapshot
    let lang: Lang
    let t: (String) -> String
    var onClose: (() -> Void)? = nil
    /// Apple TV : plus grand, lu de loin.
    var large = false

    private var fontSize: CGFloat { large ? 22 : 11 }

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 8 : 3) {
            HStack(spacing: 8) {
                Text(t("stats_title"))
                    .font(.system(size: fontSize + 1, weight: .bold))
                Spacer(minLength: 8)
                #if os(iOS)
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: fontSize, weight: .bold))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("close"))
                }
                #endif
            }
            ForEach(rows, id: \.0) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.0)
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: large ? 300 : 132, alignment: .leading)
                    Text(row.1)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: fontSize, design: .monospaced))
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, large ? 28 : 10)
        .padding(.vertical, large ? 20 : 8)
        .frame(maxWidth: large ? 760 : 300, alignment: .leading)
        .background(Color.black.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: large ? 16 : 8, style: .continuous))
    }

    private var rows: [(String, String)] {
        let s = snapshot
        var out: [(String, String)] = [
            (t("stats_resolution"), s.height > 0 ? "\(s.width)×\(s.height)" : "–"),
            (t("stats_fps"), s.fps.map { number($0, digits: $0.rounded() == $0 ? 0 : 2) } ?? "–"),
            (t("stats_codecs"), s.codecs ?? "–"),
            (t("stats_bitrate"), s.bitrate.map(rate) ?? "–"),
            (t("stats_bandwidth"), s.bandwidth.map(rate) ?? "–"),
            (t("stats_buffer"), s.buffer.map { number($0, digits: 1) + " s" } ?? "–"),
        ]
        if let latency = s.latency { out.append((t("stats_latency"), number(latency, digits: 1) + " s")) }
        out.append((t("stats_dropped"), s.dropped.map { "\($0)" } ?? "–"))
        out.append((t("stats_source"), s.source.isEmpty ? "–" : s.source))
        return out
    }

    /// Bits/s : « 6,2 Mb/s », « 850 kb/s ».
    private func rate(_ bits: Double) -> String {
        bits >= 1_000_000 ? number(bits / 1_000_000, digits: 1) + " Mb/s"
            : number(bits / 1000, digits: 0) + " kb/s"
    }

    private func number(_ value: Double, digits: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: lang.rawValue)
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        f.minimumIntegerDigits = 1
        return f.string(from: NSNumber(value: value)) ?? String(format: "%.\(digits)f", value)
    }
}
