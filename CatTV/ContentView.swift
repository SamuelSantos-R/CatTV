import SwiftUI

enum Theme {
    /// Toda tela pinta este fundo. Em tvOS a view empilhada não ganha fundo do
    /// sistema, e deixar o padrão em umas e preto em outras destoava.
    static let background = Color(red: 0.07, green: 0.08, blue: 0.10)
}

struct ContentView: View {
    var body: some View {
        TabView {
            MoviesView()
                .tabItem { Label("Streaming", systemImage: "play.rectangle.on.rectangle") }
            LiveTVView()
                .tabItem { Label("Ao Vivo", systemImage: "dot.radiowaves.left.and.right") }
        }
    }
}

struct LiveTVView: View {
    @StateObject private var store = ChannelStore()
    @State private var selected: Channel?

    private let columns = [GridItem(.adaptive(minimum: 300), spacing: 40)]

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                content
            }
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            if store.channels.isEmpty { await store.load() }
        }
        .fullScreenCover(item: $selected) { channel in
            PlayerView(streamURL: channel.streamURL, headers: channel.headers, isLive: true)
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
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ao Vivo")
                        .font(.largeTitle).bold()
                    Text("\(store.channels.count) canais")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.bottom, 12)

                    LazyVGrid(columns: columns, spacing: 40) {
                        ForEach(store.channels) { channel in
                            ChannelTile(channel: channel) { selected = channel }
                        }
                    }
                }
                .padding(60)
            }
        }
    }
}

struct ChannelTile: View {
    let channel: Channel
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            card
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
    }

    private var card: some View {
        VStack(spacing: 14) {
            ZStack {
                LinearGradient(
                    colors: [Color(white: 0.16), Color(white: 0.08)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                AsyncImage(url: channel.logoURL) { image in
                    image.resizable().aspectRatio(contentMode: .fit)
                } placeholder: {
                    Image(systemName: "tv")
                        .font(.system(size: 56))
                        .foregroundStyle(.secondary)
                }
                .padding(28)
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.95 : 0.08), lineWidth: focused ? 4 : 1)
            )

            Text(channel.name)
                .font(.callout)
                .lineLimit(1)
                .foregroundStyle(focused ? .primary : .secondary)
                .frame(maxWidth: .infinity)
        }
        .frame(width: 300)
        .scaleEffect(focused ? 1.06 : 1.0)
        .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: focused ? 22 : 0, y: 12)
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}
