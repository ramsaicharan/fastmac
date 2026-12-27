import Foundation

/// The storage watch decides what to put in front of someone and, for the temp folder,
/// what to delete. These checks pin both: the projection must not cry wolf, the detector
/// must never pick up a profile a browser is using, and a clear must re-validate.
enum StorageWatchSelfCheck {
    static func run() -> [String] {
        var out: [String] = []
        func check(_ ok: Bool, _ label: String) { out.append("\(ok ? "PASS" : "FAIL") storage watch: \(label)") }
        let gb: Int64 = 1_073_741_824
        let now = Date()

        // MARK: Trend

        var few = FreeSpaceTrend()
        few.record(free: 50 * gb, at: now.addingTimeInterval(-3_600))
        few.record(free: 40 * gb, at: now)
        check(few.declinePerDay(now: now) == nil, "two readings are not enough to project")

        var flat = FreeSpaceTrend()
        for h in stride(from: 48, through: 0, by: -2) { flat.record(free: 60 * gb, at: now.addingTimeInterval(-Double(h) * 3_600)) }
        check(flat.declinePerDay(now: now) == 0, "steady free space reports no decline")
        check(flat.daysUntil(floor: 5 * gb, currentFree: 60 * gb, now: now) == nil, "steady free space projects nothing")

        // Today's real shape: about 7 GB a day out of the temp folder.
        var leak = FreeSpaceTrend()
        for h in stride(from: 72, through: 0, by: -1) {
            leak.record(free: 10 * gb + Int64(Double(h) / 24 * 7 * Double(gb)), at: now.addingTimeInterval(-Double(h) * 3_600))
        }
        let decline = leak.declinePerDay(now: now) ?? 0
        check(abs(decline - 7 * Double(gb)) < 0.05 * 7 * Double(gb), "measures a 7 GB/day decline within 5%")
        let days = leak.daysUntil(floor: 5 * gb, currentFree: 10 * gb, now: now) ?? -1
        check(days > 0.6 && days < 0.8, "projects about 0.7 days to the 5 GB floor")
        check(StorageWatchPolicy.filling(trend: leak, free: 10 * gb, now: now)?.urgency == .critical,
              "a disk full within two days is critical")

        var slow = FreeSpaceTrend()
        for h in stride(from: 72, through: 0, by: -1) {
            slow.record(free: 80 * gb + Int64(Double(h) / 24 * 0.3 * Double(gb)), at: now.addingTimeInterval(-Double(h) * 3_600))
        }
        check(StorageWatchPolicy.filling(trend: slow, free: 80 * gb, now: now) == nil,
              "ordinary daily wobble below 1 GB/day raises nothing")

        // A big cleanup mid-window is growth, not a leak.
        var cleaned = FreeSpaceTrend()
        for h in stride(from: 72, through: 0, by: -1) {
            cleaned.record(free: (h > 36 ? 10 : 70) * gb, at: now.addingTimeInterval(-Double(h) * 3_600))
        }
        check(StorageWatchPolicy.filling(trend: cleaned, free: 70 * gb, now: now) == nil,
              "freeing space mid-window does not read as filling")

        var throttled = FreeSpaceTrend()
        throttled.record(free: 50 * gb, at: now.addingTimeInterval(-600))
        throttled.record(free: 49 * gb, at: now)
        check(throttled.points.count == 1, "readings closer than 30 minutes are merged")

        var aged = FreeSpaceTrend()
        aged.record(free: 50 * gb, at: now.addingTimeInterval(-20 * 86_400))
        aged.record(free: 50 * gb, at: now.addingTimeInterval(86_400 * 2))     // clock skew
        aged.record(free: 50 * gb, at: now)
        check(aged.points.count == 1, "drops readings older than 14 days and readings from the future")

        // MARK: Temp browser profiles, against a real fixture folder

        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "fastmac-storage-check-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        let old = now.addingTimeInterval(-2 * 3_600)
        func profile(_ name: String, marker: String = "Local State", at date: Date, lockPID: pid_t? = nil, bytes: Int = 4_096) -> String {
            let path = root + "/" + name
            try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
            fm.createFile(atPath: path + "/" + marker, contents: Data(count: bytes))
            fm.createFile(atPath: path + "/Last Version", contents: Data("140.0".utf8))
            if let lockPID { try? fm.createSymbolicLink(atPath: path + "/SingletonLock", withDestinationPath: "Rams-MacBook-\(lockPID)") }
            for p in [path + "/" + marker, path + "/Last Version", path] { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: p) }
            return path
        }
        let idle = profile("fbp-k3Xw9Q", at: old, bytes: 200_000)
        let staleLock = profile("fbp-T7bZ2m", marker: "DevToolsActivePort", at: old, lockPID: 1_999_999_999)
        _ = profile("fbp-b9Tz4W", at: now)                  // in use, and still tells what names this test gives
        // Named by a person, random but the only one, and one somebody came back to days later.
        let picked = profile("chrome-debug", at: old), lone = profile("probe.x7Kq2P", at: old), kept = profile("fbp-q9XzR2", at: old)
        try? fm.setAttributes([.creationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: kept)
        _ = profile("shots-recent", at: now)
        _ = profile("nib-live", at: old, lockPID: getpid())
        let notProfile = root + "/plain-old-folder"
        try? fm.createDirectory(atPath: notProfile, withIntermediateDirectories: true)
        try? fm.setAttributes([.modificationDate: old], ofItemAtPath: notProfile)
        // One name Chromium also uses proves nothing: anyone can have a folder "Default".
        for (name, inside) in [("settings-backup", "Default/notes.txt"), ("one-name", "Local State")] {
            let path = root + "/" + name + "/" + inside
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: path, contents: Data(count: 100))
            check(!TempBrowserProfiles.isProfile(root + "/" + name), "\(inside) alone does not make a browser profile")
        }
        try? fm.createSymbolicLink(atPath: root + "/link-to-idle", withDestinationPath: idle)
        fm.createFile(atPath: root + "/a-file", contents: Data(count: 10))

