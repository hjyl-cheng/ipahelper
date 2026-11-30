import Foundation
import SwiftUI

/// App Store 搜索服务：走 Apple 公开的 iTunes Search API，
/// 不需要登录就能拿到名称 / Bundle ID / App ID / 图标，搜到的结果直接喂给砸壳流程。
struct AppStoreSearch {

    struct Result: Identifiable, Decodable {
        var id: Int { trackId }
        let trackId: Int
        let trackName: String
        let bundleId: String?
        let artistName: String
        let artworkUrl60: String?
        let formattedPrice: String?
        let averageUserRating: Double?
        let version: String?

        enum CodingKeys: String, CodingKey {
            case trackId, trackName, bundleId, artistName
            case artworkUrl60, formattedPrice, averageUserRating, version
        }
    }

    struct Response: Decodable {
        let resultCount: Int
        let results: [Result]
    }

    enum SearchError: LocalizedError {
        case badURL
        case httpStatus(Int)
        case decodeFailed
        var errorDescription: String? {
            switch self {
            case .badURL: return "搜索地址构造失败"
            case .httpStatus(let c): return "App Store 返回 HTTP \(c)"
            case .decodeFailed: return "解析结果失败"
            }
        }
    }

    /// term: 关键词；country: 两位地区码（cn / us / jp…）
    static func search(term: String, country: String, limit: Int = 25) async throws -> [Result] {
        let q = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? term
        let urlStr = "https://itunes.apple.com/search?term=\(q)&country=\(country)&entity=software&limit=\(limit)"
        guard let url = URL(string: urlStr) else { throw SearchError.badURL }

        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SearchError.httpStatus(http.statusCode)
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return decoded.results
    }

    /// 用 trackId 取更大尺寸图标
    static func biggerIcon(from url: String) -> String {
        url.replacingOccurrences(of: "60x60bb.jpg", with: "128x128bb.jpg")
           .replacingOccurrences(of: "100x100bb.jpg", with: "128x128bb.jpg")
    }
}

/// 图标异步加载缓存
@MainActor
final class IconCache: ObservableObject {
    static let shared = IconCache()
    private var cache: [String: NSImage] = [:]
    private var inFlight: Set<String> = []

    func image(for urlString: String) -> NSImage? { cache[urlString] }

    func load(urlString: String) async -> NSImage? {
        if let c = cache[urlString] { return c }
        if inFlight.contains(urlString) { return nil }
        inFlight.insert(urlString)
        defer { inFlight.remove(urlString) }
        guard let url = URL(string: urlString) else { return nil }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let img = NSImage(data: data) else { return nil }
            cache[urlString] = img
            return img
        } catch {
            return nil
        }
    }
}
