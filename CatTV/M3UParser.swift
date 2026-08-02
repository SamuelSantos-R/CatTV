import Foundation

enum M3UParser {
    private static let vlcUserAgent = "#EXTVLCOPT:http-user-agent="

    static func parse(_ text: String) -> [Channel] {
        var channels: [Channel] = []
        var pending: (name: String, logo: URL?, group: String,
                      headers: [String: String], quality: String?)?

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("#EXTINF") {
                let name = line
                    .components(separatedBy: ",")
                    .last
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "Sem nome"
                let logo = attribute("tvg-logo", in: line).flatMap { URL(string: $0) }
                let group = attribute("group-title", in: line) ?? "Geral"
                var headers: [String: String] = [:]
                if let ua = attribute("http-user-agent", in: line) { headers["User-Agent"] = ua }
                if let ref = attribute("http-referrer", in: line) { headers["Referer"] = ref }
                pending = (name, logo, group, headers, attribute("tvg-quality", in: line))
            } else if line.hasPrefix(vlcUserAgent) {
                pending?.headers["User-Agent"] = String(line.dropFirst(vlcUserAgent.count))
            } else if !line.isEmpty && !line.hasPrefix("#") {
                if let info = pending, let url = URL(string: line) {
                    channels.append(
                        Channel(name: info.name, logoURL: info.logo, group: info.group,
                                streamURL: url, headers: info.headers, quality: info.quality)
                    )
                }
                pending = nil
            }
        }

        return channels
    }

    private static func attribute(_ key: String, in line: String) -> String? {
        guard let start = line.range(of: "\(key)=\"") else { return nil }
        let rest = line[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}
