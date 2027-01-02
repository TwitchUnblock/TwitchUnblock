import AVFoundation

// ═══════════════════════════════════════════════════════════════════════════
//  Sous-titres codés des directs (CEA-608), quand la chaîne en envoie.
//
//  Twitch garde les sous-titres que le logiciel du streamer glisse dans la
//  vidéo (données « GA94 » des images H.264), dans la source comme dans les
//  qualités transcodées, mais sa liste maîtresse ne les déclare pas. AVPlayer,
//  lui, n'affiche des sous-titres codés que si la liste maîtresse les annonce
//  (EXT-X-MEDIA TYPE=CLOSED-CAPTIONS), et l'app lit directement la playlist
//  d'une qualité. Deux morceaux, donc :
//
//  1. `probe` : un segment récent de la qualité la plus légère est lu et
//     fouillé ; des données valides disent quelles pistes existent (CC1…).
//     Sous-titres absents : rien n'est montré dans le menu.
//  2. Piste choisie : l'adresse emballée de la qualité (`tulive://…`) reçoit
//     un morceau `/__tucc-CC1.m3u8` ; le chargeur des directs
//     (LivePlaylistLoader) sert alors une liste maîtresse fabriquée qui
//     déclare la piste et pointe vers la playlist habituelle. « Auto », déjà
//     une liste maîtresse, reçoit `/__tuccm-CC1.m3u8` : le chargeur la lit
//     et y ajoute la piste (`declare`). `attach` choisit la piste une fois
//     l'élément prêt ; AVPlayer la dessine selon le style de sous-titres
//     d'iOS (Réglages → Accessibilité).
//
//  Le relais et les proxys ne réécrivent que les playlists : les segments
//  arrivent tels quels, sous-titres compris (le sondage passe par le même
//  chemin que le lecteur).
// ═══════════════════════════════════════════════════════════════════════════
enum LiveCaptions {
    /// Morceau de chemin ajouté à une adresse `tulive://` (voir l'en-tête).
    static let marker = "/__tucc-"
    /// Même morceau pour une liste maîtresse (Auto) : « /__tuccm- ».
    static let masterMarker = "/__tuccm-"
    private static let markerPattern = #"/__tucc-[A-Za-z0-9-]+\.m3u8(?=$|[?#])"#
    private static let masterPattern = #"/__tuccm-[A-Za-z0-9-]+\.m3u8(?=$|[?#])"#
    private static let anyPattern = #"/__tuccm?-[A-Za-z0-9-]+\.m3u8(?=$|[?#])"#
    /// Pistes possibles : les quatre canaux du CEA-608.
    static let channels = ["CC1", "CC2", "CC3", "CC4"]

    // MARK: Choix retenu
    /// "" : désactivés ; sinon la piste voulue (« CC1 »…), gardée d'un direct
    /// à l'autre. Même nom et mêmes valeurs qu'Android (sauvegarde).
    static let choiceKey = "captions"
    static var choice: String {
        get { UserDefaults.standard.string(forKey: choiceKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: choiceKey) }
    }

    /// Piste à lire parmi celles trouvées : la retenue si le direct l'a,
    /// sinon sa première ; nil si désactivés ou s'il n'y en a pas.
    static func pick(_ tracks: [String], choice: String) -> String? {
        guard !choice.isEmpty, let first = tracks.first else { return nil }
        return tracks.contains(choice) ? choice : first
    }

    // MARK: Adresses
    /// Adresse emballée d'une qualité (`tulive://`, pas une liste maîtresse)
    /// → celle de la liste maîtresse qui déclare `track`. Telle quelle pour
    /// toute autre adresse. `language` : langue du direct (« fr »), donnée à
    /// la piste si elle est connue. `master` : la qualité est elle-même une
    /// liste maîtresse (Auto).
    static func wrap(_ link: String, track: String, language: String? = nil, master: Bool = false) -> String {
        guard channels.contains(track), let url = URL(string: link), LivePlaylistRewriter.isWrapped(url),
              !isMarked(link) else { return link }
        let end = link.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? link.endIndex
        var tag = track
        if let lang = language?.lowercased(), (2...3).contains(lang.count), lang.allSatisfy({ $0.isASCII && $0.isLetter }) {
            tag += "-" + lang
        }
        return String(link[..<end]) + (master ? masterMarker : marker) + tag + ".m3u8" + link[end...]
    }

    static func isMarked(_ link: String) -> Bool {
        link.range(of: anyPattern, options: .regularExpression) != nil
    }

