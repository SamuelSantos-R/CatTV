import SwiftUI
import AVKit
import VideoToolbox

/// O A8 do Apple TV HD não traz decodificador HEVC: o áudio toca normal e o vídeo
/// fica preto. Num Apple TV 4K isto é verdadeiro e nada muda.
enum Decoder {
    static let supportsHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
}

struct PlayerView: View {
    let streamURL: URL
    /// Episódios seguintes: o AVQueuePlayer emenda cada um no fim do anterior.
    var upNext: [URL] = []
    /// Canais de IPTV que só respondem com o User-Agent ou o Referer que o CDN espera.
    var headers: [String: String] = [:]

    @State private var player = AVQueuePlayer()

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            // Sem isto o browse aparece atrás enquanto o stream ainda não desenhou o 1º frame.
            .background(Color.black.ignoresSafeArea())
            .onAppear {
                player.removeAllItems()
                for url in [streamURL] + upNext {
                    player.insert(AVPlayerItem(asset: asset(for: url)), after: nil)
                }
                player.play()
            }
            .onDisappear {
                player.pause()
                player.removeAllItems()
            }
    }

    private func asset(for url: URL) -> AVURLAsset {
        guard !headers.isEmpty else { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }
}
