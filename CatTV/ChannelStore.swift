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
                channels = found
                return
            } catch {
                lastError = error.localizedDescription
            }
        }

        // Sem internet ou com as duas fontes fora, ainda dá pra listar: vai a cópia
        // do dia do build. Envelhece, mas é melhor que uma tela de erro.
        if let bundled = bundledChannels(), !bundled.isEmpty {
            channels = bundled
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
