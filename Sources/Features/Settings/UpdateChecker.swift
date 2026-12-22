import Foundation

/// 检查更新（与安卓「检查更新」相同的作用）：读取 GitHub 上最新发布的版本号，与本机版本比较。
/// 只读取公开的发布信息，不发送任何用户数据；不自动下载，发现新版本时由用户打开发布页下载。
enum UpdateChecker {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/DeadlinerStudio/Deadliner-macOS/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/DeadlinerStudio/Deadliner-macOS/releases")!

    enum Outcome: Equatable {
        case upToDate(current: String)
        case available(version: String, page: URL)
    }

    struct Release: Decodable {
        let tagName: String
        let htmlURL: URL?
        enum CodingKeys: String, CodingKey { case tagName = "tag_name", htmlURL = "html_url" }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private static func unprefixed(_ value: String) -> String {
        let tag = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.first == "v" || tag.first == "V" ? String(tag.dropFirst()) : tag
    }

    /// 兼容原有一至四段数字版本。构建信息不参与排序，预发布版低于同号正式版。
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ value: String) -> (numbers: [Int], preview: [Substring]) {
            let tag = unprefixed(value).prefix { $0 != "+" }
            let numbers = tag.prefix { $0 != "-" }
            let preview = tag.dropFirst(numbers.count).dropFirst().split(separator: ".")
            return (numbers.split(separator: ".").map { Int($0) ?? 0 }, preview)
        }
        let a = parts(lhs), b = parts(rhs)
        for index in 0..<max(a.numbers.count, b.numbers.count) {
            let x = index < a.numbers.count ? a.numbers[index] : 0
            let y = index < b.numbers.count ? b.numbers[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        if a.preview.isEmpty != b.preview.isEmpty {
            return a.preview.isEmpty ? .orderedDescending : .orderedAscending
        }
        for (x, y) in zip(a.preview, b.preview) where x != y {
            let numericX = x.allSatisfy(\.isNumber), numericY = y.allSatisfy(\.isNumber)
            if numericX != numericY { return numericX ? .orderedAscending : .orderedDescending }
            if numericX {
                // A numeric identifier can be longer than a machine integer.
                let m = x.drop { $0 == "0" }, n = y.drop { $0 == "0" }
                if m.count != n.count { return m.count < n.count ? .orderedAscending : .orderedDescending }
                if m != n { return m < n ? .orderedAscending : .orderedDescending }
            } else {
                return x < y ? .orderedAscending : .orderedDescending
            }
        }
        if a.preview.count == b.preview.count { return .orderedSame }
        return a.preview.count < b.preview.count ? .orderedAscending : .orderedDescending
    }

    static func outcome(latestTag: String, page: URL?, current: String = currentVersion) -> Outcome {
        compare(current, latestTag) == .orderedAscending
            ? .available(version: unprefixed(latestTag), page: page ?? releasesPage)
            : .upToDate(current: current)
    }

    static func check(session: URLSession = .shared, current: String = currentVersion) async throws -> Outcome {
        var request = URLRequest(url: latestReleaseURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Deadliner-macOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        let tag = release.tagName
        guard tag.utf8.count <= 100,
              tag.range(of: #"^[vV]?[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}(?:-[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*)?(?:\+[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*)?\z"#,
                        options: .regularExpression) != nil else { throw URLError(.cannotParseResponse) }
        // Only offer the corresponding tag in this repository. A missing or unrelated URL
        // still allows the user to visit the project's known release index.
        let expected = releasesPage.appendingPathComponent("tag").appendingPathComponent(tag)
        return outcome(latestTag: tag, page: release.htmlURL == expected ? expected : releasesPage, current: current)
    }
}
