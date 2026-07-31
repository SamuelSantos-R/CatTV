import Foundation

enum M3UParser {
    static func parse(_ text: String) -> [Channel] {
        var channels: [Channel] = []
        var pending: (name: String, logo: URL?, group: String)?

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
                pending = (name, logo, group)
            } else if !line.isEmpty && !line.hasPrefix("#") {
                if let info = pending, let url = URL(string: line) {
                    channels.append(
                        Channel(name: info.name, logoURL: info.logo, group: info.group, streamURL: url)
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
