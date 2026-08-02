import SwiftUI
import AVKit

struct PlayerView: View {
    let streamURL: URL
    @State private var player = AVPlayer()

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            // Sem isto o browse aparece atrás enquanto o stream ainda não desenhou o 1º frame.
            .background(Color.black.ignoresSafeArea())
            .onAppear {
                player.replaceCurrentItem(with: AVPlayerItem(url: streamURL))
                player.play()
            }
            .onDisappear {
                player.pause()
                player.replaceCurrentItem(with: nil)
            }
    }
}
