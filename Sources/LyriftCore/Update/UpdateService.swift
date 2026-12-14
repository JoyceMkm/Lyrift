import Foundation
import OSLog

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

/// CPU architecture used for selecting the matching macOS DMG release asset.
public enum UpdateArchitecture: String, Equatable, Sendable {
    case arm64
    case x86_64

    public static var current: UpdateArchitecture {
        #if arch(arm64)
        return .arm64
        #elseif arch(x86_64)
        return .x86_64
        #else
        return .arm64
        #endif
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
    public let signatureDownloadURL: URL?

    /// Whether this release has both a DMG installer and its matching `.sha256` checksum asset
    /// required for fail-closed automatic installation.
    public var canAutoInstall: Bool {
        dmgDownloadURL != nil && sha256DownloadURL != nil
    }

    public init(
        tagName: String,
        version: SemanticVersion,
        title: String,
        notes: String,
        htmlURL: URL,
        dmgDownloadURL: URL?,
        dmgFileName: String?,
        sha256DownloadURL: URL?,
        publishedAt: Date?,
        signatureDownloadURL: URL? = nil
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
        self.signatureDownloadURL = signatureDownloadURL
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
    case untrustedDownloadURL(String)
    case missingChecksumAsset
    case checksumDownloadFailed(Int)
    case invalidChecksumFormat
    case checksumMismatch(expected: String, actual: String)
    case invalidPublicKey
    case missingSignatureAsset
    case signatureDownloadFailed(Int)
    case invalidSignatureFormat
    case invalidSignature
    case appTranslocated(String)
    case notInstalledAsAppBundle
    case bundleNotWritable(String)
    case mountFailed(String)
    case appNotFoundInDMG
    case bundleIdentifierMismatch(String)
    case codeSignatureVerificationFailed(String)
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
            return "最新 Release 中未找到适配当前架构的 .dmg 安装包"
        case .untrustedDownloadURL(let url):
            return "安装包下载地址不受信任，已中止更新：\(url)"
        case .missingChecksumAsset:
            return "最新 Release 缺少与安装包匹配的 .sha256 校验文件，已中止自动安装"
        case .checksumDownloadFailed(let code):
            return "下载 SHA256 校验文件失败（HTTP \(code)），已中止安装"
        case .invalidChecksumFormat:
            return "SHA256 校验文件格式无效，已中止安装"
        case .checksumMismatch:
            return "安装包 SHA256 校验失败，已中止安装"
        case .invalidPublicKey:
            return "内置 Ed25519 公钥配置无效，无法验证安装包签名"
        case .missingSignatureAsset:
            return "最新 Release 缺少 Ed25519 签名文件（.sig），已中止安装"
        case .signatureDownloadFailed(let code):
            return "下载 Ed25519 签名文件失败（HTTP \(code)），已中止安装"
        case .invalidSignatureFormat:
            return "Ed25519 签名文件格式无效，已中止安装"
        case .invalidSignature:
            return "安装包 Ed25519 数字签名校验失败，已中止安装"
        case .appTranslocated(let path):
            return "应用正运行在 macOS 安全隔离路径中（\(path)），请先将 Lyrift.app 移至「应用程序」文件夹后再更新"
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
        case .codeSignatureVerificationFailed(let msg):
            return "安装包代码签名完整性校验失败：\(msg)"
        case .installFailed(let msg):
            return "更新安装失败：\(msg)"
        }
    }
}

/// Checks GitHub Releases API for newer versions of Lyrift and parses `.sha256` checksum files.
public final class UpdateService: Sendable {
    public static let defaultRepository = "JoyceMkm/Lyrift"

