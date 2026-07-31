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
    @State private var showSearch = false

    var body: some View {
        NavigationStack {
            browse
                .navigationTitle("")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Movie.self) { movie in
                    MovieDetailView(movie: movie, client: store.makeClient())
                }
        }
        .fullScreenCover(isPresented: $showSearch) {
            SearchView(store: store)
        }
        .task {
            if store.categories.isEmpty { await store.loadCategories(store.tab) }
        }
    }

    @ViewBuilder
    private var browse: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                VStack(alignment: .leading, spacing: 18) {
                    SearchBarButton { showSearch = true }
                    tabSelector
                }
                .padding(.horizontal, 60)
                .padding(.top, 20)

                if store.loadingCategories {
                    ProgressView("Carregando categorias...")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                } else if store.categories.isEmpty {
                    Text("Não deu pra carregar as categorias.")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 60)
                } else {
                    ForEach(store.categories) { cat in
                        CategoryRow(category: cat)
                    }
                }
            }
            .padding(.bottom, 40)
        }
    }

    private var tabSelector: some View {
        HStack(spacing: 6) {
            ForEach(MovieTab.allCases) { t in
                TabChip(title: t.label, selected: store.tab == t) {
                    Task { await store.loadCategories(t) }
                }
            }
        }
        .padding(6)
        .background(Capsule().fill(.white.opacity(0.08)))
    }
}

/// Barra de busca compacta (só um botão) — abre a tela de busca dedicada.
struct SearchBarButton: View {
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                Text("Buscar filmes e séries")
                Spacer(minLength: 0)
            }
            .font(.callout)
            .foregroundStyle(focused ? .primary : .secondary)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: 460, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.white.opacity(focused ? 0.18 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(focused ? 0.85 : 0), lineWidth: 2))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.03 : 1.0)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Segmento arredondado (Filmes / Séries / Animes) dentro da cápsula do seletor.
struct TabChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout).fontWeight(.semibold)
                .foregroundStyle(selected ? .white : .secondary)
                .padding(.horizontal, 22)
                .padding(.vertical, 9)
                .background(Capsule().fill(selected ? Color.accentColor
                                                    : Color.white.opacity(focused ? 0.20 : 0.001)))
                .overlay(Capsule().strokeBorder(.white.opacity(focused && !selected ? 0.7 : 0), lineWidth: 2))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Tela de busca dedicada — o teclado A-Z do tvOS só aparece aqui, não no browse/detalhe.
struct SearchView: View {
    @ObservedObject var store: MovieStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 32)]

    var body: some View {
        NavigationStack {
            Group {
                if store.isLoading {
                    ProgressView("Buscando...")
                } else if let error = store.errorMessage, store.movies.isEmpty {
                    placeholder(text: error)
                } else if store.movies.isEmpty {
                    placeholder(text: "Digite pra buscar filmes, séries e animes.")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 32) {
                            ForEach(store.movies) { movie in PosterLink(movie: movie) }
                        }
                        .padding(40)
                    }
                }
            }
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Movie.self) { movie in
                MovieDetailView(movie: movie, client: store.makeClient())
            }
        }
        .searchable(text: $query, prompt: "Buscar filmes e séries")
        .onSubmit(of: .search) {
            searchTask?.cancel()
            searchTask = Task { await store.search(query) }
        }
        .onChange(of: query) { newValue in
            searchTask?.cancel()
            let q = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { store.clearSearch(); return }
            guard q.count >= 2 else { return }
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                if !Task.isCancelled { await store.search(q) }
            }
        }
        .onExitCommand { dismiss() }
    }

    private func placeholder(text: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "magnifyingglass").font(.system(size: 56)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

struct CategoryRow: View {
    let category: Category

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(category.title)
                .font(.title3).bold()
                .padding(.horizontal, 60)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 28) {
                    ForEach(category.movies) { movie in
                        PosterLink(movie: movie)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 18)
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

/// Botão "Voltar" para telas empurradas (navega de volta ao subir com a setinha).
struct BackButton: View {
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left")
                Text("Voltar")
            }
            .font(.callout).fontWeight(.semibold)
            .foregroundStyle(focused ? .white : .secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Capsule().fill(.white.opacity(focused ? 0.22 : 0.10)))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.15), value: focused)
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
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: movie.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Color.gray.opacity(0.2)
                    Image(systemName: "film").font(.system(size: 40)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 180, height: 270)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.95 : 0.10), lineWidth: focused ? 4 : 1)
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(movie.title)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: 42, alignment: .topLeading)
                Text(movie.year ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 168, alignment: .leading)
            .padding(.leading, 6)
        }
        .frame(width: 180, alignment: .leading)
        .scaleEffect(focused ? 1.08 : 1.0)
        .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: focused ? 20 : 0, y: 10)
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}

struct MovieDetailView: View {
    let movie: Movie
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store: DetailStore
    @State private var stream: StreamItem?

    init(movie: Movie, client: MovieBoxClient) {
        self.movie = movie
        _store = StateObject(wrappedValue: DetailStore(movie: movie, client: client))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BackButton { dismiss() }

                HStack(alignment: .top, spacing: 48) {
                    AsyncImage(url: movie.posterURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        ZStack {
                            Color.gray.opacity(0.2)
                            Image(systemName: "film").font(.system(size: 56)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 280, height: 420)
                    .clipped()
                    .cornerRadius(16)

                    VStack(alignment: .leading, spacing: 22) {
                        Text(movie.title).font(.title).bold()

                        metadataRow

                        if store.loadingDetail {
                            ProgressView()
                        } else if let d = store.detail, !d.description.isEmpty {
                            Text(d.description)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .lineLimit(5)
                        }

                        languagePicker
                        qualitySection
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 60)
            .padding(.top, 30)
            .padding(.bottom, 50)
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
