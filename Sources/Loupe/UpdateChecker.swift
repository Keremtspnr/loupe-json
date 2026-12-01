import AppKit

/// Looks up the latest GitHub release and offers to download it when it is newer.
///
/// It only reads public release information: no data about the user or their files
/// is sent. Automatic checks run at most once a day and can be turned off in the menu.
@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/Keremtspnr/loupe-json/releases/latest")!
    private static let automaticKey = "updateCheckAutomatically"
    private static let lastCheckKey = "updateLastCheck"
    private static let skippedKey = "updateSkippedVersion"
    private static let interval: TimeInterval = 24 * 60 * 60

    private let defaults = UserDefaults.standard
    private var checking = false

    private struct Release: Decodable {
        let tagName: String
        let htmlURL: URL
        let name: String?
        let body: String?
        let draft: Bool
        let prerelease: Bool

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", htmlURL = "html_url", name, body, draft, prerelease
        }
    }

    /// The running version, e.g. "0.2.0". Nil for development builds without an Info.plist.
    var currentVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    var checksAutomatically: Bool {
        get { defaults.object(forKey: Self.automaticKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.automaticKey) }
    }

    /// Called at launch: checks quietly if enabled and the last check was over a day ago.
    func checkInBackgroundIfDue() {
        guard checksAutomatically, currentVersion != nil,
              ProcessInfo.processInfo.environment["LOUPE_SNAPSHOT_DIR"] == nil else { return }
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Self.interval else { return }
        // Let the first window open before doing any network work.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.check(userInitiated: false) }
    }

    /// "Check for Updates…": always reports the result.
    func checkNow() {
        check(userInitiated: true)
    }

    private func check(userInitiated: Bool) {
        guard !checking else { return }
        checking = true
        var request = URLRequest(url: Self.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Loupe/\(currentVersion ?? "dev")", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let release = data.flatMap { status == 200 ? try? JSONDecoder().decode(Release.self, from: $0) : nil }
            DispatchQueue.main.async {
                self.checking = false
                self.handle(release, error: error, userInitiated: userInitiated)
            }
        }.resume()
    }

    private func handle(_ release: Release?, error: Error?, userInitiated: Bool) {
        guard let release, !release.draft, !release.prerelease else {
            if userInitiated {
                inform("Couldn't check for updates",
                       error?.localizedDescription ?? "GitHub did not return the latest release. Try again later.")
            }
            return
        }
        defaults.set(Date(), forKey: Self.lastCheckKey)

        let latest = Self.versionString(release.tagName)
        let current = currentVersion ?? "0"
        guard Self.isNewer(latest, than: current) else {
            if userInitiated { inform("Loupe is up to date", "Version \(current) is the newest version.") }
            return
        }
        // A version the user chose to skip only shows up again when they ask.
        if !userInitiated && defaults.string(forKey: Self.skippedKey) == latest { return }
        offer(release, version: latest, current: current, userInitiated: userInitiated)
    }

    private func offer(_ release: Release, version: String, current: String, userInitiated: Bool) {
        let alert = NSAlert()
        alert.messageText = "Loupe \(version) is available"
        var text = "You have version \(current)."
        if let notes = Self.summary(of: release.body) { text += "\n\n" + notes }
        text += "\n\nDownload the new version, then replace Loupe.app in your Applications folder."
        alert.informativeText = text
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later")
        if !userInitiated { alert.addButton(withTitle: "Skip This Version") }
        NSApp.activate(ignoringOtherApps: true)

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(release.htmlURL)
        case .alertThirdButtonReturn:
            defaults.set(version, forKey: Self.skippedKey)
        default:
            break
        }
    }

    private func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: Helpers

    /// "v0.2.0" → "0.2.0".
    static func versionString(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    /// Compares dotted numbers: 0.10.0 is newer than 0.9.3.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for k in 0..<max(a.count, b.count) {
            let x = k < a.count ? a[k] : 0, y = k < b.count ? b[k] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The release notes up to the install instructions, without Markdown marks.
    private static func summary(of body: String?) -> String? {
        guard let body else { return nil }
        var lines: [String] = []
        for raw in body.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("### install") || line.hasPrefix("**Full changelog") { break }
            if line.isEmpty { continue }
            let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if plain.hasPrefix("### ") {
                lines.append(String(plain.dropFirst(4)) + ":")
            } else if plain.hasPrefix("- ") {
                lines.append("• " + plain.dropFirst(2))
            } else {
                lines.append(plain)
            }
        }
        guard !lines.isEmpty else { return nil }
        let text = lines.joined(separator: "\n")
        return text.count > 700 ? String(text.prefix(700)) + "…" : text
    }
}
