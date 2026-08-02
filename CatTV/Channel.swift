import Foundation

struct Channel: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let logoURL: URL?
    let group: String
    let streamURL: URL
    /// Alguns CDNs recusam o player se não vier o User-Agent ou o Referer que
    /// esperam. Vem dos atributos http-* da playlist.
    var headers: [String: String] = [:]
    var quality: String?
}
