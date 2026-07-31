import Foundation
import CryptoKit

struct Movie: Identifiable, Hashable {
    let id: String
    let title: String
    let posterURL: URL?
    let year: String?
    let subjectType: Int
    let imdb: String?
}

struct StreamOption: Identifiable, Hashable {
    let id: String
    let resolution: Int
    let codec: String
    let url: URL
    let sizeBytes: Int64
    let requiresMember: Bool

    var isHEVC: Bool { codec.lowercased().contains("hevc") || codec.lowercased().contains("265") }
}

struct StreamItem: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

struct Dub: Identifiable, Hashable {
    let subjectId: String
    let lanName: String
    let lanCode: String
    let original: Bool
    var id: String { subjectId }

    /// Português-BR primeiro, depois original, depois o resto.
    var priority: Int {
        if lanCode.lowercased().hasPrefix("pt") { return 0 }
        if original { return 1 }
        return 2
    }

    /// Rótulo amigável em português.
    var displayName: String {
        let n = lanName.lowercased()
        let c = lanCode.lowercased()
        if n.contains("ptbr") || c == "ptbr" || c == "pt-br" { return "Português (dub)" }
        if n.contains("portuguese"), n.contains("sub") { return "Legendado PT" }
        if c.hasPrefix("pt") || n.contains("portuguese") { return "Português" }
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

    private let userAgent = "com.community.oneroom/50020044 (Linux; U; Android 13; pt_BR; 23078RKD5C; Build/TQ2A.230405.003; Cronet/135.0.7012.3)"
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

    func resources(subjectId: String) async throws -> [StreamOption] {
        await ensureInit()
        let path = "/wefeed-mobile-bff/subject-api/resource?subjectId=\(subjectId)&page=1&perPage=20"
        let data = try await get(path)
        return Self.parseResources(data)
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

    // MARK: - Parsing

    static func parseMovies(_ data: [String: Any]) -> [Movie] {
        var out: [Movie] = []
        var seen = Set<String>()

        func consume(_ subjects: [[String: Any]]) {
            for s in subjects {
                guard let m = movie(from: s), !seen.contains(m.id) else { continue }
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

    private static func movie(from s: [String: Any]) -> Movie? {
        guard let id = stringVal(s["subjectId"]) ?? stringVal(s["id"]),
              let rawTitle = s["title"] as? String, !rawTitle.isEmpty else { return nil }
        let title = cleanTitle(rawTitle)
        var poster: URL?
        if let cover = s["cover"] as? [String: Any], let u = cover["url"] as? String {
            poster = URL(string: u)
        }
        var year: String?
        if let rd = s["releaseDate"] as? String, rd.count >= 4 { year = String(rd.prefix(4)) }
        let stype = intVal(s["subjectType"])
        let imdb = stringVal(s["imdbRatingValue"])
        return Movie(id: id, title: title, posterURL: poster, year: year, subjectType: stype, imdb: imdb)
    }

    /// Máx. de categorias e de filmes por categoria — segura a memória do Apple TV HD (A8).
    static let maxCategories = 8
    static let maxMoviesPerCategory = 24

    static func parseCategories(_ data: [String: Any]) -> [Category] {
        guard let items = data["items"] as? [[String: Any]] else { return [] }
        var out: [Category] = []
        for it in items {
            guard let subs = it["subjects"] as? [[String: Any]], !subs.isEmpty else { continue }
            let title = (it["title"] as? String) ?? ""
            if title.isEmpty { continue }
            var movies: [Movie] = []
            var seen = Set<String>()
            for s in subs {
                guard let m = movie(from: s), !seen.contains(m.id) else { continue }
                seen.insert(m.id)
                movies.append(m)
                if movies.count >= maxMoviesPerCategory { break }
            }
            if !movies.isEmpty { out.append(Category(title: title, movies: movies)) }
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

        var dubs: [Dub] = []
        if let rawDubs = s["dubs"] as? [[String: Any]] ?? (data["dubs"] as? [[String: Any]]) {
            for d in rawDubs {
                guard let sid = stringVal(d["subjectId"]) else { continue }
                let name = (d["lanName"] as? String) ?? (d["lanCode"] as? String) ?? "?"
                let code = (d["lanCode"] as? String) ?? ""
                let original = (d["original"] as? Bool) ?? false
                dubs.append(Dub(subjectId: sid, lanName: name, lanCode: code, original: original))
            }
        }
        dubs.sort { $0.priority < $1.priority }

        return MovieDetail(id: id, title: title, posterURL: poster, year: year,
                           imdb: imdb, genre: genre, description: description, dubs: dubs)
    }

    private static func parseResources(_ data: [String: Any]) -> [StreamOption] {
        let list = data["list"] as? [[String: Any]] ?? []
        var out: [StreamOption] = []
        for r in list {
            guard let link = r["resourceLink"] as? String, let url = URL(string: link) else { continue }
            let res = intVal(r["resolution"])
            let codec = (r["codecName"] as? String) ?? ""
            let size = Int64(stringVal(r["size"]) ?? "0") ?? 0
            let member = intVal(r["requireMemberType"]) != 0
            let rid = stringVal(r["resourceId"]) ?? UUID().uuidString
            out.append(StreamOption(id: rid, resolution: res, codec: codec, url: url,
                                    sizeBytes: size, requiresMember: member))
        }
        // A1625 (A8) tem HEVC só por software: prioriza h264, depois maior resolução.
        return out.sorted { a, b in
            if a.isHEVC != b.isHEVC { return !a.isHEVC }
            return a.resolution > b.resolution
        }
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
            "User-Agent": userAgent,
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
