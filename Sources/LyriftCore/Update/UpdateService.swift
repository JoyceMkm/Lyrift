import Foundation

/// Semantic version comparator supporting `v0.1.0`, `0.2.1`, pre-release tags, etc.
public struct SemanticVersion: Comparable, Equatable, Hashable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip build metadata (+...)
        if let plusIndex = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIndex])
        }

        let prereleasePart: String?
        let coreString: String
        if let dashIndex = trimmed.firstIndex(of: "-") {
            coreString = String(trimmed[..<dashIndex])
            let suffix = String(trimmed[trimmed.index(after: dashIndex)...])
            prereleasePart = suffix.isEmpty ? nil : suffix
        } else {
            coreString = trimmed
            prereleasePart = nil
        }

        let components = coreString.split(separator: ".")
        guard !components.isEmpty, components.count <= 3 else { return nil }
        guard let major = Int(components[0]), major >= 0 else { return nil }
        let minor = components.count > 1 ? (Int(components[1]) ?? -1) : 0
        let patch = components.count > 2 ? (Int(components[2]) ?? -1) : 0
        guard minor >= 0, patch >= 0 else { return nil }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prereleasePart
    }

    public var description: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // Stable release > pre-release (e.g. 0.2.0 > 0.2.0-beta.1).
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (nil, .some): return false
        case (.some, nil): return true
        case let (.some(a), .some(b)):
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let dmgDownloadURL: URL?
    public let dmgFileName: String?
    public let sha256DownloadURL: URL?
    public let publishedAt: Date?

    public init(
        tagName: String,
        version: SemanticVersion,
        title: String,
        notes: String,
        htmlURL: URL,
        dmgDownloadURL: URL?,
        dmgFileName: String?,
        sha256DownloadURL: URL?,
        publishedAt: Date?
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.dmgDownloadURL = dmgDownloadURL
        self.dmgFileName = dmgFileName
        self.sha256DownloadURL = sha256DownloadURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case updateAvailable(ReleaseInfo)
}

public enum UpdateError: Error, Equatable, Sendable, LocalizedError {
    case invalidRepository
    case noReleasePublished
    case httpError(Int)
    case invalidReleaseVersion(String)
    case missingDownloadAsset
    case checksumMismatch(expected: String, actual: String)
    case notInstalledAsAppBundle
    case bundleNotWritable(String)
    case mountFailed(String)
    case appNotFoundInDMG
    case bundleIdentifierMismatch(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRepository:
            return "更新仓库格式无效，应为 owner/repo（例如 JoyceMkm/Lyrift）"
        case .noReleasePublished:
            return "仓库尚未发布任何 Release"
        case .httpError(let code):
            return "检查更新失败（HTTP \(code)）"
        case .invalidReleaseVersion(let tag):
            return "无法解析最新版本号：\(tag)"
        case .missingDownloadAsset:
            return "最新 Release 中未找到适配 Apple Silicon 的 .dmg 安装包"
        case .checksumMismatch:
            return "安装包 SHA256 校验失败，已中止安装"
        case .notInstalledAsAppBundle:
            return "当前不是从 .app 包运行，无法直接覆盖更新"
        case .bundleNotWritable(let path):
            return "没有覆盖写入权限：\(path)"
        case .mountFailed(let msg):
            return "挂载安装包失败：\(msg)"
        case .appNotFoundInDMG:
            return "安装包内未找到 Lyrift.app"
        case .bundleIdentifierMismatch(let found):
            return "安装包签名标识不匹配（\(found)），已中止覆盖"
        case .installFailed(let msg):
            return "更新安装失败：\(msg)"
        }
    }
}

/// Checks GitHub Releases API for newer versions of Lyrift and parses `.sha256` checksum files.
public final class UpdateService: Sendable {
    public static let defaultRepository = "JoyceMkm/Lyrift"

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config)
        }
    }

    public func checkForUpdates(
        currentVersion: SemanticVersion,
        repository: String = UpdateService.defaultRepository
    ) async throws -> UpdateCheckResult {
        let cleanedRepo = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleanedRepo.split(separator: "/")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw UpdateError.invalidRepository
        }

        guard let url = URL(string: "https://api.github.com/repos/\(parts[0])/\(parts[1])/releases/latest") else {
            throw UpdateError.invalidRepository
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Lyrift/\(currentVersion.description)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.httpError(0)
        }
        if http.statusCode == 404 {
            throw UpdateError.noReleasePublished
        }
        guard http.statusCode == 200 else {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(GitHubReleaseDTO.self, from: data)
        let release = try Self.convertRelease(payload)

        if release.version > currentVersion {
            return .updateAvailable(release)
        }
        return .upToDate(current: currentVersion, latest: release.version)
    }

    public static func convertRelease(_ dto: GitHubReleaseDTO) throws -> ReleaseInfo {
        guard let version = SemanticVersion(parsing: dto.tagName) else {
            throw UpdateError.invalidReleaseVersion(dto.tagName)
        }

        // Prefer arm64 DMG, then universal DMG, then any .dmg asset.
        let dmgAssets = dto.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        let selectedDMG = dmgAssets.first(where: { $0.name.lowercased().contains("arm64") })
            ?? dmgAssets.first(where: { $0.name.lowercased().contains("universal") })
            ?? dmgAssets.first

        let shaAsset: GitHubAssetDTO?
        if let dmgName = selectedDMG?.name {
            shaAsset = dto.assets.first(where: { $0.name == "\(dmgName).sha256" })
                ?? dto.assets.first(where: { $0.name.lowercased().hasSuffix(".sha256") })
        } else {
            shaAsset = nil
        }

        return ReleaseInfo(
            tagName: dto.tagName,
            version: version,
            title: dto.name?.isEmpty == false ? dto.name! : dto.tagName,
            notes: dto.body ?? "",
            htmlURL: dto.htmlURL,
            dmgDownloadURL: selectedDMG?.browserDownloadURL,
            dmgFileName: selectedDMG?.name,
            sha256DownloadURL: shaAsset?.browserDownloadURL,
            publishedAt: dto.publishedAt
        )
    }

    /// Parses standard `shasum -a 256` output (`<64-hex-chars>  filename.dmg`).
    public static func parseSHA256(from text: String) -> String? {
        let token = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)?
            .lowercased()
        guard let token, token.count == 64, token.allSatisfy(\.isHexDigit) else {
            return nil
        }
        return token
    }
}

// MARK: - GitHub API DTOs

public struct GitHubReleaseDTO: Decodable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let publishedAt: Date?
    public let assets: [GitHubAssetDTO]

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String?,
        body: String?,
        htmlURL: URL,
        publishedAt: Date? = nil,
        assets: [GitHubAssetDTO]
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.assets = assets
    }
}

public struct GitHubAssetDTO: Decodable, Sendable {
    public let name: String
    public let browserDownloadURL: URL

    private enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }

    public init(name: String, browserDownloadURL: URL) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
    }
}
