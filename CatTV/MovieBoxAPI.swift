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

    private let userAgent = "com.community.oneroom/50020044 (Linux; U; Android 13; en_US; 23078RKD5C; Build/TQ2A.230405.003; Cronet/135.0.7012.3)"
    private let clientInfo = #"{"package_name":"com.community.oneroom","version_name":"3.0.03.0529.03","version_code":50020044,"os":"android","os_version":"13","install_ch":"ps","device_id":"a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6","install_store":"ps","gaid":"11111111-2222-3333-4444-555555555555","brand":"Redmi","model":"23078RKD5C","system_language":"en","net":"NETWORK_WIFI","region":"US","timezone":"America/New_York","sp_code":"40401","X-Play-Mode":"2"}"#
    private let spoofedIP: String

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
        let prefixes = ["103.241", "49.36", "117.195", "106.198", "122.162", "157.32", "182.70"]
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
              let title = s["title"] as? String, !title.isEmpty else { return nil }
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
