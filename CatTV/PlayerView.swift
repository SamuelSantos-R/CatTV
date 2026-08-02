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

    @State private var player = AVQueuePlayer()

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            // Sem isto o browse aparece atrás enquanto o stream ainda não desenhou o 1º frame.
            .background(Color.black.ignoresSafeArea())
            .onAppear {
                player.removeAllItems()
                for url in [streamURL] + upNext {
                    player.insert(AVPlayerItem(url: url), after: nil)
                }
                player.play()
            }
            .onDisappear {
                player.pause()
                player.removeAllItems()
            }
    }
}
