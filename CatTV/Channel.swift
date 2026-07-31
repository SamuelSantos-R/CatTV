import Foundation

struct Channel: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let logoURL: URL?
    let group: String
    let streamURL: URL
}
