import Foundation

@MainActor
final class ChannelStore: ObservableObject {
    @Published var channels: [Channel] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let playlistURL = URL(string: "https://iptv-org.github.io/iptv/countries/br.m3u")!

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let (data, _) = try await URLSession.shared.data(from: playlistURL)
            let text = String(decoding: data, as: UTF8.self)
            channels = M3UParser.parse(text)
            if channels.isEmpty {
                errorMessage = "Nenhum canal encontrado na playlist."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
