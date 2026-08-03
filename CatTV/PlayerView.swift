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
    /// Liga os botões de voltar. Só faz sentido em transmissão ao vivo.
    var isLive = false

    @State private var player = AVQueuePlayer()

    var body: some View {
        PlayerSurface(player: player, isLive: isLive)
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

/// `VideoPlayer` não expõe a barra de transporte, e é nela que os botões de voltar moram.
private struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVQueuePlayer
    let isLive: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        if isLive {
            controller.transportBarCustomMenuItems = [
                rewindAction(seconds: 60, player: player),
                rewindAction(seconds: 15, player: player),
                liveAction(player: player),
            ]
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}

/// A janela de DVR do IPTV brasileiro é curta e varia por canal — de 8s na Globo a
/// uns 2min nos melhores. Pedir antes do início derruba o stream, então trava no piso.
private func rewindAction(seconds: Double, player: AVPlayer) -> UIAction {
    UIAction(title: "−\(Int(seconds))s", image: UIImage(systemName: "gobackward")) { _ in
        guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return }
        let target = CMTimeSubtract(player.currentTime(),
                                    CMTime(seconds: seconds, preferredTimescale: 600))
        player.seek(to: CMTimeMaximum(target, range.start),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

private func liveAction(player: AVPlayer) -> UIAction {
    UIAction(title: "Ao vivo", image: UIImage(systemName: "dot.radiowaves.left.and.right")) { _ in
        guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return }
        player.seek(to: range.end, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            player.play()
        }
    }
}
