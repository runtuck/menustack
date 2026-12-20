// Optional update check against GitHub Releases of runtuck/menustack, and the in-place update.
//
// This is MenuStack's only network code. Automatic checks (once a day) can be switched off in Settings.

import AppKit
import CryptoKit
import Observation

@MainActor @Observable
final class Updater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Version)
        case downloading
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var latest: ReleaseInfo?
    private(set) var lastCheck: Date? {
        didSet { UserDefaults.standard.set(lastCheck, forKey: "lastUpdateCheck") }
    }
    /// The version that made the last successful check, and the latest release it found.
    private(set) var lastCheckedBy: String? {
        didSet { UserDefaults.standard.set(lastCheckedBy, forKey: "lastUpdateCheckBy") }
    }
    private(set) var lastFound: String? {
        didSet { UserDefaults.standard.set(lastFound, forKey: "lastUpdateFound") }
    }
    var automatic: Bool {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "autoCheckUpdates")
            if automatic { checkIfDue() }
        }
    }

    #if SNAPSHOT
    let current = Version("1.0.0")!
    #else
    let current: Version = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? Version("0.0.0")!
    #endif
    @ObservationIgnored private var timer: Timer?

    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "MenuStack", "Accept": "application/vnd.github+json"]
        return URLSession(configuration: config, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    init() {
        automatic = UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true
        lastCheck = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
        lastCheckedBy = UserDefaults.standard.string(forKey: "lastUpdateCheckBy")
        lastFound = UserDefaults.standard.string(forKey: "lastUpdateFound")
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.checkIfDue() }
    }

    var updateAvailable: Version? {
        if case .available(let v) = state { return v }
        return nil
    }

    func checkIfDue() {
        guard automatic, ReleaseCheck.isDue(lastCheck: lastCheck, now: Date(),
                                            checkedBy: lastCheckedBy, current: current.description) else { return }
        check()
    }

    func check() {
        if state == .checking || state == .downloading { return }
        state = .checking
        Task {
            do {
                var request = URLRequest(url: ReleaseCheck.apiURL)
                request.httpShouldHandleCookies = false
                let (data, response) = try await session.data(for: request)
                lastCheck = Date()
                guard data.count < 2_000_000 else { state = .failed("GitHub didn’t answer as expected."); return }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    if (response as? HTTPURLResponse)?.statusCode == 404 {
                        lastCheckedBy = current.description; lastFound = nil; state = .upToDate
                    } else {
                        state = .failed("GitHub didn’t answer as expected.")
                    }
                    return
                }
                guard let info = ReleaseCheck.parse(data) else { state = .failed("The latest release looks wrong, so it was ignored."); return }
                latest = info
                lastCheckedBy = current.description
                lastFound = info.version.description
                state = info.version > current ? .available(info.version) : .upToDate
            } catch {
                state = .failed("Couldn’t reach GitHub.")
            }
        }
    }

    func openReleasePage() {
        NSWorkspace.shared.open(latest?.pageURL ?? URL(string: "https://github.com/runtuck/menustack/releases")!)
    }

    /// Downloads the release zip and its checksum, verifies both, swaps the app in place and relaunches.
    func update() {
        guard let info = latest, info.version > current, state != .downloading else { return }
        let appURL = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            state = .failed("MenuStack can’t replace itself in this folder. Download the new version from the release page.")
            return
        }
        state = .downloading
        Task {
            do {
                let (fresh, work) = try await download(info)
                defer { try? FileManager.default.removeItem(at: work) }
                try install(fresh, replacing: appURL)
                relaunch(appURL)
            } catch let error as UpdateError {
                state = .failed(error.message)
            } catch {
                state = .failed("The update failed: \(error.localizedDescription)")
            }
        }
    }

    struct UpdateError: Error { let message: String }

    private func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, ReleaseCheck.isAllowedRedirect(http.url),
              data.count < limit else { throw UpdateError(message: "A release file is missing or unexpected.") }
        return data
    }

    /// Downloads and checks an update. The zip must match its SHA-256 and that hash must carry the maintainer's
    /// Ed25519 signature; the app inside must be a real bundle with the right id, version and a valid signature
    /// with the hardened runtime. Returns the checked app inside a private work folder.
    private func download(_ info: ReleaseInfo) async throws -> (app: URL, work: URL) {
        let zipName = "MenuStack-\(info.version).zip"
        let sumText = String(decoding: try await fetch(info.checksumURL, limit: 4096), as: UTF8.self)
        guard let expected = ReleaseCheck.checksum(from: sumText, fileName: zipName) else {
            throw UpdateError(message: "The release’s checksum file is unreadable.")
        }
        let sigText = String(decoding: try await fetch(info.signatureURL, limit: 512), as: UTF8.self)
        guard ReleaseCheck.verifySignature(sigText, fileName: zipName, sha256: expected) else {
            throw UpdateError(message: "The release isn’t signed by MenuStack’s maintainer, so it was not installed.")
        }

        // A private folder (0700) for everything that follows.
        var template = Array((FileManager.default.temporaryDirectory.path + "/menustack-update-XXXXXX").utf8CString)
        guard let made = mkdtemp(&template) else { throw UpdateError(message: "Couldn’t make a folder for the update.") }
        let work = URL(fileURLWithPath: String(cString: made), isDirectory: true)
        do {
            let (tmpZip, zipResponse) = try await session.download(from: info.zipURL)
            guard let http = zipResponse as? HTTPURLResponse, http.statusCode == 200, ReleaseCheck.isAllowedRedirect(http.url) else {
                throw UpdateError(message: "The download failed.")
            }
            let zip = work.appendingPathComponent(zipName)
            try FileManager.default.moveItem(at: tmpZip, to: zip)
            let size = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int) ?? 0
            guard size > 0, size < 100_000_000 else { throw UpdateError(message: "The download has an unexpected size.") }
            guard try sha256(of: zip) == expected else {
                throw UpdateError(message: "The download doesn’t match its checksum, so it was not installed.")
            }
            let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            // Exactly one top-level item, a real folder named MenuStack.app, and no links pointing out of it.
            let top = try FileManager.default.contentsOfDirectory(atPath: unpacked.path).filter { $0 != "__MACOSX" }
            let app = unpacked.appendingPathComponent("MenuStack.app")
            var isDir: ObjCBool = false
            guard top == ["MenuStack.app"], (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  FileManager.default.fileExists(atPath: app.path, isDirectory: &isDir), isDir.boolValue,
                  linksStayInside(app) else {
                throw UpdateError(message: "The download doesn’t contain a normal MenuStack.app.")
            }
            guard let bundle = Bundle(url: app),
                  bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == info.version.description
            else { throw UpdateError(message: "The downloaded app isn’t the expected MenuStack version.") }
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            guard try output("/usr/bin/codesign", ["-d", "--verbose=2", app.path]).contains("(runtime)")
                    || output("/usr/bin/codesign", ["-d", "--verbose=2", app.path]).contains(",runtime") else {
                throw UpdateError(message: "The downloaded app isn’t signed with the hardened runtime.")
            }
            // A release must be signed by the same certificate as the running copy (skipped for ad-hoc dev builds).
            let current = try output("/usr/bin/codesign", ["-d", "-r-", Bundle.main.bundlePath])
            if let line = current.split(separator: "\n").first(where: { $0.hasPrefix("designated => ") }),
               line.contains("certificate leaf") {
                let requirement = String(line.dropFirst("designated => ".count))
                try run("/usr/bin/codesign", ["--verify", "--strict", "-R=" + requirement, app.path])
            }
            return (app, work)
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func linksStayInside(_ root: URL) -> Bool {
        let rootPath = root.resolvingSymlinksInPath().path + "/"
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return false }
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            guard url.resolvingSymlinksInPath().path.hasPrefix(rootPath) else { return false }
        }
        return true
    }

    /// Swaps the new app in. It is first copied next to the old one (same volume), then exchanged atomically,
    /// so a failure leaves the old app where it was.
    private func install(_ fresh: URL, replacing appURL: URL) throws {
        let staged = appURL.deletingLastPathComponent().appendingPathComponent(".MenuStack-update-\(UUID().uuidString).app")
        do {
            try FileManager.default.copyItem(at: fresh, to: staged)
            _ = try FileManager.default.replaceItemAt(appURL, withItemAt: staged, backupItemName: nil, options: [])
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw UpdateError(message: "Couldn’t put the new version in place. Your current MenuStack is unchanged.")
        }
    }

    private func relaunch(_ appURL: URL) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait (at most 30 s) for this copy to quit, which restores the menu bar on the way out, then open the new one.
        task.arguments = ["-c", "i=0; while /bin/kill -0 \"$1\" 2>/dev/null && [ $i -lt 150 ]; do /bin/sleep 0.2; i=$((i+1)); done; /usr/bin/open \"$2\"",
                          "menustack-relaunch", String(ProcessInfo.processInfo.processIdentifier), appURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }

    private func output(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data.prefix(65_536), as: UTF8.self)
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError(message: "Checking the downloaded app failed (\(URL(fileURLWithPath: tool).lastPathComponent)).") }
    }
}

/// Only lets downloads be redirected (over HTTPS) to GitHub's own hosts.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        ReleaseCheck.isAllowedRedirect(request.url) ? request : nil
    }
}