        let reading = TempBrowserProfiles.read(directories: [root], now: now)
        check(Set(reading.idle) == Set([idle, staleLock]), "finds exactly the idle and stale-lock profiles")
        check(reading.active == 3, "counts recent profiles and a live-lock profile as in use")
        check(!reading.idle.contains(notProfile), "ignores folders that are not Chromium profiles")
        check(!reading.idle.contains(root + "/link-to-idle"), "ignores symlinks, even to a real profile")
        check(Set(reading.others) == [picked, lone, kept], "keeps apart what may be somebody's: a picked name, a single random one, one used for days")
        let sizes = TempBrowserProfiles.size(of: reading.idle)
        check(!sizes.estimated && sizes.bytes > 200_000, "measures sizes exactly when there are only a few")
        check(TempBrowserProfiles.lockHolderAlive(root + "/nib-live"), "a lock held by a live process means in use")
        check(!TempBrowserProfiles.lockHolderAlive(staleLock), "a lock from a dead process is stale")

        // Re-validation: a profile picked up again after the reading must be skipped.
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: staleLock + "/DevToolsActivePort")
        let holding = root + "/holding"
        var freed: Int64 = 0
        let result = TempBrowserProfiles.clear(reading.idle, directories: [root], now: now, holding: holding, log: false) { freed += $0 }
        check(result.moved == 1 && result.skipped == 1 && result.bytes >= 200_000 && freed >= 200_000, "re-validates at clear time and skips a profile that became active")
        check(!fm.fileExists(atPath: idle) && fm.fileExists(atPath: staleLock), "only the still-idle profile goes")
        check(((try? fm.contentsOfDirectory(atPath: holding)) ?? []).isEmpty, "nothing of it is left behind")
        // Folders made for this, one of them in a folder that is not listed.
        let elsewhere = profile("deeper/fbp-w4Kp8Z", at: old)
        let outside = TempBrowserProfiles.clear([root, elsewhere, root + "/deeper", notProfile], handMade: true, directories: [root], now: now, holding: holding, log: false)
        check(outside.moved == 0 && outside.skipped == 4 && fm.fileExists(atPath: elsewhere) && fm.fileExists(atPath: notProfile), "refuses anything that is not a profile directly in the temp folder")

        let many = root + "/many"
        try? fm.createDirectory(atPath: many, withIntermediateDirectories: true)
        for i in 0..<7 {
            let p = many + "/fbp-a\(i)Bc\(i)D"
            try? fm.createDirectory(atPath: p, withIntermediateDirectories: true)
            for name in ["Local State", "Variations"] { fm.createFile(atPath: p + "/" + name, contents: Data(count: 8_192)) }
            for q in [p + "/Local State", p + "/Variations", p] { try? fm.setAttributes([.modificationDate: old], ofItemAtPath: q) }
        }
        let all = TempBrowserProfiles.read(directories: [many], now: now).idle, sampled = TempBrowserProfiles.size(of: all, sampleLimit: 3)
        check(all.count == 7 && sampled.estimated && sampled.bytes == 7 * 16_384, "estimates from a sample when there are many, and says so")

        // Whose is it? Random endings are a program's, words are a person's.
        let hand = ["chrome-debug", "chrome-9222", "my-chrome-profile", "work_Profile1", "chrome-iPhone15Pro", "chrome-Release2024", "debug-LinkedIn", "qa-testUser",
                    "chrome-session2", "chrome-login2fa", "chrome.backup", "debug-GitHub", "chrome-AWS2FA", "chrome-20261226", "tmpprofiles", "Chrome", "chrome-v2beta3",
                    "playwright-login", "puppeteer-whatsapp", "playwright_chromium_me", "tmp_profile", "tmp_twitter", "tmp_chrome1", "tmplogin2fa", "chrome-B2BSaaS", "chrome-crm2db", "scoped_dir"]
        check(TempBrowserProfiles.throwaway(hand).isEmpty, "a name somebody picked is never taken for a test's (\(TempBrowserProfiles.throwaway(hand).sorted().joined(separator: ", ")))")
        let made = [".org.chromium.Chromium.Xa81kq", "playwright_chromiumdev_profile-Ab3dE9", "puppeteer_dev_chrome_profile-x7Kq2P", "puppeteer_dev_profile-b9Tz4W", "scoped_dir123_456",
                    "tmpk3x_9ab2", "chrome-1766750000", "chrome-1766750000123", "run-0B0C2C0E-3C3E-4E55-9B8C-0D8A6A2E8F11"]
        check(TempBrowserProfiles.throwaway(made) == Set(made), "test tools are known by the names they use (\(Set(made).subtracting(TempBrowserProfiles.throwaway(made)).sorted().joined(separator: ", ")))")
        let some = ["chrome-x7Kq2P", "chrome-b9Tz4W"], words = ["chrome-GitHub", "chrome-PayPal", "chrome-iCloud", "chrome-202612", "chrome-logins"]
        check(TempBrowserProfiles.throwaway(some + words).isEmpty, "two that look random may still be somebody's")
        check(TempBrowserProfiles.throwaway(some + words + ["chrome-T7bZ2m"]) == Set(some + ["chrome-T7bZ2m"]), "three are a test's, and the words beside them are not")
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        let row = (0..<400).map { _ in "fbp-" + String((0..<6).map { _ in letters.randomElement()! }) }
        let seen = TempBrowserProfiles.throwaway(row + ["fbp-logins", "fbp-work12"])
        check(seen.count >= 350 && !seen.contains("fbp-logins") && !seen.contains("fbp-work12"), "in a long row of random endings nearly all are recognised, a word among them is not (\(seen.count) of 400)")

        // Chrome's own hidden profile folders and a second temp folder (like /private/tmp).
        let shared = root + "/shared-tmp"
        try? fm.createDirectory(atPath: shared, withIntermediateDirectories: true)
        let hidden = profile(".org.chromium.Chromium.Xa81kq", at: old)
        let otherHidden = profile(".cache-not-chrome", at: old)
        let sharedRoot = root
        func sharedProfile(_ name: String) -> String {
            let path = shared + "/" + name
            try? fm.createDirectory(atPath: path + "/Default", withIntermediateDirectories: true)
            for name in ["Local State", "Default/Preferences"] { fm.createFile(atPath: path + "/" + name, contents: Data(count: 4_096)) }
            for p in [path + "/Local State", path + "/Default", path] { try? fm.setAttributes([.modificationDate: old], ofItemAtPath: p) }
            return path
        }
        let viewCheck = sharedProfile("aaa-view-check.T7bZ2m")
        for name in ["aaa-view-check.q9XzR2", "aaa-view-check.Zk7pW3"] { _ = sharedProfile(name) }
        let both = TempBrowserProfiles.read(directories: [sharedRoot, shared], now: now)
        check(both.idle.contains(hidden), "finds Chrome's own hidden .org.chromium.Chromium profile folders")
        check(!both.idle.contains(otherHidden), "ignores other hidden folders, even ones that look like profiles")
        check(both.idle.contains(viewCheck), "finds idle profiles in a second temp folder such as /private/tmp")
        check(TempBrowserProfiles.read(directories: [root], now: now).idle.contains(viewCheck) == false,
              "a folder that is not listed is never read")
        let deleted = TempBrowserProfiles.clear([viewCheck, hidden, otherHidden], handMade: true, directories: [sharedRoot, shared], now: now, holding: holding, log: false)
        check(deleted.moved == 2 && deleted.skipped == 1, "deletes idle profiles from both folders and refuses the other hidden folder")
        check(!fm.fileExists(atPath: viewCheck) && !fm.fileExists(atPath: hidden) && fm.fileExists(atPath: otherHidden),
              "the profiles are deleted outright, so their space comes back at once")
        check(TempBrowserProfiles.directories.contains("/private/tmp") && TempBrowserProfiles.directories.contains(TempBrowserProfiles.directory),
              "watches the user temp folder and /private/tmp")

        // MARK: Policy

        func line(_ id: String, _ bytes: Int64, offered: Bool = true) -> CleanSummary.Line {
            .init(id: id, title: id, bytes: bytes, count: 1, offered: offered, dead: true)
        }
        let yesterday = CleanSummary(at: now.addingTimeInterval(-86_400), lines: [line("tests", gb), line("chrome", 2 * gb)])
        let today = CleanSummary(at: now, lines: [line("tests", 4 * gb), line("chrome", 2 * gb), line("npm", gb, offered: false), line("profiles", gb / 4)])
        check(today.offered == 6 * gb + gb / 4, "the offer counts only what is chosen and free to go")
        check(today.names == "tests, chrome and 1 more", "the offer names the biggest first")
        check(CleanSummary(at: now, lines: [
            .init(id: "a", title: "Chrome cache", bytes: 9, count: 1, offered: true, dead: false),
            .init(id: "b", title: "Old test cache in Game", bytes: 8, count: 1, offered: true, dead: true)]).names == "Chrome cache and old test cache in Game", "the names read as one sentence")
        check(today.fastestGrowing(since: yesterday)?.title == "tests" && today.fastestGrowing(since: yesterday)?.grew == 3 * gb, "names the line that grew most")
        check(yesterday.fastestGrowing(since: today) == nil, "nothing grew, nothing is named")
        check(StorageWatchPolicy.clean(CleanSummary(at: now, lines: [line("a", gb / 2)])) == nil, "under a gigabyte is not worth a word")
        check(StorageWatchPolicy.clean(nil) == nil, "no look yet, no finding")
        let found = StorageWatchPolicy.clean(today)
        check(found?.urgency == .attention && found?.action == .clean, "6 GB of files to clean needs attention and opens the Clean list")
        let small = StorageWatchPolicy.clean(yesterday)!
        check(small.urgency == .comfortable, "3 GB is mentioned quietly")

        let why = StorageWatchPolicy.cause(trend: leak, clean: today, before: yesterday, now: now)
        check(why == "tests grew by 3.0 GiB in the past day.", "the alert says what grew, by how much and since when")
        var swapping = FreeSpaceTrend()
        for h in stride(from: 24, through: 0, by: -1) {
            swapping.record(free: 20 * gb, swap: Int64(24 - h) * gb / 4, at: now.addingTimeInterval(-Double(h) * 3_600))
        }
        check(swapping.swapGrowth(now: now) == 6 * gb, "measures how much swap grew in a day")
        check(StorageWatchPolicy.cause(trend: swapping, clean: yesterday, before: yesterday, now: now)?.hasPrefix("Swap") == true, "names swap when no folder grew")
        check(StorageWatchPolicy.cause(trend: leak, clean: nil, before: nil, now: now) == nil, "says nothing when nothing was measured")

        let day: TimeInterval = 86_400
        let apps = [
            AppUse(name: "Xcode", path: "/Applications/Xcode.app", bytes: 4 * gb, lastUsed: nil, installed: now.addingTimeInterval(-400 * day)),
            AppUse(name: "iMovie", path: "/Applications/iMovie.app", bytes: 4 * gb, lastUsed: nil, installed: now.addingTimeInterval(-400 * day)),
            AppUse(name: "Docker", path: "/Applications/Docker.app", bytes: 2 * gb, lastUsed: now.addingTimeInterval(-150 * day), installed: nil),
            AppUse(name: "Fresh", path: "/Applications/Fresh.app", bytes: 3 * gb, lastUsed: nil, installed: now.addingTimeInterval(-10 * day)),
            AppUse(name: "Daily", path: "/Applications/Daily.app", bytes: 3 * gb, lastUsed: now.addingTimeInterval(-day), installed: nil),
            AppUse(name: "Small", path: "/Applications/Small.app", bytes: gb / 4, lastUsed: nil, installed: now.addingTimeInterval(-900 * day)),
            AppUse(name: "Unknown", path: "/Applications/Unknown.app", bytes: 3 * gb, lastUsed: nil, installed: nil),
        ]
        let dormant = DormantApps.select(apps, now: now, excluding: ["/Applications/Xcode.app"]).map(\.name)
        check(dormant == ["iMovie", "Docker"], "flags large apps unused for 4+ months, and nothing else")
        check(!dormant.contains("Xcode"), "never flags the toolchain the command line is using")
        check(StorageWatchPolicy.dormant([])==nil && StorageWatchPolicy.dormant(apps.filter { dormant.contains($0.name) })?.action == .open(.apps),
              "dormant apps open Applications instead of acting from the popup")

        func scan(_ ago: TimeInterval, documents: Int64) -> HistoryEntry {
            HistoryEntry(id: UUID().uuidString, root: NSHomeDirectory(), bytes: documents, files: 1, dirs: 1, elapsed: 1,
                         scannedAt: now.addingTimeInterval(-ago), diskFreeAtScan: nil, diskTotalAtScan: nil,
                         children: [HistoryChild(name: "Documents", path: NSHomeDirectory() + "/Documents", bytes: documents)])
        }
        check(StorageWatchPolicy.staleScan(entries: [], now: now)?.id == "no-scan", "suggests a first scan when there is none")
        check(StorageWatchPolicy.staleScan(entries: [scan(5 * day, documents: 50 * gb)], now: now) == nil, "a recent scan needs no reminder")
        let grown = StorageWatchPolicy.staleScan(entries: [scan(30 * day, documents: 131 * gb), scan(60 * day, documents: 52 * gb)], now: now)
        check(grown?.action == .open(.history) && grown?.detail.contains("Documents grew by") == true,
              "a stale scan names the folder that grew between the last two scans")

        let critical = StorageWatchPolicy.filling(trend: leak, free: 10 * gb, clean: today, before: yesterday, now: now)!
        check(critical.detail.contains("tests grew by 3.0 GiB"), "a filling disk comes with its cause")
        check(StorageWatchPolicy.filling(trend: leak, free: 10 * gb, canCompare: true, now: now)?.action == .open(.history), "with two scans it opens the comparison")
        let review = StorageFinding(id: "x", kind: .leftovers, title: "x", detail: "", bytes: 3 * gb, urgency: .comfortable, action: .open(.cleanup), actionTitle: "Review")
        let calm = StorageWatchPolicy.ranked([review, found!, critical], diskStatus: .comfortable)
        check(calm.map(\.urgency) == [.critical, .attention, .comfortable], "ranks critical, then attention, then the rest")
        check(StorageWatchPolicy.popup(calm).map(\.id) == ["filling"], "beside its own Clean card the popup shows one thing at most")
        check(StorageWatchPolicy.popup([review]).isEmpty, "a calm Mac gets a quiet popup")
        check(StorageWatchPolicy.ranked([review], diskStatus: .critical).first?.urgency == .attention, "when the disk is tight, a 3 GB win is promoted")

        check(StorageWatchPolicy.notifiable(found!, previouslyNotified: nil), "a new problem notifies")
        check(!StorageWatchPolicy.notifiable(found!, previouslyNotified: "attention"), "the same problem does not notify twice")
        check(StorageWatchPolicy.notifiable(critical, previouslyNotified: "attention"), "getting worse notifies again")
        let dormantFinding = StorageWatchPolicy.dormant(apps.filter { dormant.contains($0.name) })!
        var promoted = dormantFinding; promoted.urgency = .attention
        check(!StorageWatchPolicy.notifiable(promoted, previouslyNotified: nil), "unused apps never trigger a notification")

        // MARK: Persistence

        let stateURL = URL(fileURLWithPath: root + "/state/storage-watch.json")
        var state = StorageWatchState()
        state.trend = leak
        state.clean = today
        state.notified["clean"] = "attention"
        state.save(to: stateURL)
        let loaded = StorageWatchState.load(from: stateURL)
        check(loaded.trend.points.count == leak.points.count && loaded.clean?.lines == today.lines
              && loaded.notified == state.notified, "state survives a save and load")
        try? Data("{\"version\":1,\"trend\":{\"poi".utf8).write(to: stateURL)
        check(StorageWatchState.load(from: stateURL).trend.points.isEmpty, "a truncated state file starts fresh instead of failing")
        try? Data("{\"version\":99}".utf8).write(to: stateURL)
        check(StorageWatchState.load(from: stateURL).version == StorageWatchState.currentVersion,
              "a state file from a newer version is not misread")

        try? Data(#"{"version":1,"trend":{"points":[{"at":"2026-12-01T10:00:00Z","free":5}]},"caches":{"npm":{"bytes":7}},"apps":{},"notified":{}}"#.utf8).write(to: stateURL)
        let older = StorageWatchState.load(from: stateURL)
        check(older.trend.points.count == 1 && older.clean == nil, "a state file from before the Clean list keeps its free-space history")

        // MARK: The watcher, end to end

        MainActor.assumeIsolated {
            let watch = StorageWatch(persists: false, startsTimers: false, engine: .none)
            var rises: [String] = []
            var deliver = false
            watch.onRise = { finding in rises.append(finding.id); return deliver }
            watch.seed(clean: today, history: [scan(2 * day, documents: 50 * gb)], free: 10 * gb, now: now)
            check(watch.findings.first?.id == "clean" && watch.cleaning.summary == today, "what can be cleaned reaches the popup's card")
            check(rises == ["clean"], "a new problem is offered for notification")
            watch.seed(free: 10 * gb, now: now)
            check(rises.count == 2, "a refused notification (switched off) does not use up the rise")
            deliver = true
            watch.seed(free: 10 * gb, now: now)
            watch.seed(free: 10 * gb, now: now)
            check(rises.count == 3, "once delivered, the same problem stays quiet")
            watch.seed(clean: CleanSummary(at: now, lines: []), free: 10 * gb, now: now)
            check(watch.findings.isEmpty, "the finding disappears once the files are gone")
            watch.seed(clean: today, free: 10 * gb, now: now)
            check(rises.count == 4, "a problem that comes back notifies again")
        }
        MainActor.assumeIsolated { cleanFlow(check) }
        return out
    }

    /// The Clean flow with a pretend engine: nothing here reads or deletes a file.
    @MainActor
    private static func cleanFlow(_ check: (Bool, String) -> Void) {
        func wait(_ what: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !what(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        func item(_ id: String, _ bytes: Int64, ticked: Bool, blocked: String? = nil) -> CleanItem {
            CleanItem(id: id, kind: .cache, title: id, detail: "", place: "/fixture", bytes: bytes, count: 1, ticked: ticked, blocked: blocked, work: .folders([]))
        }
        final class Log: @unchecked Sendable { var looks = 0; var cleaned: [String] = [] }
        let log = Log()
        let engine = CleanCenter.Engine(look: { log.looks += 1; return [item("a", 100, ticked: true), item("b", 50, ticked: false), item("open", 70, ticked: true, blocked: "Quit it first")] },
                                        clean: { items, progress in
                                            log.cleaned += items.map(\.id)
                                            for item in items { progress(item.bytes); usleep(200_000) }
                                            return Cleaner.Report(bytes: items.reduce(0) { $0 + $1.bytes }, count: items.count, cleaned: Set(items.map(\.id)))
                                        }, free: { 5 << 30 }, profiles: { [] })
        let center = CleanCenter(engine: engine)
        var saved = 0
        center.onChange = { _ in saved += 1 }
        center.clean()
        check(center.phase == .resting && log.cleaned.isEmpty, "nothing can be deleted before the list was shown")
        center.open(.popup)
        check(center.phase == .looking, "opening the list starts a look")
        center.clean()
        check(log.cleaned.isEmpty, "nothing can be deleted while it is still looking")
        wait { center.phase == .ready }
        check(center.chosen == ["a"] && center.chosenBytes == 100, "starts with the safe lines ticked, and never one that is in use")
        check(saved == 1 && center.summary?.offered == 100, "the result is handed over to be saved")
        center.toggle("open"); center.toggle("nothing")
        check(center.chosen == ["a"], "a line in use cannot be ticked")
        center.toggle("a")
        center.clean()
        check(center.phase == .ready && log.cleaned.isEmpty, "with nothing ticked, Delete does nothing")
        center.toggle("a"); center.toggle("b")
        center.clean()
        check(center.phase == .cleaning && center.goal == 150, "deleting starts at once and knows how much it will free")
        center.clean(); center.toggle("a"); center.look()
        center.close(.popup)
        check(center.phase == .cleaning, "closing the popup does not stop it")
        wait { center.removed > 0 }
        check(center.removed == 100, "progress is reported on the way (\(center.removed))")
        wait { center.phase == .resting }
        check(log.cleaned == ["a", "b"], "each chosen line is deleted once, and nothing else")
        check(center.outcome == "Deleted \(fmt(150)). \(fmt(5 << 30)) free now.", "says what came back and how much is free")
        check(center.summary?.lines.map(\.id) == ["open"] && center.items.isEmpty, "the card no longer offers what is gone, and the list is let go")
        center.open(.popup); center.close(.popup)
        check(center.phase == .resting, "closing while it looks gives up on the look")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(center.items.isEmpty && center.phase == .resting, "and its late answer is ignored")
        center.open(.window); center.open(.popup); wait { center.phase == .ready }
        center.close(.popup)
        check(!center.items.isEmpty, "the list stays while the dashboard still shows it")
        let named = center.chosenItems
        center.toggle("a"); center.toggle("b"); log.cleaned = []
        center.clean(named); wait { center.phase == .ready }
        check(log.cleaned == ["a"], "a dialog deletes the lines it named, whatever was ticked since")
    }
}