    /// Le morceau retiré : l'adresse habituelle de la qualité.
    static func strip(_ link: String) -> String {
        guard let r = link.range(of: anyPattern, options: .regularExpression) else { return link }
        var plain = link
        plain.removeSubrange(r)
        return plain
    }

    /// Piste déclarée par une adresse marquée (nil sinon).
    static func track(of link: String) -> String? {
        guard let r = link.range(of: anyPattern, options: .regularExpression) else { return nil }
        let tag = link[r].drop(while: { $0 != "-" }).dropFirst().dropLast(".m3u8".count)
        return tag.split(separator: "-").first.map(String.init).flatMap { channels.contains($0) ? $0 : nil }
    }

    /// Piste à ajouter à une liste maîtresse lue (Auto, `/__tuccm-`), nil sinon.
    static func masterTrack(of url: URL) -> String? {
        let link = url.absoluteString
        guard link.range(of: masterPattern, options: .regularExpression) != nil else { return nil }
        return track(of: link)
    }

    /// Liste maîtresse lue (Auto) avec la piste de sous-titres en plus :
    /// déclarée en tête, et rattachée à chaque variante vidéo. Telle quelle
    /// si ce n'est pas une liste maîtresse.
    static func declare(in data: Data, track: String) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        guard channels.contains(track), text.contains("#EXT-X-STREAM-INF") else { return data }
        var lines = text.components(separatedBy: "\n")
        for i in lines.indices where lines[i].hasPrefix("#EXT-X-STREAM-INF:") {
            var line = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            let codecs = line.range(of: #"CODECS="[^"]*""#, options: .regularExpression).map { String(line[$0]) } ?? ""
            // Audio seul : pas de sous-titres.
            if !codecs.isEmpty, !line.contains("RESOLUTION="),
               !["avc1", "avc3", "hvc1", "hev1", "av01"].contains(where: { codecs.contains($0) }) { continue }
            if let r = line.range(of: #"CLOSED-CAPTIONS=(NONE|"[^"]*")"#, options: .regularExpression) {
                line.replaceSubrange(r, with: "CLOSED-CAPTIONS=\"tucc\"")
            } else {
                line += ",CLOSED-CAPTIONS=\"tucc\""
            }
            lines[i] = line
        }
        let media = "#EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS,GROUP-ID=\"tucc\",NAME=\"\(track)\",INSTREAM-ID=\"\(track)\",AUTOSELECT=YES,DEFAULT=YES"
        if let first = lines.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) {
            lines.insert(media, at: first + 1)
        } else {
            lines.insert(media, at: 0)
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// Liste maîtresse fabriquée pour une adresse marquée (nil sinon) : la
    /// piste de sous-titres, et la playlist de la qualité, qui repasse par le
    /// même chargeur.
    static func masterPlaylist(for url: URL) -> Data? {
        let link = url.absoluteString
        guard let r = link.range(of: markerPattern, options: .regularExpression) else { return nil }
        let parts = link[r].dropFirst(marker.count).dropLast(".m3u8".count).split(separator: "-").map(String.init)
        guard let track = parts.first, channels.contains(track) else { return nil }
        var media = "#EXT-X-MEDIA:TYPE=CLOSED-CAPTIONS,GROUP-ID=\"cc\",NAME=\"\(track)\",INSTREAM-ID=\"\(track)\",AUTOSELECT=YES,DEFAULT=YES"
        if parts.count > 1 { media += ",LANGUAGE=\"\(parts[1])\"" }
        let text = "#EXTM3U\n\(media)\n#EXT-X-STREAM-INF:BANDWIDTH=3000000,CLOSED-CAPTIONS=\"cc\"\n\(strip(link))\n"
        return Data(text.utf8)
    }

    // MARK: Choix de la piste dans l'élément
    private static var attachKey: UInt8 = 0

    /// Élément d'une adresse marquée : la piste déclarée est choisie dès que
    /// l'élément est prêt (sans cela, AVPlayer suit les réglages d'iOS et
    /// peut ne rien montrer). Rien pour les autres adresses.
    static func attach(to item: AVPlayerItem) {
        guard let url = (item.asset as? AVURLAsset)?.url, let track = track(of: url.absoluteString) else { return }
        let obs = item.observe(\.status, options: [.initial, .new]) { item, _ in
            guard item.status == .readyToPlay else { return }
            objc_setAssociatedObject(item, &LiveCaptions.attachKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            Task { await LiveCaptions.select(track, in: item) }
        }
        objc_setAssociatedObject(item, &attachKey, obs, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static func select(_ track: String, in item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else {
            logger.warn("LECTEUR", "Sous-titres : aucune piste dans l'élément", track)
            return
        }
        let captions = group.options.filter { $0.mediaType == .closedCaption }
        guard let option = captions.first(where: { $0.displayName.contains(track) }) ?? captions.first ?? group.options.first else {
            logger.warn("LECTEUR", "Sous-titres : aucune piste dans l'élément", track)
            return
        }
        await MainActor.run { item.select(option, in: group) }
        logger.info("LECTEUR", "Sous-titres affichés", track)
    }

    // MARK: Sondage
    /// Pistes de sous-titres du direct (« CC1 »…), d'après quelques segments
    /// récents de `link` (une qualité, de préférence la plus légère). Vide :
    /// aucune pour l'instant (une piste n'envoie rien tant que personne ne
    /// parle : le lecteur resonde plus tard).
    static func probe(_ link: String) async -> [String] {
        guard let wrapped = URL(string: strip(link)) else { return [] }
        var url = LivePlaylistRewriter.unwrap(wrapped)
        guard url.scheme == "https" else { return [] }
        // Même session que le chargeur : Mon proxy relit par son proxy.
        let session = LivePlaylistLoader.routedSession(for: url) ?? URLSession.shared
        guard var (text, base) = await fetchText(url, session: session) else { return [] }
        // Liste maîtresse (Auto) : sa première variante vidéo.
        if text.contains("#EXT-X-STREAM-INF") {
            let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let i = lines.indices.first(where: { lines[$0].hasPrefix("#EXT-X-STREAM-INF") && lines[$0].contains("RESOLUTION=") }),
                  i + 1 < lines.count, let child = URL(string: lines[i + 1], relativeTo: base)?.absoluteURL,
                  let next = await fetchText(child, session: LivePlaylistLoader.routedSession(for: child) ?? session)
            else { return [] }
            (text, base) = next
            url = child
        }
        let playlist = TwitchAdPlaylist(text)
        let segments = playlist.segments.filter { !$0.ad && $0.line < playlist.lines.count }.suffix(3)
        var counts: [String: Int] = [:]
        for seg in segments {
            guard let segURL = URL(string: playlist.lines[seg.line], relativeTo: base)?.absoluteURL,
                  let (data, resp) = try? await URLSession.shared.tracedData(for: URLRequest(url: segURL, timeoutInterval: 10)),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            for (k, v) in scan(data) { counts[k, default: 0] += v }
        }
        // Quelques octets isolés sur un autre canal sont du bruit : une piste
        // compte si elle pèse au moins 10 % du total (et 6 paires).
        let total = counts.values.reduce(0, +)
        let tracks = channels.filter { (counts[$0] ?? 0) >= max(6, total / 10) }
        logger.debug("LECTEUR", "Sous-titres sondés", tracks.isEmpty ? "aucun" : tracks.joined(separator: ", "))
        return tracks
    }

    private static func fetchText(_ url: URL, session: URLSession) async -> (String, URL)? {
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        guard let (data, resp) = try? await session.tracedData(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard text.hasPrefix("#EXTM3U") else { return nil }
        return (text, resp.url ?? url)
    }

    /// Paires d'octets CEA-608 valides par canal dans un segment (TS ou fMP4) :
    /// données « GA94 » (cc_data, ATSC A/53) des images. Champ 1 : CC1/CC2,
    /// champ 2 : CC3/CC4 ; le canal vient des codes de commande (0x10-0x1F).
    static func scan(_ data: Data) -> [String: Int] {
        var found: [String: Int] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            var channel = [1, 3]
            var i = 0
            while i + 7 < b.count {
                guard b[i] == 0x47, b[i + 1] == 0x41, b[i + 2] == 0x39, b[i + 3] == 0x34 else { i += 1; continue }
                var p = i + 4
                let flags = b[p + 1]
                let count = Int(flags & 0x1F)
                guard b[p] == 0x03, flags & 0x40 != 0, p + 3 + count * 3 <= b.count else { i += 4; continue }
                p += 3
                for k in 0..<count {
                    let head = b[p + k * 3], one = b[p + k * 3 + 1] & 0x7F, two = b[p + k * 3 + 2] & 0x7F
                    let field = Int(head & 0x03)
                    guard head & 0x04 != 0, field < 2, one != 0 || two != 0 else { continue }
                    if (0x10...0x1F).contains(one) { channel[field] = (field == 0 ? 1 : 3) + (one & 0x08 != 0 ? 1 : 0) }
                    found["CC\(channel[field])", default: 0] += 1
                }
                i = p + count * 3
            }
        }
        return found
    }
}
