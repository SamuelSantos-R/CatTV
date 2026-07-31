import SwiftUI

@MainActor
final class MovieStore: ObservableObject {
    @Published var movies: [Movie] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    @Published var options: [StreamOption] = []
    @Published var loadingOptions = false
    @Published var optionsMovie: Movie?

    private let client = MovieBoxClient()

    func search(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            movies = try await client.search(q)
            if movies.isEmpty { errorMessage = "Nada encontrado para \"\(q)\"." }
        } catch {
            errorMessage = "Falha na busca. Tenta de novo."
        }
    }

    func loadOptions(for movie: Movie) async {
        optionsMovie = movie
        options = []
        loadingOptions = true
        defer { loadingOptions = false }
        options = (try? await client.resources(subjectId: movie.id)) ?? []
    }

    func clearOptions() {
        optionsMovie = nil
        options = []
    }
}

struct MoviesView: View {
    @StateObject private var store = MovieStore()
    @State private var query = ""
    @State private var stream: StreamItem?
    @State private var searchTask: Task<Void, Never>?

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 40)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Filmes & Séries")
        }
        .searchable(text: $query, prompt: "Buscar filmes e séries")
        .onSubmit(of: .search) { runSearch(query) }
        .onChange(of: query) { newValue in
            searchTask?.cancel()
            let q = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.count >= 2 else { return }
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled { await store.search(q) }
            }
        }
        .sheet(item: $store.optionsMovie) { movie in
            OptionsSheet(store: store, movie: movie) { option in
                store.clearOptions()
                stream = StreamItem(url: option.url, title: movie.title)
            }
        }
        .fullScreenCover(item: $stream) { item in
            PlayerView(streamURL: item.url)
        }
    }

    private func runSearch(_ q: String) {
        searchTask?.cancel()
        searchTask = Task { await store.search(q) }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading {
            ProgressView("Buscando...")
        } else if let error = store.errorMessage, store.movies.isEmpty {
            VStack(spacing: 20) {
                Image(systemName: "magnifyingglass").font(.system(size: 56)).foregroundStyle(.secondary)
                Text(error).foregroundStyle(.secondary)
            }
        } else if store.movies.isEmpty {
            VStack(spacing: 20) {
                Image(systemName: "film.stack").font(.system(size: 64)).foregroundStyle(.secondary)
                Text("Busca um filme ou série pra começar.").foregroundStyle(.secondary)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 48) {
                    ForEach(store.movies) { movie in
                        Button {
                            Task { await store.loadOptions(for: movie) }
                        } label: {
                            MovieCard(movie: movie)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(60)
            }
        }
    }
}

struct MovieCard: View {
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AsyncImage(url: movie.posterURL) { image in
                image.resizable().aspectRatio(2.0 / 3.0, contentMode: .fill)
            } placeholder: {
                ZStack {
                    Color.gray.opacity(0.2)
                    Image(systemName: "film").font(.system(size: 48)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 220, height: 330)
            .clipped()
            .cornerRadius(12)

            Text(movie.title)
                .font(.caption)
                .lineLimit(2)
            if let year = movie.year {
                Text(year).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 220)
    }
}

struct OptionsSheet: View {
    @ObservedObject var store: MovieStore
    let movie: Movie
    let onPick: (StreamOption) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if store.loadingOptions {
                    ProgressView("Carregando qualidades...")
                } else if store.options.isEmpty {
                    Text("Sem fontes disponíveis pra este título.")
                        .foregroundStyle(.secondary)
                } else {
                    List(store.options) { option in
                        Button {
                            onPick(option)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(option.resolution)p")
                                        .font(.headline)
                                    Text(codecLabel(option))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(sizeLabel(option.sizeBytes))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(movie.title)
        }
    }

    private func codecLabel(_ o: StreamOption) -> String {
        o.isHEVC ? "HEVC · pode travar no Apple TV HD" : "H.264 · recomendado"
    }

    private func sizeLabel(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}
