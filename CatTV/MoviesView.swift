import SwiftUI

@MainActor
final class MovieStore: ObservableObject {
    @Published var movies: [Movie] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var searchActive = false

    @Published var tab: MovieTab = .movies
    @Published var categories: [Category] = []
    @Published var loadingCategories = false

    private let client = MovieBoxClient()
    private var categoryCache: [MovieTab: [Category]] = [:]

    func search(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchActive = true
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

    func clearSearch() {
        searchActive = false
        movies = []
        errorMessage = nil
    }

    func loadCategories(_ tab: MovieTab) async {
        self.tab = tab
        if let cached = categoryCache[tab] {
            categories = cached
            return
        }
        categories = []
        loadingCategories = true
        defer { loadingCategories = false }
        let cats = (try? await client.categories(tab: tab)) ?? []
        categoryCache[tab] = cats
        categories = cats
    }

    func makeClient() -> MovieBoxClient { client }
}

@MainActor
final class DetailStore: ObservableObject {
    @Published var detail: MovieDetail?
    @Published var loadingDetail = false

    @Published var selectedDub: Dub?
    @Published var options: [StreamOption] = []
    @Published var loadingOptions = false

    private let client: MovieBoxClient
    private let baseMovie: Movie

    init(movie: Movie, client: MovieBoxClient) {
        self.baseMovie = movie
        self.client = client
    }

    /// subjectId da dublagem escolhida, ou do próprio filme se não houver dubs.
    private var activeSubjectId: String { selectedDub?.subjectId ?? baseMovie.id }

    func load() async {
        guard detail == nil else { return }
        loadingDetail = true
        defer { loadingDetail = false }
        detail = try? await client.getDetails(subjectId: baseMovie.id)
        // Idioma padrão: primeiro da lista (ptbr priorizado no parser).
        selectedDub = detail?.dubs.first
        await loadOptions()
    }

    func selectDub(_ dub: Dub?) async {
        selectedDub = dub
        await loadOptions()
    }

    func loadOptions() async {
        options = []
        loadingOptions = true
        defer { loadingOptions = false }
        options = (try? await client.resources(subjectId: activeSubjectId)) ?? []
    }

    /// Melhor opção h264 (evita tela preta em HEVC no A8), maior resolução.
    var recommended: StreamOption? {
        options.first(where: { !$0.isHEVC }) ?? options.first
    }
}

struct MoviesView: View {
    @StateObject private var store = MovieStore()
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 40)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Movie.self) { movie in
                    MovieDetailView(movie: movie, client: store.makeClient())
                }
        }
        .searchable(text: $query, prompt: "Buscar filmes e séries")
        .onSubmit(of: .search) { runSearch(query) }
        .onChange(of: query) { newValue in
            searchTask?.cancel()
            let q = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { store.clearSearch(); return }
            guard q.count >= 2 else { return }
            // Debounce longo: só busca quando parar de digitar (evita apagar texto).
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                if !Task.isCancelled { await store.search(q) }
            }
        }
        .task {
            if store.categories.isEmpty { await store.loadCategories(store.tab) }
        }
    }

    private func runSearch(_ q: String) {
        searchTask?.cancel()
        searchTask = Task { await store.search(q) }
    }

    @ViewBuilder
    private var content: some View {
        if store.searchActive {
            searchResults
        } else {
            browse
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if store.isLoading {
            ProgressView("Buscando...")
        } else if let error = store.errorMessage, store.movies.isEmpty {
            VStack(spacing: 20) {
                Image(systemName: "magnifyingglass").font(.system(size: 56)).foregroundStyle(.secondary)
                Text(error).foregroundStyle(.secondary)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 40) {
                    ForEach(store.movies) { movie in
                        PosterLink(movie: movie)
                    }
                }
                .padding(60)
            }
        }
    }

    @ViewBuilder
    private var browse: some View {
        VStack(spacing: 0) {
            Picker("", selection: Binding(
                get: { store.tab },
                set: { newTab in Task { await store.loadCategories(newTab) } }
            )) {
                ForEach(MovieTab.allCases) { t in Text(t.label).tag(t) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 60)
            .padding(.top, 40)
            .padding(.bottom, 12)

            if store.loadingCategories {
                Spacer()
                ProgressView("Carregando categorias...")
                Spacer()
            } else if store.categories.isEmpty {
                Spacer()
                Text("Não deu pra carregar as categorias.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 48) {
                        ForEach(store.categories) { cat in
                            CategoryRow(category: cat)
                        }
                    }
                    .padding(.vertical, 40)
                }
            }
        }
    }
}

