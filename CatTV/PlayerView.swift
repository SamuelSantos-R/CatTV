import SwiftUI
import AVKit
import VideoToolbox

/// Usado para ordenar fontes e avisar sobre HEVC em aparelhos sem decodificação por hardware.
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

    @Environment(\.dismiss) private var dismiss
    @State private var player = AVQueuePlayer()
    @State private var playbackError: String?

    var body: some View {
        PlayerSurface(player: player, isLive: isLive)
            .ignoresSafeArea()
            // Sem isto o browse aparece atrás enquanto o stream ainda não desenhou o 1º frame.
            .background(Color.black.ignoresSafeArea())
            .task {
                player.removeAllItems()
                for url in [streamURL] + upNext {
                    let item = AVPlayerItem(asset: asset(for: url))
                    if !isLive { item.preferredForwardBufferDuration = 5 }
                    player.insert(item, after: nil)
                }
                player.play()
                if !isLive { await monitorPlayback() }
            }
            .alert("Falha na reprodução", isPresented: Binding(
                get: { playbackError != nil },
                set: { if !$0 { playbackError = nil } }
            )) {
                Button("Voltar") { dismiss() }
            } message: {
                Text(playbackError ?? "")
            }
            .onDisappear {
                player.pause()
                player.removeAllItems()
            }
    }

    @MainActor
    private func monitorPlayback() async {
        let clock = ContinuousClock()
        var waitingSince: ContinuousClock.Instant?
        var observedItem: AVPlayerItem?

        while !Task.isCancelled {
            guard let item = player.currentItem else { return }
            if item !== observedItem {
                observedItem = item
                waitingSince = nil
            }
            if item.status == .failed || player.status == .failed {
                playbackError = item.error?.localizedDescription
                    ?? player.error?.localizedDescription
                    ?? "Não foi possível abrir esta fonte."
            } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                if waitingSince == nil { waitingSince = clock.now }
                if let waitingSince, waitingSince.duration(to: clock.now) >= .seconds(25) {
                    playbackError = "A fonte ficou 25 segundos sem iniciar ou retomar. Tente outra qualidade."
                }
            } else {
                waitingSince = nil
            }

            if playbackError != nil {
                player.pause()
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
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