    /// Trusted HTTPS hosts permitted for GitHub Release asset downloads and redirects.
    public static let defaultAllowedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "api.github.com"
    ]

    private static let logger = Logger(subsystem: "com.lyrift.app", category: "UpdateService")

    private let session: URLSession
    private let allowedDownloadHosts: Set<String>

    public init(
        session: URLSession? = nil,
        allowedDownloadHosts: Set<String> = UpdateService.defaultAllowedDownloadHosts
    ) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config)
        }
        self.allowedDownloadHosts = Set(allowedDownloadHosts.map { $0.lowercased() })
    }

    /// Validates that `repository` strictly matches `^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`
    /// and does not contain dot-segment path traversal (`.` or `..`).
    public static func isValidRepository(_ repository: String) -> Bool {
        validatedRepositoryParts(repository) != nil
    }

    private static func validatedRepositoryParts(_ repository: String) -> (owner: String, repo: String)? {
        let cleaned = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.contains("\n"),
              !cleaned.contains("\r"),
              cleaned.wholeMatch(of: /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/) != nil
        else {
            return nil
        }

        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0])
        let repo = String(parts[1])
        guard owner != ".", owner != "..", repo != ".", repo != ".." else {
            return nil
        }
        return (owner, repo)
    }

    /// Validates that a download URL uses HTTPS, has no embedded userinfo, and targets an allowed host.
    public static func isTrustedDownloadURL(
        _ url: URL,
        allowedHosts: Set<String> = UpdateService.defaultAllowedDownloadHosts
    ) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            return false
        }
        let normalizedAllowed = Set(allowedHosts.map { $0.lowercased() })
        return normalizedAllowed.contains(host)
    }

    public static func validateDownloadURL(
        _ url: URL,
        allowedHosts: Set<String> = UpdateService.defaultAllowedDownloadHosts
    ) throws {
        guard isTrustedDownloadURL(url, allowedHosts: allowedHosts) else {
            logger.error("Rejected untrusted download URL: \(url.absoluteString, privacy: .public)")
            throw UpdateError.untrustedDownloadURL(url.absoluteString)
        }
    }

    public func checkForUpdates(
        currentVersion: SemanticVersion,
        repository: String = UpdateService.defaultRepository
    ) async throws -> UpdateCheckResult {
        guard let (owner, repo) = Self.validatedRepositoryParts(repository) else {
            Self.logger.error("Rejected invalid update repository string: \(repository, privacy: .public)")
            throw UpdateError.invalidRepository
        }

        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            throw UpdateError.invalidRepository
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Lyrift/\(currentVersion.description)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            Self.logger.error("Non-HTTP response received from update endpoint")
            throw UpdateError.httpError(0)
        }
        if http.statusCode == 404 {
            Self.logger.info("No release published for \(owner, privacy: .public)/\(repo, privacy: .public)")
            throw UpdateError.noReleasePublished
        }
        guard http.statusCode == 200 else {
            Self.logger.error("Update check failed with HTTP \(http.statusCode)")
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(GitHubReleaseDTO.self, from: data)
        let release = try Self.convertRelease(
            payload,
            architecture: .current,
            allowedDownloadHosts: allowedDownloadHosts
        )

        if release.version > currentVersion {
            return .updateAvailable(release)
        }
        return .upToDate(current: currentVersion, latest: release.version)
    }

    public static func convertRelease(
        _ dto: GitHubReleaseDTO,
        architecture: UpdateArchitecture = .current,
        allowedDownloadHosts: Set<String> = UpdateService.defaultAllowedDownloadHosts
    ) throws -> ReleaseInfo {
        guard let version = SemanticVersion(parsing: dto.tagName) else {
            logger.error("Invalid release version tag: \(dto.tagName, privacy: .public)")
            throw UpdateError.invalidReleaseVersion(dto.tagName)
        }

        let dmgAssets = dto.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        let selectedDMG = selectDMGAsset(from: dmgAssets, architecture: architecture)

        let shaAsset: GitHubAssetDTO?
        let sigAsset: GitHubAssetDTO?
        if let dmgName = selectedDMG?.name {
            // Strict exact filename matching — never fall back to an unrelated `.sha256` or `.sig`.
            shaAsset = dto.assets.first(where: { $0.name == "\(dmgName).sha256" })
            sigAsset = dto.assets.first(where: { $0.name == "\(dmgName).sig" })
        } else {
            shaAsset = nil
            sigAsset = nil
        }

        // Validate every selected download URL against the HTTPS + host allowlist.
        if let dmgURL = selectedDMG?.browserDownloadURL {
            try validateDownloadURL(dmgURL, allowedHosts: allowedDownloadHosts)
        }
        if let shaURL = shaAsset?.browserDownloadURL {
            try validateDownloadURL(shaURL, allowedHosts: allowedDownloadHosts)
        }
        if let sigURL = sigAsset?.browserDownloadURL {
            try validateDownloadURL(sigURL, allowedHosts: allowedDownloadHosts)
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
            publishedAt: dto.publishedAt,
            signatureDownloadURL: sigAsset?.browserDownloadURL
        )
    }

    /// Selects the best DMG asset for `architecture`:
    /// 1. Architecture-specific match (`arm64` on Apple Silicon, `x86_64` on Intel)
    /// 2. `universal` DMG
    /// 3. Generic `.dmg` (not tagged for another architecture)
    private static func selectDMGAsset(
        from dmgAssets: [GitHubAssetDTO],
        architecture: UpdateArchitecture
    ) -> GitHubAssetDTO? {
        let preferredMatch: (String) -> Bool = { lowercasedName in
            switch architecture {
            case .arm64:
                return lowercasedName.contains("arm64") || lowercasedName.contains("aarch64")
            case .x86_64:
                return lowercasedName.contains("x86_64")
                    || lowercasedName.contains("x64")
                    || lowercasedName.contains("amd64")
            }
        }

        let archSpecificMarkers = ["arm64", "aarch64", "x86_64", "x64", "amd64", "intel"]

        if let exactArch = dmgAssets.first(where: { preferredMatch($0.name.lowercased()) }) {
            return exactArch
        }
        if let universal = dmgAssets.first(where: { $0.name.lowercased().contains("universal") }) {
            return universal
        }
        return dmgAssets.first(where: { asset in
            let lower = asset.name.lowercased()
            return !archSpecificMarkers.contains(where: { lower.contains($0) })
        })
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
