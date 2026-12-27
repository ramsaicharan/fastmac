import Foundation

/// Could this be the only copy of something nobody can make again? Then it may go to the
/// Trash, which keeps a way back, but it is not deleted right away.
///
/// `Safety` comes first and refuses what must not be touched at all. This looks at the rest,
/// by where it is and what it is called, and errs towards the Trash: being wrong there costs
/// a click. It never opens a file.
enum Precious {
    /// nil when neither its place nor any name on the way to it speaks against deleting it.
    static func reason(_ path: String, home: String) -> String? {
        guard let inside = relative(path, to: home) else { return "it is outside your home folder" }
        if let why = byPlace(inside.lowercased()) { return why }
        guard !isAmongPackages(path) else { return nil }
        let parts = inside.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            guard let what = byName(part) else { continue }
            return index == parts.count - 1 ? "it \(what)" : "it is in “\(part)”, which \(what)"
        }
        return nil
    }

    /// The home folder may be reached through a link, and so may anything in it.
    private static func relative(_ path: String, to home: String) -> String? {
        for root in [home, Safety.canonical(home), OpenFiles.realPath(home) ?? home] where path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        return nil
    }

    // MARK: by place

    /// In ~/Library, apps keep your data next to their caches. Only these fill themselves again.
    private static let refilledInLibrary = [
        "caches", "logs", "developer/xcode/deriveddata", "developer/coresimulator/caches", "developer/coresimulator/devices",
    ]
    /// What browsers, and the many apps built on one, call their caches.
    private static let browserCaches: Set<String> = [
        "cache", "code cache", "gpucache", "cacheddata", "shadercache", "grshadercache", "dawncache", "dawngraphitecache", "dawnwebgpucache",
    ]
    /// Hidden folders in the home folder hold settings, sign-ins and keys. These hold only
    /// what a tool has downloaded.
    private static let downloads = [
        ".cache", ".npm/_cacache", ".npm/_npx", ".npm/_logs", ".gradle/caches", ".gradle/wrapper", ".cargo/registry", ".cargo/git",
        ".rustup/toolchains", ".bun/install/cache", ".pnpm-store", ".local/share/pnpm/store", ".yarn/cache", ".yarn/berry/cache",
        ".m2/repository", ".ollama/models", ".lmstudio/models", ".nvm/versions", ".pyenv/versions", ".conda/pkgs", ".pub-cache",
        ".nuget/packages", ".vscode/extensions", ".cursor/extensions",
    ]

    private static func isInside(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }

    /// `inside` is relative to the home folder, in lower case.
    private static func byPlace(_ inside: String) -> String? {
        let parts = inside.split(separator: "/").map(String.init)
        if parts.first == "library" {
            let place = parts.dropFirst().joined(separator: "/")
            if refilledInLibrary.contains(where: { isInside(place, $0) }) { return nil }
            if parts.count > 3, parts[1] == "developer", parts[2] == "xcode", parts[3].hasSuffix(" devicesupport") { return nil }
            if parts.count > 3, parts[1] == "application support", parts.dropFirst(3).contains(where: browserCaches.contains) { return nil }
            return isInside(place, "application support/mobilesync") ? "it is a backup of an iPhone or iPad" : "it is data an app saved"
        }
        if inside.hasPrefix("."), !downloads.contains(where: { isInside(inside, $0) }) {
            return "hidden items in your home folder hold settings and sign-ins"
        }
        return nil
    }

    // MARK: by name

    private static let keys = "may hold keys or sign-ins", mail = "may hold mail or messages", work = "may hold photo, music or video work"

    private static let names: [String: String] = {
        var out: [String: String] = ["localhistory": "may hold older versions of your code"]
        for name in [".ssh", ".gnupg", ".password-store", ".aws", ".azure", ".kube", ".netrc", ".git-credentials", "keychains", "id_rsa", "id_dsa", "id_ecdsa",
                     "id_ed25519", "wallet.dat", "adbkey", "credentials.toml", "login data", "key4.db", "logins.json"] { out[name] = keys }
        for name in ["chatstorage.sqlite", "chat.db"] { out[name] = mail }
        for name in ["photo booth library", "media.localized", "itunes media"] { out[name] = work }
        return out
    }()

    private static let endings: [String: String] = {
        var out: [String: String] = ["backupdb": "may hold backups"]
        for ending in ["keychain", "keychain-db", "ppk", "kdbx", "1pux", "opvault", "agilekeychain", "keystore", "jks", "p12", "pfx"] { out[ending] = keys }
        for ending in ["mbox", "olm", "pst", "ost"] { out[ending] = mail }
        for ending in ["photoslibrary", "photolibrary", "aplibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band",
                       "cocatalog", "lrlibrary", "lrcat"] { out[ending] = work }
        return out
    }()

    /// What a file or folder with this name may hold. Goes on after "it".
    static func byName(_ name: String) -> String? {
        let low = name.lowercased()
        if let what = names[low] { return what }
        guard let dot = low.lastIndex(of: "."), let what = endings[String(low[low.index(after: dot)...])] else { return nil }
        return low == "debug.keystore" ? nil : what         // the same public key in every Android project
    }

    /// Packages bring keys along for their own tests, so names say nothing where they are kept.
    private static let packageFolders: Set<String> = ["node_modules", ".venv", "venv", "site-packages", "pods", "deriveddata", ".next"]
    private static let packagePlaces = downloads + ["go/pkg/mod"]

    /// Whether this folder is one that holds downloaded packages.
    static func holdsPackages(_ folder: String) -> Bool {
        let low = folder.lowercased()
        return packageFolders.contains((low as NSString).lastPathComponent) || packagePlaces.contains { low.hasSuffix("/" + $0) }
    }

    /// Whether it is such a folder, or anywhere inside one.
    static func isAmongPackages(_ path: String) -> Bool {
        let low = path.lowercased() + "/"
        return low.split(separator: "/").contains { packageFolders.contains(String($0)) } || packagePlaces.contains { low.contains("/" + $0 + "/") }
    }
}
