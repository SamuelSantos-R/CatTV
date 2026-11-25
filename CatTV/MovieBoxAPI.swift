import Foundation
import CryptoKit

struct Movie: Identifiable, Hashable {
    let id: String
    let title: String
    let posterURL: URL?
    let year: String?
    let subjectType: Int
    let imdb: String?
    let genres: [String]
}

struct StreamOption: Identifiable, Hashable {
    let id: String
    let resolution: Int
    let codec: String
    let url: URL
    let sizeBytes: Int64
    let requiresMember: Bool
    let season: Int
    let episode: Int

    var isHEVC: Bool {
        let format = codec.lowercased()
        return ["hevc", "265", "hvc1", "hev1"].contains { format.contains($0) }
    }

    var codecLabel: String {
        if isHEVC { return "HEVC" }
        return codec.isEmpty ? "Codec desconhecido" : "H.264"
    }
    var episodeLabel: String { season > 1 ? "T\(season) E\(episode)" : "E\(episode)" }
}

/// Resposta de `subject-api/resource`. Em filme a lista são as qualidades;
/// em série/anime são os episódios, todos na resolução pedida.
struct ResourceSet {
    let options: [StreamOption]
    let resolutions: [Int]
    /// Quantos episódios existem em cada resolução — não é o mesmo número em todas.
    /// Jujutsu Kaisen tem 58 episódios em 720p e só 14 em 1080p.
    let episodesPerResolution: [Int: Int]
    let totalEpisodes: Int
    let hasMore: Bool

    var isEpisodic: Bool { totalEpisodes > 1 }
    var seasons: [Int] { Array(Set(options.map(\.season))).filter { $0 > 0 }.sorted() }

    static let empty = ResourceSet(options: [], resolutions: [], episodesPerResolution: [:],
                                   totalEpisodes: 0, hasMore: false)

    func merging(_ other: ResourceSet) -> ResourceSet {
        ResourceSet(options: options + other.options,
                    resolutions: resolutions.isEmpty ? other.resolutions : resolutions,
                    episodesPerResolution: episodesPerResolution.isEmpty ? other.episodesPerResolution
                                                                         : episodesPerResolution,
                    totalEpisodes: max(totalEpisodes, other.totalEpisodes),
                    hasMore: other.hasMore)
    }
}

struct StreamItem: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    /// Episódios seguintes, tocados em sequência sem o usuário voltar pro detalhe.
    var upNext: [URL] = []
}

struct Dub: Identifiable, Hashable {
    let subjectId: String
    let lanName: String
    let lanCode: String
    let original: Bool
    var id: String { subjectId }

    private var isPortuguese: Bool {
        let name = lanName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return lanCode.lowercased().hasPrefix("pt") || name.contains("portugu")
    }

    private var isSubtitled: Bool { lanName.lowercased().contains("sub") }

    /// Prioriza a dublagem em português e distingue versões legendadas.
    var priority: Int {
        if isPortuguese && !isSubtitled { return 0 }
        if original { return 1 }
        if isPortuguese { return 2 }
        return 3
    }

    /// Rótulo amigável em português.
    var displayName: String {
        let n = lanName.lowercased()
        let c = lanCode.lowercased()
        if isPortuguese && isSubtitled { return "Legendado PT" }
        if n.contains("ptbr") || c == "ptbr" || c == "pt-br" { return "Português (BR)" }
        if isPortuguese { return "Português" }
        if n.contains("original") { return "Áudio original" }
        if n.contains("english") || c == "en" { return "Inglês" }
        if n.contains("hindi") || c == "hi" { return "Hindi" }
        if n.contains("esla") || c.hasPrefix("es") { return "Espanhol" }
        return lanName
    }
}

struct MovieDetail {
    let id: String
    let title: String
    let posterURL: URL?
    let year: String?
    let imdb: String?
    let genre: String?
    let description: String
    let dubs: [Dub]
}

struct Category: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let movies: [Movie]
}

