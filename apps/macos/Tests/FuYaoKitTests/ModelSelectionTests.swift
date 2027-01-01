import XCTest
@testable import FuYaoKit

final class ModelSelectionTests: XCTestCase {
    func testAccountCatalogUsesOnlyPublishedSlugsAndRetainsOrder() throws {
        let d = Data(#"{"models":[{"slug":"z","display_name":"Everyday","visibility":"list"},{"slug":"secret","visibility":"hidden"},{"slug":"internal"},{"slug":"a","visibility":"list"},{"slug":"z","visibility":"list"},{"id":"foo","visibility":"list"}]}"#.utf8)
        let rows = try XCTUnwrap(ModelStore.catalog(in: d, plan: true))
        XCTAssertEqual(rows.map(\.id), ["z", "a"])
        XCTAssertEqual(rows.first?.name, "Everyday")
        XCTAssertNil(ModelStore.catalog(in: Data(#"{"data":[{"id":"wrong"}]}"#.utf8), plan: true))
    }

    func testCompatibleEndpointsFilterUnsafeNamesAndDeduplicate() throws {
        let d = Data(#"{"data":[{"id":"models/b"},{"id":"a"},{"id":"b"},{"id":"line\nbreak"},{"id":""}]}"#.utf8)
        XCTAssertEqual(ModelStore.names(in: d), ["a", "b"])
        let onlyModels = Data(#"{"models":[{"name":"local:4b"},{"name":"local:2b"}]}"#.utf8)
        XCTAssertEqual(ModelStore.names(in: onlyModels), ["local:2b", "local:4b"])
    }

    @MainActor func testExplicitChoiceAndOfflineSurviveReload() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(support: root)
        var p = try XCTUnwrap(store.list.first { $0.id == "openai" })
        p.added = true
        store.put(p)
        XCTAssertEqual(store.activeId, "openai")
        store.use("chatgpt")
        XCTAssertEqual(store.activeId, "openai", "Unconfigured providers cannot take over")
        store.goOffline()
        XCTAssertNil(store.active)
        let loaded = ModelStore(support: root)
        XCTAssertNil(loaded.active)
        XCTAssertEqual(loaded.ready.count, 1)
        loaded.use("openai")
        XCTAssertEqual(loaded.active?.id, "openai")
    }

    @MainActor func testChangingDestinationOrModelDropsTrust() async throws {
        let store = ModelStore(support: nil)
        var p = try XCTUnwrap(store.list.first { $0.id == "openai" })
        p.added = true
        store.put(p)
        store.rememberConsent(p.id, image: false, session: store.session)
        p = try XCTUnwrap(store.active)
        XCTAssertTrue(p.trusted)
        p.model = "gpt-6.3-astra"
        store.put(p)
        XCTAssertFalse(try XCTUnwrap(store.active).trusted)
        p.baseUrl = "https://custom.invalid/v1"
        do { _ = try await store.credential(p); XCTFail("Should never reuse the saved key on a new service") }
        catch { XCTAssertTrue(error is Brain.Refusal) }
    }

    @MainActor func testOldEditorCannotRestoreRevokedGrantsOrReplaceNewOnes() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(support: root)
        var p = try XCTUnwrap(store.list.first { $0.id == "openai" })
        p.added = true
        store.put(p)
        let session = store.session
        store.rememberConsent(p.id, image: true, session: session)
        store.put(p)
        let stale = try XCTUnwrap(store.active)
        XCTAssertTrue(stale.trusted)
        XCTAssertEqual(stale.watches, true)
        var changes = 0
        store.onChange = { changes += 1 }
        store.revoke(p.id)
        store.revoke(p.id)
        XCTAssertEqual(changes, 1)
        XCTAssertNotEqual(store.session, session)
        store.put(stale)
        store.rememberConsent(p.id, image: true, session: session)
        XCTAssertFalse(try XCTUnwrap(store.active).trusted)
        XCTAssertNil(store.active?.watches)
        let reopened = ModelStore(support: root)
        XCTAssertFalse(try XCTUnwrap(reopened.active).trusted)
        XCTAssertNil(reopened.active?.watches)
    }

    @MainActor func testCredentialsEndPriorSessionEvenForTheSameProviderAndModel() async throws {
        for id in ["openai", "chatgpt"] {
            let store = ModelStore(support: nil)
            var p = try XCTUnwrap(store.list.first { $0.id == id })
            p.added = true
            store.put(p)
            let session = store.session
            store.rememberConsent(id, image: true, session: session)
            let sight = Eyesight(error: 4, hits: 5, of: 5)
            store.measured(session, sight)
            let stale = try XCTUnwrap(store.active)
            XCTAssertEqual(stale.sight, sight)
            XCTAssertTrue(stale.trusted)
            XCTAssertTrue(store.prepareCredentialChange(id))
            store.put(stale)
            store.rememberConsent(id, image: true, session: session)
            store.measured(session, sight)
            XCTAssertNotEqual(store.session, session)
            XCTAssertFalse(try XCTUnwrap(store.active).trusted)
            XCTAssertNil(store.active?.watches)
            XCTAssertNil(store.active?.sight)
        }
    }

    @MainActor func testImageGrantRequiresVisionAndCannotFollowSwitches() async throws {
        let store = ModelStore(support: nil)
        var p = try XCTUnwrap(store.list.first { $0.id == "openai" })
        p.added = true
        store.put(p)
        let initial = store.session
        store.rememberConsent(p.id, image: true, session: initial)
        let old = try XCTUnwrap(store.active)
        XCTAssertEqual(old.watches, true)
        p.vision = false
        store.put(p)
        store.rememberConsent(p.id, image: true, session: store.session)
        XCTAssertNil(store.active?.watches)
        XCTAssertTrue(try XCTUnwrap(store.active).trusted)
        store.put(old)
        XCTAssertNil(store.active?.watches)
        store.goOffline()
        store.use(p.id)
        store.rememberConsent(p.id, image: true, session: initial)
        XCTAssertNil(store.active?.watches)
        var second = try XCTUnwrap(store.list.first { $0.id == "anthropic" })
        second.added = true
        store.put(second)
        store.use(second.id)
        let current = store.session
        store.revoke(p.id)
        XCTAssertEqual(store.session, current)
        store.rememberConsent(p.id, image: true, session: current)
        XCTAssertFalse(try XCTUnwrap(store.active).trusted)
        XCTAssertNil(store.active?.watches)
    }

    @MainActor func testOrphanedImageGrantIsDiscardedAndUnwritableSettingsBlockKeyChange() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "models.json")
        let store = ModelStore(support: root)
        var p = try XCTUnwrap(store.list.first { $0.id == "openai" })
        p.added = true
        store.put(p)
        store.rememberConsent(p.id, image: true, session: store.session)
        var content = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var profiles = try XCTUnwrap(content["list"] as? [[String: Any]])
        let index = try XCTUnwrap(profiles.firstIndex { $0["id"] as? String == p.id })
        profiles[index]["trusted"] = false
        content["list"] = profiles
        try JSONSerialization.data(withJSONObject: content).write(to: url)
        let loaded = ModelStore(support: root)
        XCTAssertEqual(loaded.active?.id, p.id)
        XCTAssertNil(loaded.active?.watches)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertFalse(store.prepareCredentialChange(p.id))
        XCTAssertFalse(try XCTUnwrap(store.active).trusted)
        XCTAssertNil(store.active?.watches)
    }

    @MainActor func testBundledModelRejectsNetworkSubstitutionAndNeverReadsAKey() async throws {
        let p = ModelProfile.native
        XCTAssertTrue(p.local)
        try p.validate()
        var changed = p
        changed.baseUrl = "https://example.org"
        XCTAssertThrowsError(try changed.validate())
        var disguised = p
        disguised.id = "custom"
        XCTAssertThrowsError(try disguised.validate())
        let store = ModelStore(support: nil)
        XCTAssertFalse(store.setKey(p.id, "irrelevant"))
        let key = try await store.credential(p)
        XCTAssertEqual(key, "")
        do {
            _ = try await store.response(p, request: ["url": "https://example.invalid"], body: Data([1]), refresh: false) { _ in
                XCTFail("No request should leave the Mac")
            }
            XCTFail("No helper should be available to a new, isolated store")
        } catch LocalIssue.runner {}
        let selected = try XCTUnwrap(ModelProfile.presets.first { $0.id == "openai" })
        do {
            _ = try await store.response(selected, request: ["url": "https://example.invalid/v1/responses"], body: Data([1]), refresh: false) { _ in
                XCTFail("No request should leave the Mac")
            }
            XCTFail("Changed destination accepted")
        } catch is Brain.Refusal {}
    }

    func testCustomLocalAddressIsLoopbackOnly() {
        for url in ["http://127.0.0.1:3121/v1","http://[::1]/v1","http://localhost:11434/v1"] {
            let p = ModelProfile(id: "test", name: "T", dialect: .chat, baseUrl: url, model: "a", vision: false)
            XCTAssertTrue(p.local, url)
            XCTAssertNoThrow(try p.validate(), url)
        }
        for url in ["http://127.0.0.1.external.test/v1","http://localhost@remote.test","https://localhost@remote.test","https://x.test?a=b","https://bad.test#misleading","https://example.com/../v1","https://example.com/\\path","https://localhost:65537/"] {
            let p = ModelProfile(id: "test", name: "T", dialect: .chat, baseUrl: url, model: "a", vision: false)
            XCTAssertThrowsError(try p.validate(), url)
        }
    }
}