struct CategoryRow: View {
    let category: Category

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(category.title)
                .font(.title2).bold()
                .padding(.horizontal, 60)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 36) {
                    ForEach(category.movies) { movie in
                        PosterLink(movie: movie)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 24)
            }
        }
    }
}

/// ButtonStyle "cru": só devolve a label, sem o realce retangular que o tvOS
/// aplica mesmo com .plain/.card. Assim o foco é 100% desenhado por nós.
struct FlatButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// NavigationLink focável que mantém o card arredondado no foco (sem o "quadrado" do sistema).
struct PosterLink: View {
    let movie: Movie
    @FocusState private var focused: Bool

    var body: some View {
        NavigationLink(value: movie) {
            MovieCard(movie: movie, focused: focused)
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
    }
}

struct MovieCard: View {
    let movie: Movie
    var focused: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AsyncImage(url: movie.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Color.gray.opacity(0.2)
                    Image(systemName: "film").font(.system(size: 48)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 220, height: 330)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.95 : 0.10), lineWidth: focused ? 4 : 1)
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(movie.title)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: 46, alignment: .topLeading)
                Text(movie.year ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 200, alignment: .leading)
            .padding(.leading, 10)
        }
        .frame(width: 220, alignment: .leading)
        .scaleEffect(focused ? 1.06 : 1.0)
        .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: focused ? 22 : 0, y: 12)
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}

struct MovieDetailView: View {
    let movie: Movie
    @StateObject private var store: DetailStore
    @State private var stream: StreamItem?

    init(movie: Movie, client: MovieBoxClient) {
        self.movie = movie
        _store = StateObject(wrappedValue: DetailStore(movie: movie, client: client))
    }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 48) {
                AsyncImage(url: movie.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        Color.gray.opacity(0.2)
                        Image(systemName: "film").font(.system(size: 56)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 300, height: 450)
                .clipped()
                .cornerRadius(16)

                VStack(alignment: .leading, spacing: 24) {
                    Text(movie.title).font(.largeTitle).bold()

                    metadataRow

                    if store.loadingDetail {
                        ProgressView()
                    } else if let d = store.detail, !d.description.isEmpty {
                        Text(d.description)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(6)
                    }

                    languagePicker
                    qualitySection
                }
                Spacer(minLength: 0)
            }
            .padding(60)
        }
        .task { await store.load() }
        .fullScreenCover(item: $stream) { item in
            PlayerView(streamURL: item.url)
        }
    }

    @ViewBuilder
    private var metadataRow: some View {
        HStack(spacing: 20) {
            if let year = movie.year { Label(year, systemImage: "calendar") }
            if let imdb = store.detail?.imdb ?? movie.imdb, !imdb.isEmpty {
                Label(imdb, systemImage: "star.fill").foregroundStyle(.yellow)
            }
            if let genre = store.detail?.genre { Text(genre) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var languagePicker: some View {
        if let dubs = store.detail?.dubs, dubs.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                Text("Idioma").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(dubs) { dub in
                            Button {
                                Task { await store.selectDub(dub) }
                            } label: {
                                Text(dub.displayName)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 8)
                            }
                            .buttonStyle(.bordered)
                            .tint(store.selectedDub?.subjectId == dub.subjectId ? .accentColor : .gray)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var qualitySection: some View {
        if store.loadingOptions {
            ProgressView("Carregando qualidades...")
        } else if store.options.isEmpty {
            Text("Sem fontes disponíveis pra este título.")
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if let best = store.recommended {
                    Button {
                        stream = StreamItem(url: best.url, title: movie.title)
                    } label: {
                        Label("Assistir  ·  \(best.resolution)p \(best.isHEVC ? "HEVC" : "H.264")",
                              systemImage: "play.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Text("Todas as qualidades").font(.headline)
                ForEach(store.options) { option in
                    Button {
                        stream = StreamItem(url: option.url, title: movie.title)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(option.resolution)p").font(.headline)
                                Text(codecLabel(option)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(sizeLabel(option.sizeBytes)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.card)
                }
            }
        }
    }

    private func codecLabel(_ o: StreamOption) -> String {
        o.isHEVC ? "HEVC · pode ficar tela preta no Apple TV HD" : "H.264 · recomendado"
    }

    private func sizeLabel(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}
