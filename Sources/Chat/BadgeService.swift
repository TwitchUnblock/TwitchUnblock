import Foundation

// MARK: – Badge cache (global + par canal)
actor BadgeService {
    static let shared = BadgeService()
    private init() {}

    // [setId: [version: imageUrl2x]]
    private var global:  [String: [String: String]] = [:]
    private var channel: [String: [String: [String: String]]] = [:]   // channelId → setId → version → url
    private var globalsLoaded = false
    private var loadedChannels: Set<String> = []
    /// Titre et description (« Moderator », « 3-Month Subscriber »…), pour la
    /// fiche d'un badge touché. Clé : "set/version" ; canal puis global.
    private var globalTitles: [String: (String, String)] = [:]
    private var channelTitles: [String: [String: (String, String)]] = [:]

    /// Vide les badges chargés pour forcer un rechargement complet.
    /// `channelId` : seule cette chaîne est vidée (avec les globaux), les
    /// autres chats du multi-live gardent leurs badges. nil : toutes.
    func reset(channelId: String? = nil) {
        global.removeAll()
        globalsLoaded = false
        if let channelId {
            channel[channelId] = nil
            channelTitles[channelId] = nil
            loadedChannels.remove(channelId)
        } else {
            channel.removeAll()
            loadedChannels.removeAll()
        }
    }

    // MARK: – Load global badges (Helix)
    /// Lecture en cours : un second appel (réentrance de l'acteur) l'attend
    /// au lieu de redemander les badges en double.
    private var globalLoad: Task<Void, Never>?

    func loadGlobal(token: String?) async {
        guard !globalsLoaded else { return }
        if let running = globalLoad { await running.value; return }
        let task = Task { await self.loadGlobalNow(token: token) }
        globalLoad = task
        await task.value
        globalLoad = nil
    }

    private func loadGlobalNow(token: String?) async {
        guard !globalsLoaded else { return }
        guard let token, !token.isEmpty,
              let url = URL(string: "https://api.twitch.tv/helix/chat/badges/global") else {
            await loadGlobalPublic(); return
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)",  forHTTPHeaderField: "Authorization")
        req.setValue(kHelixClientID,      forHTTPHeaderField: "Client-Id")

        guard let (data, resp) = try? await chatAssetSession.tracedData(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sets = json["data"] as? [[String: Any]] else { await loadGlobalPublic(); return }

        global = parseSets(sets)
        globalTitles = titlesHelix(sets)
        globalsLoaded = true
        logger.success("BADGES", "Badges globaux chargés", "\(global.count) sets")
    }

    // MARK: – Load channel badges (Helix — badges sub perso, bits, etc.)
    func loadChannel(channelId: String, token: String?) async {
        ownChannels.insert(channelId)
        await startChannelLoad(channelId: channelId, token: token)
    }

    /// Lecture en cours par chaîne : un second appel l'attend (les badges
    /// sont là à son retour) au lieu de rentrer les mains vides.
    private var channelLoads: [String: Task<Void, Never>] = [:]

    private func startChannelLoad(channelId: String, token: String?) async {
        if let running = channelLoads[channelId] { await running.value; return }
        guard !loadedChannels.contains(channelId) else { return }
        loadedChannels.insert(channelId)
        let task = Task { await self.fetchChannel(channelId: channelId, token: token) }
        channelLoads[channelId] = task
        await task.value
        channelLoads[channelId] = nil
        // Ni Helix ni GQL n'ont répondu (coupure, erreur 5xx) : nouvel essai
        // 30 s plus tard, une fois — les badges d'abonné manquaient jusqu'au
        // redémarrage de l'app.
        if channel[channelId] == nil, isWanted(channelId) {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await self?.fetchChannel(channelId: channelId, token: token)
            }
        }
    }

    // MARK: – Chat partagé : badges des autres chaînes de la séance
    /// Chaînes ouvertes pour elles-mêmes : gardées le temps de l'app.
    private var ownChannels: Set<String> = []
    /// Chaînes chargées seulement pour le chat partagé → chats qui les tiennent.
    private var guestHolders: [String: Set<String>] = [:]

    /// Badges d'une autre chaîne de la séance de chat partagé de `holder`
    /// (abonnés, bits… de là-bas), pour les messages écrits chez elle.
    func loadSharedChannel(channelId: String, token: String?, holder: String) async {
        guard !channelId.isEmpty else { return }
        guestHolders[channelId, default: []].insert(holder)
        await startChannelLoad(channelId: channelId, token: token)
    }

    /// Comme EmoteService.releaseSharedChannels : nil = toutes celles de `holder`.
    func releaseSharedChannels(_ channelIds: Set<String>? = nil, holder: String) {
        for (channelId, var holders) in guestHolders where channelIds?.contains(channelId) ?? true {
            guard holders.remove(holder) != nil else { continue }
            guestHolders[channelId] = holders.isEmpty ? nil : holders
            if holders.isEmpty, !ownChannels.contains(channelId) { forgetChannel(channelId) }
        }
    }

    /// Chaîne tenue par un chat partagé, relue (« Recharger emotes et badges »).
    func reloadSharedChannel(channelId: String, token: String?) async {
        guard guestHolders[channelId] != nil else { return }
        if channelLoads[channelId] == nil { forgetChannel(channelId) }
        await startChannelLoad(channelId: channelId, token: token)
    }

    private func isWanted(_ channelId: String) -> Bool {
        ownChannels.contains(channelId) || guestHolders[channelId] != nil
    }

    private func forgetChannel(_ channelId: String) {
        channel[channelId] = nil
        channelTitles[channelId] = nil
        loadedChannels.remove(channelId)
    }

    private func fetchChannel(channelId: String, token: String?) async {
        // Chaîne du chat partagé libérée entre-temps (nouvel essai à 30 s).
        guard isWanted(channelId) else { return }
        guard let token, !token.isEmpty, let url = URL(string:
            "https://api.twitch.tv/helix/chat/badges?broadcaster_id=\(channelId)"
        ) else { await loadChannelPublic(channelId: channelId); return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)",  forHTTPHeaderField: "Authorization")
        req.setValue(kHelixClientID,      forHTTPHeaderField: "Client-Id")

        guard let (data, resp) = try? await chatAssetSession.tracedData(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sets = json["data"] as? [[String: Any]] else {
            await loadChannelPublic(channelId: channelId); return
        }

        // Libérée pendant la lecture (séance finie, chat fermé) : rien n'est gardé.
        guard isWanted(channelId) else { return }
        channel[channelId] = parseSets(sets)
        channelTitles[channelId] = titlesHelix(sets)
        logger.success("BADGES", "Badges canal \(channelId) chargés",
                       "\(channel[channelId]?.count ?? 0) sets")
    }

    // MARK: – Repli public (GQL, sans connexion)
    // Helix exige un jeton : sans compte (ou jeton refusé), les badges
    // restaient introuvables et laissaient un trou devant chaque pseudo.
    private func gqlBadges(_ query: String, _ variables: [String: Any]) async -> [String: Any]? {
        guard let url = URL(string: "https://gql.twitch.tv/gql"),
              let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(kGQLClientID, forHTTPHeaderField: "Client-ID")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        guard let (data, _) = try? await chatAssetSession.tracedData(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["data"] as? [String: Any]
    }

    private func parseGQL(_ list: [[String: Any]]) -> [String: [String: String]] {
        var map: [String: [String: String]] = [:]
        for b in list {
            guard let set = b["setID"] as? String, let v = b["version"] as? String,
                  let u = b["imageURL"] as? String, u.hasPrefix("https://") else { continue }
            map[set, default: [:]][v] = u
        }
        return map
    }

    private func loadGlobalPublic() async {
        guard !globalsLoaded,
              let d = await gqlBadges("query { badges { setID version title description imageURL(size: DOUBLE) } }", [:]),
              let list = d["badges"] as? [[String: Any]], !list.isEmpty else { return }
        global = parseGQL(list)
        globalTitles = titlesGQL(list)
        globalsLoaded = true
        logger.success("BADGES", "Badges globaux chargés (GQL)", "\(global.count) sets")
    }

    private func loadChannelPublic(channelId: String) async {
        guard let d = await gqlBadges(
                "query($id: ID!) { user(id: $id) { broadcastBadges { setID version title description imageURL(size: DOUBLE) } } }",
                ["id": channelId]),
              let user = d["user"] as? [String: Any],
              let list = user["broadcastBadges"] as? [[String: Any]], isWanted(channelId) else { return }
        channel[channelId] = parseGQL(list)
        channelTitles[channelId] = titlesGQL(list)
        logger.success("BADGES", "Badges canal \(channelId) chargés (GQL)", "\(channel[channelId]?.count ?? 0) sets")
    }

    // MARK: – Resolve
    /// Retourne l'URL 2x d'un badge (ex: "moderator/1").
    /// Priorité : canal → global → CDN statique (fallback standard)
    func resolve(badgeId: String, channelId: String?) -> String {
        let parts = badgeId.components(separatedBy: "/")
        guard parts.count == 2 else { return "" }
        let setId = parts[0], version = parts[1]

        if let cid = channelId, let url = channel[cid]?[setId]?[version] { return url }
        if let url = global[setId]?[version] { return url }

        // Inconnu : rien. L'adresse « badges/v1/<set>/<version>/2 » n'existe
        // pas chez Twitch (les badges ont des identifiants) : une requête
        // perdue (404) par badge, à chaque ligne du chat.
        return ""
    }

    /// Titre et description d'un badge (canal d'abord), nil si inconnu.
    func info(badgeId: String, channelId: String?) -> (title: String, description: String)? {
        if let cid = channelId, let t = channelTitles[cid]?[badgeId] { return (t.0, t.1) }
        if let t = globalTitles[badgeId] { return (t.0, t.1) }
        return nil
    }

    private func titlesHelix(_ sets: [[String: Any]]) -> [String: (String, String)] {
        var map: [String: (String, String)] = [:]
        for set in sets {
            guard let setId = set["set_id"] as? String,
                  let versions = set["versions"] as? [[String: Any]] else { continue }
            for v in versions {
                guard let vid = v["id"] as? String, let title = v["title"] as? String, !title.isEmpty else { continue }
                map["\(setId)/\(vid)"] = (title, v["description"] as? String ?? "")
            }
        }
        return map
    }

    private func titlesGQL(_ list: [[String: Any]]) -> [String: (String, String)] {
        var map: [String: (String, String)] = [:]
        for b in list {
            guard let set = b["setID"] as? String, let v = b["version"] as? String,
                  let title = b["title"] as? String, !title.isEmpty else { continue }
            map["\(set)/\(v)"] = (title, b["description"] as? String ?? "")
        }
        return map
    }

    // MARK: – Parsing helper
    private func parseSets(_ sets: [[String: Any]]) -> [String: [String: String]] {
        var map: [String: [String: String]] = [:]
        for set in sets {
            guard let setId    = set["set_id"] as? String,
                  let versions = set["versions"] as? [[String: Any]] else { continue }
            var vMap: [String: String] = [:]
            for v in versions {
                guard let vid  = v["id"] as? String,
                      let url  = v["image_url_2x"] as? String else { continue }
                vMap[vid] = url
            }
            map[setId] = vMap
        }
        return map
    }
}
