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

    @Published var isEpisodic = false
    @Published var resolutions: [Int] = []
    @Published var selectedResolution: Int?
    @Published var hasMoreEpisodes = false
    @Published var loadingMore = false

    private let client: MovieBoxClient
    private let baseMovie: Movie
    private var page = 1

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
        selectedResolution = nil
        await loadOptions()
    }

    func selectResolution(_ resolution: Int) async {
        selectedResolution = resolution
        await reload(resolution: resolution)
    }

    func loadOptions() async {
        var set = await fetch(resolution: selectedResolution, page: 1)

        // Série/anime: sem o parâmetro a API só devolve 360p, então subimos pra melhor
        // qualidade disponível — e caímos uma faixa se ela só existir em HEVC.
        if set.isEpisodic, selectedResolution == nil {
            let current = set.options.first?.resolution ?? 0
            // `collectionResolutions` nem sempre lista 1080, mas o parâmetro aceita.
            let candidates = Array(Set([1080] + set.resolutions)).sorted(by: >)
            for candidate in candidates where candidate > current {
                let better = await fetch(resolution: candidate, page: 1)
                guard !better.options.isEmpty else { continue }
                if better.options.allSatisfy(\.isHEVC) { continue }
                selectedResolution = candidate
                set = better
                break
            }
        }
        apply(set, replacing: true)
    }

    func loadMoreEpisodes() async {
        guard hasMoreEpisodes, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        page += 1
        apply(await fetch(resolution: selectedResolution, page: page), replacing: false)
    }

    private func reload(resolution: Int?) async {
        apply(await fetch(resolution: resolution, page: 1), replacing: true)
    }

    private func fetch(resolution: Int?, page: Int) async -> ResourceSet {
        loadingOptions = page == 1
        defer { loadingOptions = false }
        return (try? await client.resources(subjectId: activeSubjectId,
                                            resolution: resolution, page: page)) ?? .empty
    }

    private func apply(_ set: ResourceSet, replacing: Bool) {
        if replacing {
            page = 1
            options = set.options
            isEpisodic = set.isEpisodic
            if selectedResolution == nil { selectedResolution = set.options.first?.resolution }
            var available = set.resolutions
            if let chosen = selectedResolution, !available.contains(chosen) { available.append(chosen) }
            resolutions = available.sorted(by: >)
        } else {
            options += set.options
        }
        hasMoreEpisodes = set.hasMore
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
                .navigationDestination(for: Category.self) { cat in
                    CategoryFullView(category: cat)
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
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 9)
                .background(Capsule().fill(.white.opacity(selected ? 0.26 : 0.001)))
                .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 3))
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
            ZStack {
                // Sem uma camada opaca o fullScreenCover deixa o browse aparecer atrás do teclado.
                Color.black.ignoresSafeArea()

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
            .searchable(text: $query, prompt: "Buscar filmes e séries")
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Movie.self) { movie in
                MovieDetailView(movie: movie, client: store.makeClient())
            }
        }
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
    private let rowLimit = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(category.title)
                .font(.title3).bold()
                .padding(.horizontal, 60)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 28) {
                    ForEach(Array(category.movies.prefix(rowLimit))) { movie in
                        PosterLink(movie: movie)
                    }
                    if category.movies.count > rowLimit {
                        SeeMoreCard(category: category)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 18)
            }
        }
    }
}

/// Último card da fileira — abre a seção completa (estilo Netflix "ver mais").
struct SeeMoreCard: View {
    let category: Category
    @FocusState private var focused: Bool

    var body: some View {
        NavigationLink(value: category) {
            VStack(spacing: 12) {
                Image(systemName: "arrow.right.circle.fill").font(.system(size: 48))
                Text("Ver mais").font(.callout).fontWeight(.semibold)
            }
            .frame(width: 200, height: 300)
            .foregroundStyle(focused ? .white : .secondary)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.white.opacity(focused ? 0.22 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(focused ? 0.95 : 0.10), lineWidth: focused ? 4 : 1))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.08 : 1.0)
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}

/// Grade completa de uma categoria (aberta pelo "Ver mais").
struct CategoryFullView: View {
    let category: Category
    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.adaptive(minimum: 200), spacing: 32)]

    var body: some View {
        ZStack {
            // tvOS não dá fundo à view empilhada: sem isto o browse continua desenhado atrás.
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    BackButton { dismiss() }
                    Text(category.title).font(.title2).bold()
                    LazyVGrid(columns: columns, spacing: 32) {
                        ForEach(category.movies) { movie in
                            PosterLink(movie: movie)
                        }
                    }
                }
                .padding(.horizontal, 60)
                .padding(.top, 30)
                .padding(.bottom, 50)
            }
        }
        .navigationTitle("")
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Chip compacto de escolha (idioma) — capsula pequena, sem o botão gigante do sistema.
struct ChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected { Image(systemName: "checkmark").font(.caption2).fontWeight(.bold) }
                Text(title).font(.caption).fontWeight(.semibold).lineLimit(1).fixedSize()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Capsule().fill(.white.opacity(selected ? 0.26 : 0.12)))
            .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 3))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Botão "Assistir" compacto (qualidade recomendada).
