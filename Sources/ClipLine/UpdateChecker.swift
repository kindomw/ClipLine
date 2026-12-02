import AppKit
import Foundation

@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    private static let releasesAPI = URL(string: "https://api.github.com/repos/kindomw/ClipLine/releases?per_page=1")!
    private static let releasesPage = URL(string: "https://github.com/kindomw/ClipLine/releases")!

    private var isChecking = false

    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }

        let tag_name: String
        let body: String?
        let html_url: String
        let assets: [Asset]
    }

    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "1.0.0-beta.3"
    }

    func check(interactive: Bool) {
        guard !isChecking else { return }
        isChecking = true

        var request = URLRequest(url: Self.releasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClipLine/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let result: Result<Release?, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                result = .failure(URLError(.badServerResponse))
            } else if let data {
                do {
                    let releases = try JSONDecoder().decode([Release].self, from: data)
                    result = .success(releases.first)
                } catch {
                    result = .failure(error)
                }
            } else {
                result = .failure(URLError(.cannotDecodeContentData))
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handle(result: result, interactive: interactive)
                }
            }
        }.resume()
    }

    private func handle(result: Result<Release?, Error>, interactive: Bool) {
        isChecking = false
        switch result {
        case .failure:
            if interactive { presentError() }
        case .success(let release):
            guard let release else {
                if interactive { presentUpToDate() }
                return
            }
            let remote = Self.normalizedVersion(release.tag_name)
            let current = Self.normalizedVersion(Self.currentVersion)
            if Self.isVersion(remote, newerThan: current) {
                presentUpdate(release: release, version: remote)
            } else if interactive {
                presentUpToDate()
            }
        }
    }

    private func presentUpdate(release: Release, version: String) {
        let alert = NSAlert()
        alert.messageText = String(format: L("New version available: v%@"), version)
        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            alert.informativeText = notes.count > 600 ? String(notes.prefix(600)) + "…" : notes
        }
        if let icon = NSImage(named: "ClipLine") ?? NSApp.applicationIconImage { alert.icon = icon }
        alert.addButton(withTitle: L("Download Now"))
        alert.addButton(withTitle: L("Remind Me Later"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let dmgURL = release.assets
                .first { $0.name.lowercased().hasSuffix(".dmg") }
                .flatMap { URL(string: $0.browser_download_url) }
            let target = dmgURL ?? URL(string: release.html_url) ?? Self.releasesPage
            NSWorkspace.shared.open(target)
        }
    }

    private func presentUpToDate() {
        let alert = NSAlert()
        alert.messageText = String(format: L("You’re up to date (v%@)"), Self.normalizedVersion(Self.currentVersion))
        alert.informativeText = L("ClipLine is already running the latest version.")
        if let icon = NSImage(named: "ClipLine") ?? NSApp.applicationIconImage { alert.icon = icon }
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func presentError() {
        let alert = NSAlert()
        alert.messageText = L("Could not check for updates")
        alert.informativeText = L("Please check your internet connection and try again.")
        if let icon = NSImage(named: "ClipLine") ?? NSApp.applicationIconImage { alert.icon = icon }
        alert.addButton(withTitle: L("View on GitHub"))
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Self.releasesPage)
        }
    }

    static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let lhs = splitVersion(candidate)
        let rhs = splitVersion(current)
        let count = max(lhs.core.count, rhs.core.count)
        for i in 0..<count {
            let a = i < lhs.core.count ? lhs.core[i] : 0
            let b = i < rhs.core.count ? rhs.core[i] : 0
            if a != b { return a > b }
        }
        switch (lhs.pre.isEmpty, rhs.pre.isEmpty) {
        case (true, true): return false
        case (true, false): return true
        case (false, true): return false
        case (false, false):
            let pCount = max(lhs.pre.count, rhs.pre.count)
            for i in 0..<pCount {
                if i >= lhs.pre.count { return false }
                if i >= rhs.pre.count { return true }
                let a = lhs.pre[i], b = rhs.pre[i]
                if let ai = Int(a), let bi = Int(b) {
                    if ai != bi { return ai > bi }
                } else if a != b {
                    return a.localizedStandardCompare(b) == .orderedDescending
                }
            }
            return false
        }
    }

    private static func splitVersion(_ v: String) -> (core: [Int], pre: [String]) {
        let parts = v.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = parts[0].split(separator: ".").map { Int($0) ?? 0 }
        let pre = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        return (core, pre)
    }
}
