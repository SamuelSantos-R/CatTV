import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            LiveTVView()
                .tabItem { Label("Ao Vivo", systemImage: "tv") }
            MoviesView()
                .tabItem { Label("Filmes", systemImage: "film") }
        }
    }
}

struct LiveTVView: View {
    @StateObject private var store = ChannelStore()
    @State private var selected: Channel?

    private let columns = [GridItem(.adaptive(minimum: 280), spacing: 48)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("CatTV — Brasil")
        }
        .task {
            if store.channels.isEmpty { await store.load() }
        }
        .fullScreenCover(item: $selected) { channel in
            PlayerView(streamURL: channel.streamURL)
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading {
            ProgressView("Carregando canais...")
        } else if let error = store.errorMessage {
            VStack(spacing: 24) {
                Text("Erro ao carregar").font(.title2)
                Text(error).foregroundStyle(.secondary)
                Button("Tentar de novo") { Task { await store.load() } }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 48) {
                    ForEach(store.channels) { channel in
                        Button {
                            selected = channel
                        } label: {
                            ChannelCard(channel: channel)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(60)
            }
        }
    }
}

struct ChannelCard: View {
    let channel: Channel

    var body: some View {
        VStack(spacing: 16) {
            AsyncImage(url: channel.logoURL) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                Image(systemName: "tv")
                    .font(.system(size: 64))
                    .foregroundStyle(.secondary)
            }
            .frame(height: 150)
            .padding(24)

            Text(channel.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(width: 280, height: 260)
    }
}