struct WatchButton: View {
    let label: String
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: "play.fill")
                .font(.callout).fontWeight(.semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Capsule().fill(.white.opacity(focused ? 0.24 : 0.14)))
                .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 3))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Chip de qualidade compacto (resolução + codec + tamanho).
struct QualityChip: View {
    let resolution: String
    let codec: String
    let size: String
    let warn: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(resolution).font(.callout).fontWeight(.bold)
                    if warn {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2).foregroundStyle(.yellow)
                    }
                }
                Text(codec).font(.caption2).foregroundStyle(.white.opacity(0.7))
                if !size.isEmpty { Text(size).font(.caption2).foregroundStyle(.white.opacity(0.7)) }
            }
            .frame(width: 120, alignment: .leading)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(focused ? 0.22 : 0.10)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 3))
        }
        .buttonStyle(FlatButtonStyle())
        .focused($focused)
        .scaleEffect(focused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.15), value: focused)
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
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Capsule().fill(.white.opacity(focused ? 0.24 : 0.12)))
            .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: 3))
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
            PosterImage(url: movie.posterURL, width: 200, height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(focused ? 0.95 : 0.10), lineWidth: focused ? 4 : 1)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(movie.year ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 188, alignment: .leading)
            .padding(.leading, 6)
        }
        .frame(width: 200, alignment: .leading)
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
        ZStack {
            // tvOS não dá fundo à view empilhada: sem isto o browse continua desenhado atrás.
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    BackButton { dismiss() }

                    HStack(alignment: .top, spacing: 36) {
                        PosterImage(url: movie.posterURL, width: 220, height: 330)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        VStack(alignment: .leading, spacing: 16) {
                            Text(movie.title).font(.title2).bold()

                            metadataRow

                            if store.loadingDetail {
                                ProgressView()
                            } else if let d = store.detail, !d.description.isEmpty {
                                Text(d.description)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(5)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    languagePicker
                    qualitySection
                }
                .padding(.horizontal, 60)
                .padding(.top, 30)
                .padding(.bottom, 50)
            }
        }
        .task { await store.load() }
        .onExitCommand { dismiss() }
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
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var languagePicker: some View {
        if let dubs = store.detail?.dubs, dubs.count > 1 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Idioma").font(.subheadline).fontWeight(.semibold)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(dubs) { dub in
                            ChoiceChip(title: dub.displayName,
                                       selected: store.selectedDub?.subjectId == dub.subjectId) {
                                Task { await store.selectDub(dub) }
                            }
                        }
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var qualitySection: some View {
        if store.loadingOptions {
            ProgressView("Carregando fontes...")
        } else if store.options.isEmpty {
            Text("Sem fontes disponíveis pra este título.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if let best = store.recommended {
                    WatchButton(label: watchLabel(best)) {
                        stream = StreamItem(url: best.url, title: movie.title)
                    }
                }
                if store.isEpisodic {
                    resolutionPicker
                    episodeList
                } else {
                    qualityList
                }
            }
        }
    }

    private func watchLabel(_ option: StreamOption) -> String {
        let codec = option.isHEVC ? "HEVC (pode travar)" : "H.264"
        let prefix = store.isEpisodic ? "Assistir \(option.episodeLabel)" : "Assistir"
        return "\(prefix) · \(option.resolution)p \(codec)"
    }

    @ViewBuilder
    private var resolutionPicker: some View {
        if store.resolutions.count > 1 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Qualidade").font(.subheadline).fontWeight(.semibold)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(store.resolutions, id: \.self) { res in
                            ChoiceChip(title: "\(res)p", selected: store.selectedResolution == res) {
                                Task { await store.selectResolution(res) }
                            }
                        }
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 4)
                }
            }
        }
    }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Episódios").font(.subheadline).fontWeight(.semibold)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(store.options) { ep in
                        ChoiceChip(title: ep.episodeLabel, selected: false) {
                            stream = StreamItem(url: ep.url, title: "\(movie.title) \(ep.episodeLabel)")
                        }
                    }
                    if store.hasMoreEpisodes {
                        ChoiceChip(title: store.loadingMore ? "Carregando..." : "Mais episódios",
                                   selected: false) {
                            Task { await store.loadMoreEpisodes() }
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 4)
            }
        }
    }

    private var qualityList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Todas as qualidades").font(.subheadline).fontWeight(.semibold)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(store.options) { option in
                        QualityChip(resolution: "\(option.resolution)p",
                                    codec: option.isHEVC ? "HEVC" : "H.264",
                                    size: sizeLabel(option.sizeBytes),
                                    warn: option.isHEVC) {
                            stream = StreamItem(url: option.url, title: movie.title)
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 4)
            }
        }
    }

    private func sizeLabel(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}
