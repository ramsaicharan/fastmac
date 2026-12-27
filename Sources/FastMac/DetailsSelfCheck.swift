import Foundation

/// What a process is, the Command-K search, loaded models and the startup baseline.
enum DetailsSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ title: String, _ value: Bool) { lines.append("\(value ? "PASS" : "FAIL")  " + title) }

        check("unknown processes stay unknown", ProcessExplanation.explain(path: "/tmp/WindowServer", name: "WindowServer").role.contains("does not have"))
        check("system explanation is scoped to a system executable path", ProcessExplanation.explain(path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", name: "WindowServer").role.contains("Composes windows"))
        check("helper explanation identifies bundle association", ProcessExplanation.explain(path: "/Applications/Fixture.app/Contents/Frameworks/Helper", name: "Helper").role.contains("helper inside"))
        check("a runtime name is not treated as a verified project", ProcessExplanation.explain(path: "/usr/local/bin/node", name: "node").role.contains("does not establish"))

        let entries = [PaletteEntry(id: "a", title: "Overview", detail: "why is my Mac slow", icon: "", action: .navigate(.health)),
                       PaletteEntry(id: "b", title: "Stop Node server", detail: "Port 3000 /fixture/project", icon: "", action: .navigate(.projects))]
        check("search takes several words in any case", PaletteSearch.filter(entries, query: "NODE 3000").map(\.id) == ["b"])
        check("search looks at the description too", PaletteSearch.filter(entries, query: "slow").map(\.id) == ["a"])
        check("no match stays empty", PaletteSearch.filter(entries, query: "missing-query").isEmpty)
        check("everyday words find a page", ["slow", "ram", "junk", "login"].allSatisfy { !PaletteSearch.filter(PaletteEntry.pages, query: $0).isEmpty })
        check("every page can be found by its name", ViewKind.allCases.allSatisfy { page in
            PaletteSearch.filter(PaletteEntry.pages, query: page.fullTitle).contains { if case .navigate(page) = $0.action { true } else { false } } })

        let ollama = Data(#"{"models":[{"name":"fixture:small","digest":"sha-test","size":4096,"size_vram":2048,"details":{"quantization_level":"Q4"}}]}"#.utf8)
        let lm = Data(#"{"models":[{"key":"fixture","display_name":"Fixture","size_bytes":999999,"loaded_instances":[{"id":"instance-1","config":{"context_length":4096}}]},{"key":"disk-only","size_bytes":100,"loaded_instances":[]}]}"#.utf8)
        let o = try? LocalModelDecoder.decode(ollama, runtime: .ollama)
        let l = try? LocalModelDecoder.decode(lm, runtime: .lmStudio)
        check("Ollama uses runtime-reported RAM and GPU figures", o?.first?.memoryBytes == 4096 && o?.first?.gpuBytes == 2048)
        check("LM Studio disk-only models are not shown as loaded", l?.count == 1 && l?.first?.instance == "instance-1")
        check("LM Studio file size is never reported as active RAM", l?.first?.memoryBytes == nil)
        check("missing metric stays unavailable", LocalModelDecoder.bytes(nil) == nil)
        check("negative memory is rejected", LocalModelDecoder.bytes(-1) == nil)
        check("boolean memory is rejected", LocalModelDecoder.bytes(true) == nil)
        check("overflow memory is rejected", LocalModelDecoder.bytes(Double(Int64.max)) == nil)
        check("fractional bytes are rejected", LocalModelDecoder.bytes(1.5) == nil)
        check("bad runtime response does not mean zero loaded models", (try? LocalModelDecoder.decode(Data("{}".utf8), runtime: .ollama)) == nil)
        check("explicit empty response is a valid unloaded state", (try? LocalModelDecoder.decode(Data(#"{"models":[]}"#.utf8), runtime: .ollama))?.isEmpty == true)
        check("oversized response is rejected", (try? LocalModelDecoder.decode(Data(repeating: 32, count: 1_048_577), runtime: .ollama)) == nil)
        if let model = o?.first, let body = try? LocalModelDecoder.unloadBody(model), let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            check("Ollama unload never sends a prompt or requests deletion", json["prompt"] == nil && json["keep_alive"] as? Int == 0 && json["model"] as? String == model.instance)
        } else { check("Ollama unload fixture decodes", false) }
        if let model = l?.first, let body = try? LocalModelDecoder.unloadBody(model), let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            check("LM Studio unload targets the reviewed instance", json["instance_id"] as? String == "instance-1" && json.count == 1)
        } else { check("LM Studio unload fixture decodes", false) }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fastmac-startup-baseline-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fact = StartupFact(id: "/fixture/a.plist", label: "a", owner: "Fixture", domain: "User", program: "/fixture/a", fingerprint: "original")
        let changed = StartupFact(id: fact.id, label: fact.label, owner: fact.owner, domain: fact.domain, program: fact.program, fingerprint: "changed")
        var baseline = StartupBaseline(accepted: [fact.id: fact])
        check("unchanged startup configuration produces no alert", StartupBaseline.changes(current: [fact], baseline: baseline).isEmpty)
        check("changed startup configuration is distinguished from a new entry", StartupBaseline.changes(current: [changed], baseline: baseline).first?.prior != nil)
        check("missing startup entries do not claim removal", StartupBaseline.changes(current: [], baseline: baseline).isEmpty)
        baseline.accepted[fact.id] = changed
        check("acknowledgement applies only to the reviewed configuration", StartupBaseline.changes(current: [changed], baseline: baseline).isEmpty && !StartupBaseline.changes(current: [fact], baseline: baseline).isEmpty)
        do {
            let repo = StartupBaselineRepository(url: directory.appendingPathComponent("baseline.json"))
            check("first run has no accepted baseline", try repo.read() == nil)
            try repo.write(baseline)
            check("startup acknowledgements survive reload", try repo.read()?.accepted[fact.id] == changed)
            try Data("broken".utf8).write(to: repo.url)
            check("corrupt baseline is reported instead of silently reset", (try? repo.read()) == nil)
        } catch { check("startup baseline fixture persistence", false) }
        return lines
    }

    static func asyncChecks() async -> [String] {
        var lines: [String] = []
        func check(_ title: String, _ value: Bool) { lines.append("\(value ? "PASS" : "FAIL")  " + title) }
        let model = LoadedLocalModel(runtime: .ollama, name: "fixture", instance: "fixture", fingerprint: "digest-a", memoryBytes: nil, gpuBytes: nil, quantization: nil)
        final class Calls { var paths: [String] = []; var reads = 0 }
        let calls = Calls()
        let client = LocalModelClient(transport: { _, path, _, body in
            calls.paths.append(path)
            if body != nil { return Data(#"{"done":true}"#.utf8) }
            calls.reads += 1
            return Data((calls.reads == 1 ? #"{"models":[{"name":"fixture","digest":"digest-a"}]}"# : #"{"models":[]}"#).utf8)
        })
        do {
            let absent = try await client.unload(model, token: "")
            check("unload revalidates, posts, and confirms absence in that order", absent && calls.paths == ["/api/ps", "/api/generate", "/api/ps"])
        } catch { check("unload workflow succeeds against fixture transport", false) }
        let changedCalls = Calls()
        let changed = LocalModelClient(transport: { _, path, _, _ in
            changedCalls.paths.append(path)
            return Data(#"{"models":[{"name":"fixture","digest":"digest-b"}]}"#.utf8)
        })
        do { _ = try await changed.unload(model, token: ""); check("changed model blocks unload", false) }
        catch { check("changed model blocks unload without a POST", changedCalls.paths == ["/api/ps"]) }
        let stillLoaded = LocalModelClient(transport: { _, _, _, _ in Data(#"{"models":[{"name":"fixture","digest":"digest-a"}]}"#.utf8) })
        do { check("accepted unload is not equated to disappearance", try await !stillLoaded.unload(model, token: "")) }
        catch { check("still-loaded fixture is readable", false) }
        let neverCalled = Calls()
        let invalid = LocalModelClient(transport: { _, path, _, _ in neverCalled.paths.append(path); return Data() })
        do { _ = try await invalid.models(.lmStudio, token: "x\r\ny"); check("invalid token refused", false) }
        catch { check("header injection rejected before transport", neverCalled.paths.isEmpty) }
        do { _ = try await invalid.request(runtime: .ollama, path: "/api/delete", token: ""); check("arbitrary endpoints refused", false) }
        catch { check("unsupported endpoint rejected before transport", neverCalled.paths.isEmpty) }
        return lines
    }
}