enum MovieTab: String, CaseIterable, Identifiable {
    case movies = "2"
    case shows = "5"
    case anime = "8"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .movies: return "Filmes"
        case .shows: return "Séries"
        case .anime: return "Animes"
        }
    }
}

enum MovieBoxError: Error { case hostsExhausted, badResponse }

actor MovieBoxClient {
    private let hosts = [
        "https://api6.aoneroom.com",
        "https://api5.aoneroom.com",
        "https://api4.aoneroom.com",
        "https://api4sg.aoneroom.com",
        "https://api3.aoneroom.com",
        "https://api6sg.aoneroom.com",
        "https://api.inmoviebox.com",
    ]
    private let retryStatus: Set<Int> = [403, 406, 407, 429, 500, 502, 503, 504]
    private let secretKey = "76iRl07s0xSN9jqmEWAt79EBJZulIQIsV64FZr2O"

    private var activeIdx = 0
    private var token: String?
    private let session: URLSession

    static let streamUserAgent = "com.community.oneroom/50020044 (Linux; U; Android 13; pt_BR; 23078RKD5C; Build/TQ2A.230405.003; Cronet/135.0.7012.3)"
    private let clientInfo = #"{"package_name":"com.community.oneroom","version_name":"3.0.03.0529.03","version_code":50020044,"os":"android","os_version":"13","install_ch":"ps","device_id":"a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6","install_store":"ps","gaid":"11111111-2222-3333-4444-555555555555","brand":"Redmi","model":"23078RKD5C","system_language":"pt","net":"NETWORK_WIFI","region":"BR","timezone":"America/Sao_Paulo","sp_code":"72401","X-Play-Mode":"2"}"#
    private let spoofedIP: String

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
        // Faixas de IP brasileiras — conteúdo/idioma seguem a região.
        let prefixes = ["189.6", "177.32", "179.108", "191.240", "200.147", "201.6", "138.94"]
        let p = prefixes.randomElement()!
        self.spoofedIP = "\(p).\(Int.random(in: 1...254)).\(Int.random(in: 1...254))"
    }

    // MARK: - Public API

    func ensureInit() async {
        if token != nil { return }
        _ = try? await get("/wefeed-mobile-bff/tab-operating?page=1&tabId=0&version=")
    }

    func search(_ query: String) async throws -> [Movie] {
        await ensureInit()
        let body: [String: Any] = [
            "keyword": query, "page": 1, "perPage": 20,
            "subjectType": "All", "tabId": "All",
        ]
        let data = try await post("/wefeed-mobile-bff/subject-api/search/v2", body: body)
        return Self.parseMovies(data)
    }

    /// Sem `resolution` a API entrega os episódios em 360p. É preciso pedir a qualidade.
    func resources(subjectId: String, resolution: Int? = nil, page: Int = 1) async throws -> ResourceSet {
        await ensureInit()
        var path = "/wefeed-mobile-bff/subject-api/resource?subjectId=\(subjectId)&page=\(page)&perPage=20"
        if let resolution { path += "&resolution=\(resolution)" }
        return Self.parseResources(try await get(path))
    }

    /// A lista vem paginada de 20 e o parâmetro `se` é ignorado pela API, então o
    /// seletor de temporada só existe depois de baixar tudo e agrupar aqui.
    func allEpisodes(subjectId: String, resolution: Int?) async throws -> ResourceSet {
        var acc = try await resources(subjectId: subjectId, resolution: resolution, page: 1)
        var page = 1
        while acc.hasMore, page < 12 {
            page += 1
            let next = try await resources(subjectId: subjectId, resolution: resolution, page: page)
            guard !next.options.isEmpty else { break }
            acc = acc.merging(next)
        }
        return acc
    }

    func categories(tab: MovieTab) async throws -> [Category] {
        await ensureInit()
        let data = try await get("/wefeed-mobile-bff/tab-operating?page=1&tabId=\(tab.rawValue)&version=")
        return Self.parseCategories(data)
    }

    func getDetails(subjectId: String) async throws -> MovieDetail {
        await ensureInit()
        let data = try await get("/wefeed-mobile-bff/subject-api/get?subjectId=\(subjectId)")
        return Self.parseDetail(data, fallbackId: subjectId)
    }

    func movieSources(subjectId: String) async throws -> ResourceSet {
        await ensureInit()
        if let details = try? await get("/wefeed-mobile-bff/subject-api/get?subjectId=\(subjectId)") {
            let subject = details["subject"] as? [String: Any]
            let detectors = (details["resourceDetectors"] ?? subject?["resourceDetectors"]) as? [[String: Any]] ?? []
            let files: [[String: Any]] = detectors.flatMap { detector in
                let tiers = detector["resolutionList"] as? [[String: Any]] ?? []
                if !tiers.isEmpty {
                    return tiers.map { tier in detector.merging(tier) { _, value in value } }
                }
                guard let url = detector["downloadUrl"] else { return [] }
                var file = detector
                file["resourceLink"] = url
                file["size"] = detector["firstSize"]
                return [file]
            }
            let sources = Self.parseResources(["list": files])
            if !sources.options.isEmpty { return sources }
        }
        return try await resources(subjectId: subjectId)
    }

    // MARK: - Parsing

    static func parseMovies(_ data: [String: Any]) -> [Movie] {
        var out: [Movie] = []
        var seen = Set<String>()

        func consume(_ subjects: [[String: Any]]) {
            for s in subjects {
                guard let m = movie(from: s, searchResult: true), !seen.contains(m.id) else { continue }
                seen.insert(m.id)
                out.append(m)
            }
        }

        if let results = data["results"] as? [[String: Any]] {
            for sec in results {
                if let subs = sec["subjects"] as? [[String: Any]] { consume(subs) }
            }
        }
        if let subs = data["subjects"] as? [[String: Any]] { consume(subs) }
        if let subs = data["items"] as? [[String: Any]] { consume(subs) }
        return out
    }

    private static func movie(from s: [String: Any], searchResult: Bool = false) -> Movie? {
        guard let id = stringVal(s["subjectId"]) ?? stringVal(s["id"]),
              let rawTitle = s["title"] as? String, !rawTitle.isEmpty,
              searchResult || (s["hasResource"] as? Bool) != false else { return nil }
        let title = searchResult ? rawTitle : cleanTitle(rawTitle)
        var poster: URL?
        if let cover = s["cover"] as? [String: Any], let u = cover["url"] as? String {
            poster = URL(string: u)
        }
        var year: String?
        if let rd = s["releaseDate"] as? String, rd.count >= 4 { year = String(rd.prefix(4)) }
        let stype = intVal(s["subjectType"])
        let imdb = stringVal(s["imdbRatingValue"])
        let genres = ((s["genre"] as? String) ?? "")
            .components(separatedBy: ",")
            .map { normalizeGenre($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
        return Movie(id: id, title: title, posterURL: poster, year: year,
                     subjectType: stype, imdb: imdb, genres: genres)
    }

    /// A API mistura pt-BR e inglês e tem sinônimos ("Filme de ação" vs "Ação").
    private static func normalizeGenre(_ g: String) -> String {
        switch g.lowercased() {
        case "horror": return "Terror"
        case "action", "filme de ação", "filme de acao": return "Ação"
        case "mystery": return "Mistério"
        case "sci-fi", "science fiction": return "Ficção Científica"
        case "adventure": return "Aventura"
        case "comedy": return "Comédia"
        case "animation": return "Animação"
        case "crime": return "Crime"
        case "drama": return "Drama"
        case "family": return "Família"
        case "fantasy": return "Fantasia"
        case "romance": return "Romance"
        default: return g
        }
    }

    /// Teto de fileiras — segura a memória do Apple TV HD (A8). A fileira só desenha os
    /// primeiros, então a categoria guarda o gênero inteiro pro "Ver mais".
    static let maxCategories = 11
    private static let minMoviesPerCategory = 6
    private static let trendingSize = 14

    /// Ordem de exibição das fileiras; gêneros fora da lista vão pro fim.
    private static let genreOrder = [
        "Ação", "Aventura", "Comédia", "Drama", "Terror", "Crime", "Mistério",
        "Romance", "Ficção Científica", "Fantasia", "Animação", "Anime", "Família",
    ]

    /// A API devolve fileiras curadas com emoji no nome e o mesmo título repetido em
    /// várias delas. Aqui o catálogo da aba vira um pool único e é reagrupado por gênero,
    /// então cada título aparece em exatamente uma fileira.
    static func parseCategories(_ data: [String: Any]) -> [Category] {
        guard let items = data["items"] as? [[String: Any]] else { return [] }

        var pool: [Movie] = []
        var seen = Set<String>()
        for it in items {
            for s in (it["subjects"] as? [[String: Any]]) ?? [] {
                guard let m = movie(from: s), seen.insert(m.id).inserted else { continue }
                pool.append(m)
            }
        }
        guard !pool.isEmpty else { return [] }

        // A ordem do pool segue a da API, então o começo é o que está em alta.
        let trending = Array(pool.prefix(trendingSize))
        let used = Set(trending.map(\.id))
        var out = [Category(title: "Em alta", movies: trending)]

        // "Anime" é formato, não gênero: se fosse chave, a aba inteira virava uma fileira só.
        var buckets: [String: [Movie]] = [:]
        for m in pool where !used.contains(m.id) {
            let key = m.genres.first { $0 != "Anime" } ?? m.genres.first ?? "Outros"
            buckets[key, default: []].append(m)
        }

        // Gênero com fileira curta demais: o título vai pro próximo gênero dele que tenha volume.
        for key in buckets.keys.sorted() where (buckets[key]?.count ?? 0) < minMoviesPerCategory {
            let orphans = buckets.removeValue(forKey: key) ?? []
            for m in orphans {
                let alt = m.genres.first { $0 != key && $0 != "Anime" && (buckets[$0]?.count ?? 0) >= minMoviesPerCategory }
                buckets[alt ?? "Outros", default: []].append(m)
            }
        }

        let ordered = buckets.keys.sorted { a, b in
            let ia = genreOrder.firstIndex(of: a) ?? genreOrder.count
            let ib = genreOrder.firstIndex(of: b) ?? genreOrder.count
            if ia != ib { return ia < ib }
            return (buckets[a]?.count ?? 0) > (buckets[b]?.count ?? 0)
        }
        for key in ordered {
            guard let ms = buckets[key], ms.count >= minMoviesPerCategory else { continue }
            out.append(Category(title: key, movies: ms))
            if out.count >= maxCategories { break }
        }
        return out
    }

    static func parseDetail(_ data: [String: Any], fallbackId: String) -> MovieDetail {
        // A resposta pode vir em "subject" ou direto na raiz.
        let s = (data["subject"] as? [String: Any]) ?? data
        let id = stringVal(s["subjectId"]) ?? fallbackId
        let title = cleanTitle((s["title"] as? String) ?? "")
        var poster: URL?
        if let cover = s["cover"] as? [String: Any], let u = cover["url"] as? String {
            poster = URL(string: u)
        }
        var year: String?
        if let rd = s["releaseDate"] as? String, rd.count >= 4 { year = String(rd.prefix(4)) }
        let imdb = stringVal(s["imdbRatingValue"])
        let description = (s["description"] as? String) ?? (s["synopsis"] as? String) ?? ""

        var genre: String?
        if let g = s["genre"] as? String, !g.isEmpty {
            genre = g
        } else if let arr = s["genres"] as? [Any] {
            let names = arr.compactMap { item -> String? in
                if let str = item as? String { return str }
                if let d = item as? [String: Any] { return d["name"] as? String }
                return nil
            }
            if !names.isEmpty { genre = names.joined(separator: ", ") }
        }

        let subjectDubs = s["dubs"] as? [[String: Any]] ?? []
        let rootDubs = data["dubs"] as? [[String: Any]] ?? []
        var seenDubs = Set<String>()
        let dubs = (subjectDubs + rootDubs).compactMap { row -> Dub? in
            guard let subjectId = stringVal(row["subjectId"]) else { return nil }
            let code = row["lanCode"] as? String ?? ""
            let name = row["lanName"] as? String ?? code
            return Dub(subjectId: subjectId, lanName: name.isEmpty ? "Idioma não informado" : name,
                       lanCode: code, original: row["original"] as? Bool ?? false)
        }.sorted { $0.priority < $1.priority }
         .filter { seenDubs.insert($0.subjectId).inserted }

        return MovieDetail(id: id, title: title, posterURL: poster, year: year,
                           imdb: imdb, genre: genre, description: description, dubs: dubs)
    }

    private static func parseResources(_ data: [String: Any]) -> ResourceSet {
        let list = data["list"] as? [[String: Any]] ?? []
        var out: [StreamOption] = []
        for r in list {
            guard let link = (r["resourceLink"] ?? r["downloadUrl"]) as? String,
                  let url = URL(string: link), let host = url.host,
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  !(host == "macdn.aoneroom.com" && url.path.hasPrefix("/other/"))
            else { continue }
            let resolution = intVal(r["resolution"])
            let codec = (r["codecName"] as? String) ?? ""
            let path = url.path.lowercased()
            let inferredCodec = path.contains("/h265/") ? "HEVC" : path.contains("/h264/") ? "H.264" : ""
            out.append(StreamOption(id: link,
                                    resolution: resolution,
                                    codec: codec.isEmpty ? inferredCodec : codec,
                                    url: url,
                                    sizeBytes: Int64(stringVal(r["size"]) ?? "0") ?? 0,
                                    requiresMember: intVal(r["requireMemberType"]) != 0,
                                    season: intVal(r["se"]),
                                    episode: intVal(r["ep"])))
        }

        let total = intVal(data["totalEpisode"])
        let hasMore = ((data["pager"] as? [String: Any])?["hasMore"] as? Bool) ?? false

        let collection = (data["collectionResolutions"] as? [[String: Any]]) ?? []
        var perResolution: [Int: Int] = [:]
        for c in collection where intVal(c["resolution"]) > 0 {
            perResolution[intVal(c["resolution"])] = intVal(c["epNum"])
        }
        var resolutions = collection.map { intVal($0["resolution"]) }
        if resolutions.isEmpty { resolutions = out.map(\.resolution) }
        resolutions = Array(Set(resolutions.filter { $0 > 0 })).sorted(by: >)

        var seenURLs = Set<URL>()
        out = out.filter { seenURLs.insert($0.url).inserted }
        out.sort { a, b in
            if !Decoder.supportsHEVC, a.isHEVC != b.isHEVC { return !a.isHEVC }
            return a.resolution > b.resolution
        }
        if total > 1 {
            // O mesmo episódio aparece várias vezes, uma por fonte. Fica a primeira,
            // que a ordenação acima já deixou como a melhor.
            var seen = Set<[Int]>()
            out = out.filter { seen.insert([$0.season, $0.episode]).inserted }
            out.sort { ($0.season, $0.episode) < ($1.season, $1.episode) }
        }
        return ResourceSet(options: out, resolutions: resolutions,
                           episodesPerResolution: perResolution,
                           totalEpisodes: total, hasMore: hasMore)
    }

    /// Remove sufixo de idioma tipo " [Portuguese]" / " [Hindi]" do título.
    static func cleanTitle(_ t: String) -> String {
        guard let open = t.lastIndex(of: "["), t.hasSuffix("]") else { return t }
        let cleaned = String(t[..<open]).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? t : cleaned
    }

    private static func stringVal(_ v: Any?) -> String? {
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let i = v as? Int { return String(i) }
        if let n = v as? Int64 { return String(n) }
        if let d = v as? Double { return String(Int64(d)) }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intVal(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) ?? 0 }
        return 0
    }

    // MARK: - Signed transport

    private func get(_ pathAndQuery: String) async throws -> [String: Any] {
        try await request(method: "GET", pathAndQuery: pathAndQuery, body: nil)
    }

    private func post(_ pathAndQuery: String, body: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let str = String(decoding: data, as: UTF8.self)
        return try await request(method: "POST", pathAndQuery: pathAndQuery, body: str)
    }

    private func request(method: String, pathAndQuery: String, body: String?) async throws -> [String: Any] {
        for i in 0..<hosts.count {
            let idx = (activeIdx + i) % hosts.count
            let urlString = hosts[idx] + pathAndQuery
            guard let url = URL(string: urlString) else { continue }

            var req = URLRequest(url: url)
            req.httpMethod = method
            for (k, v) in signedHeaders(method: method, urlString: urlString, body: body) {
                req.setValue(v, forHTTPHeaderField: k)
            }
            if let body { req.httpBody = body.data(using: .utf8) }

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { continue }
                absorbToken(http)
                if retryStatus.contains(http.statusCode) { continue }
                guard (200..<300).contains(http.statusCode) else { continue }
                activeIdx = idx
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MovieBoxError.badResponse
                }
                if let inner = json["data"] as? [String: Any] { return inner }
                return json
            } catch {
                continue
            }
        }
        throw MovieBoxError.hostsExhausted
    }

    private func absorbToken(_ http: HTTPURLResponse) {
        guard let xUser = http.value(forHTTPHeaderField: "x-user"),
              let d = xUser.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let t = json["token"] as? String, !t.isEmpty else { return }
        token = t
    }

    // MARK: - Crypto

    private func signedHeaders(method: String, urlString: String, body: String?) -> [String: String] {
        let ts = UInt64(Date().timeIntervalSince1970 * 1000)
        var headers: [String: String] = [
            "User-Agent": Self.streamUserAgent,
            "Accept": "application/json",
            "Accept-Language": "pt-BR",
            "Content-Type": "application/json",
            "Connection": "keep-alive",
            "X-Client-Token": clientToken(ts),
            "x-tr-signature": signature(method: method, urlString: urlString, body: body, ts: ts),
            "X-Client-Info": clientInfo,
            "X-Client-Status": "0",
            "X-Forwarded-For": spoofedIP,
        ]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        return headers
    }

    private func clientToken(_ ts: UInt64) -> String {
        let reversed = String(String(ts).reversed())
        return "\(ts),\(md5Hex(Data(reversed.utf8)))"
    }

    private func signature(method: String, urlString: String, body: String?, ts: UInt64) -> String {
        let canonicalURL = canonical(urlString)
        let bodyLen: String
        let bodyHash: String
        if let body {
            let bytes = Array(body.utf8)
            let truncated = bytes.count > 102_400 ? Array(bytes[0..<102_400]) : bytes
            bodyLen = String(bytes.count)
            bodyHash = md5Hex(Data(truncated))
        } else {
            bodyLen = ""
            bodyHash = ""
        }
        let lines = [method.uppercased(), "application/json", "application/json",
                     bodyLen, String(ts), bodyHash, canonicalURL]
        let canonicalStr = lines.joined(separator: "\n")

        let keyData = Data(base64Encoded: secretKey) ?? Data()
        let mac = HMAC<Insecure.MD5>.authenticationCode(for: Data(canonicalStr.utf8),
                                                        using: SymmetricKey(data: keyData))
        let sigB64 = Data(mac).base64EncodedString()
        return "\(ts)|2|\(sigB64)"
    }

    private func canonical(_ urlString: String) -> String {
        guard let comps = URLComponents(string: urlString) else { return "" }
        let path = comps.path
        guard let items = comps.queryItems, !items.isEmpty else { return path }
        let sorted = items
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value ?? "")" }
            .joined(separator: "&")
        return "\(path)?\(sorted)"
    }

    private func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
