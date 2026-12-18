import Foundation

@MainActor
final class ChannelStore: ObservableObject {
    @Published var channels: [Channel] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    /// A primeira é gerada todo dia testando canal por canal — metade do que a lista
    /// pública anuncia aponta pra servidor morto. A segunda é o original cru, caso o
    /// repositório esteja fora do ar.
    private let playlistURLs = [
        URL(string: "https://raw.githubusercontent.com/SamuelSantos-R/cattv-playlist/main/playlist/br.m3u")!,
        URL(string: "https://iptv-org.github.io/iptv/countries/br.m3u")!,
    ]

    /// Canais que ficam no topo da lista, nesta ordem. Com ~170 canais, sem isto
    /// os principais ficam enterrados no meio da grade.
    private static let pinnedKeywords = ["globo", "cartoon network", "comedy central", "sbt", "record", "band", "redetv", "rede tv", "ge fast", "tv bahia", "fora tedio"]

    static func prioritized(_ channels: [Channel]) -> [Channel] {
        func rank(_ channel: Channel) -> Int {
            let name = channel.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return pinnedKeywords.firstIndex { name.contains($0) } ?? pinnedKeywords.count
        }
        // sorted(by:) não é estável; o índice original desempata e mantém a ordem da playlist.
        return channels.enumerated()
            .sorted { a, b in
                let (ra, rb) = (rank(a.element), rank(b.element))
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        var lastError: String?
        for url in playlistURLs {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    lastError = "Playlist indisponível."
                    continue
                }
                let found = M3UParser.parse(String(decoding: data, as: UTF8.self))
                guard !found.isEmpty else {
                    lastError = "Nenhum canal encontrado na playlist."
                    continue
                }
                channels = Self.prioritized(found)
                return
            } catch {
                lastError = error.localizedDescription
            }
        }

        // Sem internet ou com as duas fontes fora, ainda dá pra listar: vai a cópia
        // do dia do build. Envelhece, mas é melhor que uma tela de erro.
        if let bundled = bundledChannels(), !bundled.isEmpty {
            channels = Self.prioritized(bundled)
            return
        }
        errorMessage = lastError
    }

    private func bundledChannels() -> [Channel]? {
        guard let url = Bundle.main.url(forResource: "canais-br", withExtension: "m3u"),
              let data = try? Data(contentsOf: url) else { return nil }
        return M3UParser.parse(String(decoding: data, as: UTF8.self))
    }
}
