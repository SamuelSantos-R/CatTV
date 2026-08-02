import SwiftUI
import UIKit
import ImageIO

/// O CDN entrega pôster de 1500×1875 (~1,2 MB). O `AsyncImage` decodificava tudo em
/// tamanho cheio e o Apple TV HD (A8) estourava a memória com poucas fileiras na tela.
/// Aqui a miniatura é pedida já reduzida ao CDN, decodificada no tamanho do card e cacheada.
actor PosterLoader {
    static let shared = PosterLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var inflight: [NSString: Task<UIImage?, Never>] = [:]

    init() {
        cache.countLimit = 60
        cache.totalCostLimit = 24 * 1024 * 1024

        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.timeoutIntervalForRequest = 20
        cfg.urlCache = URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 60 * 1024 * 1024)
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: cfg)
    }

    func image(for url: URL, pixelWidth: Int) async -> UIImage? {
        let key = "\(url.absoluteString)|\(pixelWidth)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        if let running = inflight[key] { return await running.value }

        let request = Self.thumbnailURL(url, pixelWidth: pixelWidth)
        let task = Task<UIImage?, Never> { [session] in
            guard let data = try? await session.data(from: request).0 else { return nil }
            return Self.downsample(data, maxPixel: pixelWidth * 3 / 2)
        }
        inflight[key] = task
        let image = await task.value
        inflight[key] = nil

        if let image {
            cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4)
        }
        return image
    }

    /// `x-oss-process` derruba o pôster de 1,2 MB pra ~70 KB direto no CDN.
    private static func thumbnailURL(_ url: URL, pixelWidth: Int) -> URL {
        guard url.query == nil,
              let sized = URL(string: "\(url.absoluteString)?x-oss-process=image/resize,w_\(pixelWidth)")
        else { return url }
        return sized
    }

    private static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct PosterImage: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.gray.opacity(0.18)
                Image(systemName: "film")
                    .font(.system(size: width * 0.2))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: url) {
            guard let url else { return }
            image = await PosterLoader.shared.image(for: url, pixelWidth: Int(width * 1.5))
        }
    }
}
