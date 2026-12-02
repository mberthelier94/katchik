import AppKit
import ImageIO
import SwiftUI
import XCTest
@testable import Katchik

extension XCTestCase {
    @MainActor func answerTrashConfirmation(in parent: NSWindow, button title: String, skipNext: Bool = false,
                                             expectedDetail: String) async throws {
        let sheet = try XCTUnwrap(parent.attachedSheet)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(try XCTUnwrap(sheet.contentView))
        let buttons = views.compactMap { $0 as? NSButton }
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains { $0.contains(expectedDetail) }, "\(labels)")
        let checkbox = try XCTUnwrap(buttons.first { $0.title == "Ne plus demander" })
        XCTAssertEqual(checkbox.state, .off)
        if skipNext { checkbox.state = .on }
        let action = try XCTUnwrap(buttons.first { $0.title == title })
        let closed = expectation(forNotification: NSWindow.didEndSheetNotification, object: parent)
        action.performClick(nil)
        await fulfillment(of: [closed], timeout: 3)
    }
}

final class HistoryTests: XCTestCase {
    private func image(_ width: Int = 960) throws -> CGImage {
        let ctx = try imageContext(width: width, height: 480, colorSpace: nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 480))
        return try XCTUnwrap(ctx.makeImage())
    }

    @MainActor func testBothCaptureModesAndReopeningWithoutDuplicates() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureHistory(directory: folder)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var presented: Editor?
        let delegate = AppDelegate(pasteboard: board, history: store, downloads: { folder },
                                   present: { presented = $0 as? Editor })
        let original = try image()
        let count = NSApp.windows.filter { $0.windowController is Editor }.count
        await delegate.acceptCapture(original, action: .copy)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(NSApp.windows.filter { $0.windowController is Editor }.count, count)
        XCTAssertNil(presented)
        let quick = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(try ImageOutput.encoded(store.document(for: quick).original), board.data(forType: .png))
        let changes = board.changeCount
        await delegate.acceptCapture(original, action: .annotate)
        XCTAssertEqual(board.changeCount, changes)
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertNotEqual(store.entries[0].id, quick.id)
        XCTAssertEqual(store.entries[1].id, quick.id)
        let key = store.entries[0].id
        let editor = try XCTUnwrap(presented)
        XCTAssertEqual(editor.historyID, key)
        let green = CGColor(srgbRed: 0, green: 0.6, blue: 0, alpha: 1)
        editor.canvas.document.append(.outline(.oval, CGRect(x: 20, y: 30, width: 400, height: 200), green, 14))
        editor.canvas.document.append(.text("Étape 2", .init(x: 80, y: 160), green, 30))
        editor.undo(nil)
        let annotated = try ImageOutput.encoded(editor.canvas.document.rendered())
        editor.copy(nil)
        editor.saveCapture(nil)
        XCTAssertEqual(store.entries.count, 2)
        editor.close()

        let reopened = CaptureHistory(directory: folder)
        try reopened.load()
        XCTAssertEqual(reopened.entries.map(\.id), [key, quick.id])
        let doc = try reopened.document(for: reopened.entries[0])
        XCTAssertEqual(doc.annotations.count, 1)
        XCTAssertEqual(doc.redoStack.count, 1)
        XCTAssertEqual(try ImageOutput.encoded(doc.rendered()), annotated)
        doc.redo()
        XCTAssertEqual(doc.annotations.count, 2)
        delegate.openRecord(store.entries[0])
        let browsingEditor = try XCTUnwrap(presented)
        delegate.openRecord(store.entries[0])
        XCTAssertIdentical(presented, browsingEditor)
        XCTAssertEqual(browsingEditor.historyID, key)
        let window = try XCTUnwrap(browsingEditor.window)
        let tray = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? NSHostingView<RecentCaptures> }.first)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(tray.frame.minY, 0, accuracy: 1)
        XCTAssertEqual(tray.frame.height, RecentCaptures.height, accuracy: 1)
        XCTAssertEqual(tray.rootView.current.id, key)
        tray.rootView.open(quick)
        XCTAssertIdentical(window, browsingEditor.window)
        XCTAssertEqual(tray.rootView.current.id, quick.id)
        XCTAssertTrue(browsingEditor.canvas.document.annotations.isEmpty)
        let extra = Annotation.text("Sur la copie rapide", CGPoint(x: 55, y: 145), green, 20)
        browsingEditor.canvas.document.append(extra)
        tray.rootView.open(store.entries[0])
        XCTAssertEqual(tray.rootView.current.id, key)
        XCTAssertEqual(try ImageOutput.encoded(browsingEditor.canvas.document.rendered()), annotated)
        XCTAssertTrue(browsingEditor.canvas.document.canRedo)
        tray.rootView.open(quick)
        XCTAssertEqual(browsingEditor.canvas.document.annotations.count, 1)
        XCTAssertIdentical(browsingEditor.window, window)
        XCTAssertIdentical(presented, browsingEditor)
        XCTAssertEqual(browsingEditor.historyID, quick.id)
        XCTAssertFalse(window.isVisible)
        browsingEditor.close()
    }

    @MainActor func testRecentActionsPinAndTrashWithoutOpeningTheWrongCapture() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let trash = root.appendingPathComponent("Corbeille")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = root.appendingPathComponent("Captures")
        let history = CaptureHistory(directory: folder, defaults: defaults, trashItem: { url in
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        })
        let document = ImageDocument(try image(12))
        let exported = try ImageOutput.save(document.original, into: root)
        let exportedBytes = try Data(contentsOf: exported)
        let records = (1...3).map { CaptureRecord(image: document.original, date: Date(timeIntervalSince1970: Double($0))) }
        for record in records { try await history.archive(record, document: document) }
        var shown: NSWindowController?
        let app = AppDelegate(defaults: defaults, history: history, present: { shown = $0 })
        app.openRecord(records[1])
        let editor = try XCTUnwrap(shown as? Editor)
        let window = try XCTUnwrap(editor.window)
        let strip = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? NSHostingView<RecentCaptures> }.first)
        strip.rootView.togglePin(records[2])
        XCTAssertEqual(history.entries.filter(\.isPinned).map(\.id), [records[2].id])
        XCTAssertEqual(editor.historyID, records[1].id)
        strip.rootView.togglePin(records[2])
        XCTAssertTrue(history.entries.filter(\.isPinned).isEmpty)
        XCTAssertTrue(history.confirmsManualDeletion)
        strip.rootView.remove(records[2])
        XCTAssertEqual(history.entries.count, 3)
        try await answerTrashConfirmation(in: window, button: "Annuler", skipNext: true, expectedDetail: "original archivé")
        XCTAssertEqual(history.entries.count, 3)
        XCTAssertTrue(history.confirmsManualDeletion)
        strip.rootView.remove(records[2])
        try await answerTrashConfirmation(in: window, button: "Placer dans la corbeille", skipNext: true, expectedDetail: "original archivé")
        XCTAssertFalse(history.confirmsManualDeletion)
        XCTAssertFalse(CaptureHistory(directory: folder, defaults: defaults).confirmsManualDeletion)
        XCTAssertEqual(editor.historyID, records[1].id)
        strip.rootView.remove(records[1])
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(editor.historyID, records[0].id)
        XCTAssertIdentical(editor.window, window)
        strip.rootView.showHome()
        let home = try XCTUnwrap(shown as? Launcher)
        strip.rootView.showAll()
        let gallery = try XCTUnwrap(shown as? HistoryWindow)
        let grid = try XCTUnwrap(gallery.window?.contentView as? NSHostingView<HistoryGallery>)
        grid.rootView.showHome()
        XCTAssertIdentical(shown, home)
        history.confirmsManualDeletion = true
        strip.rootView.remove(records[0])
        try await answerTrashConfirmation(in: window, button: "Placer dans la corbeille", expectedDetail: "original archivé")
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: trash.path)), Set(records.map(\.id)))
        XCTAssertEqual(try Data(contentsOf: exported), exportedBytes)
        XCTAssertTrue(CaptureHistory(directory: folder, defaults: defaults).confirmsManualDeletion)
    }

    @MainActor func testMenuAndGalleryOpenTheSameSettingsWindow() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = CaptureHistory(directory: folder, defaults: defaults)
        var shown: NSWindowController?
        let app = AppDelegate(defaults: defaults, history: history, present: { shown = $0 })
        let items = app.makeStatusMenu().items.filter { $0.title.hasPrefix("Réglages") }
        XCTAssertEqual(items.map(\.title), ["Réglages…"])
        let main = try XCTUnwrap(app.makeMainMenu().items.first?.submenu)
        let shortcut = try XCTUnwrap(main.items.first { $0.keyEquivalent == "," })
        XCTAssertEqual(shortcut.action, items.first?.action)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(shortcut.action), to: shortcut.target, from: shortcut))
        let settings = try XCTUnwrap(shown as? SettingsWindow)
        let host = try XCTUnwrap(settings.window?.contentView as? NSHostingView<KatchikSettingsView>)
        XCTAssertEqual(host.rootView.destination, .top)
        XCTAssertIdentical(host.rootView.history, history)
        XCTAssertEqual(host.rootView.movie != nil, CaptureAction.available.contains(.video))
        app.showHistory()
        let gallery = try XCTUnwrap(shown as? HistoryWindow)
        let grid = try XCTUnwrap(gallery.window?.contentView as? NSHostingView<HistoryGallery>)
        grid.rootView.showSettings()
        XCTAssertIdentical(shown, settings)
        XCTAssertEqual(host.rootView.destination, .history)
        app.showSettings()
        XCTAssertIdentical(shown, settings)
        XCTAssertEqual(host.rootView.destination, .top)
        settings.updateMoviePhase(.recording)
        XCTAssertTrue(host.rootView.movieBusy)
        settings.updateMoviePhase(.idle)
        XCTAssertFalse(host.rootView.movieBusy)
        settings.close()
        app.showSettings()
        XCTAssertFalse(shown === settings)
        shown?.close()
        gallery.close()
    }

    @MainActor func testRecentTrayIncludesCurrentCaptureDuringWritingAndWhenOlderThanTwelve() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureHistory(directory: folder)
        let document = ImageDocument(try image(12))
        let png = try ImageOutput.encoded(document.original)
        let captures = (0..<14).map {
            CaptureRecord(image: document.original, date: Date(timeIntervalSince1970: Double($0)), id: "capture-\($0)")
        }
        for record in captures { try await store.archive(record, document: document, png: png) }
        let latest = Array(captures.reversed())
        XCTAssertEqual(store.recent(including: latest[3]).map(\.id), latest.prefix(12).map(\.id))
        XCTAssertEqual(store.recent(including: captures[0]).map(\.id), latest.prefix(11).map(\.id) + [captures[0].id])
        try store.saveEdits(document, for: captures[0])
        let active = try XCTUnwrap(store.recent(including: captures[0]).last)
        XCTAssertNotEqual(active.revision, captures[0].revision)
        XCTAssertEqual(active.revision, store.entries.last?.revision)
        let pending = CaptureRecord(image: document.original)
        XCTAssertEqual(store.recent(including: pending).map(\.id), [pending.id] + latest.prefix(11).map(\.id))
        try await store.archive(pending, document: document, png: png)
        XCTAssertEqual(store.recent(including: pending).map(\.id), [pending.id] + latest.prefix(11).map(\.id))
    }

    @MainActor func testThumbnailChangesAfterEditsUndoAndRelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureHistory(directory: folder)
        let doc = ImageDocument(try image())
        let record = CaptureRecord(image: doc.original)
        try await store.archive(record, document: doc)
        let before = try await store.thumbnail(for: store.entries[0])
        XCTAssertEqual(before.width, 360)
        doc.append(.outline(.rectangle, CGRect(x: 60, y: 40, width: 600, height: 330),
                            CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), 32))
        try store.saveEdits(doc, for: record)
        let marked = try await store.thumbnail(for: store.entries[0])
        XCTAssertNotEqual(try ImageOutput.encoded(before), try ImageOutput.encoded(marked))
        let reload = CaptureHistory(directory: folder)
        try reload.load()
        let retained = try await reload.thumbnail(for: reload.entries[0])
        XCTAssertEqual(try ImageOutput.encoded(marked), try ImageOutput.encoded(retained))
        doc.undo()
        try store.saveEdits(doc, for: record)
        let afterUndo = try await store.thumbnail(for: store.entries[0])
        XCTAssertEqual(try ImageOutput.encoded(before), try ImageOutput.encoded(afterUndo))
    }

    @MainActor func testImportDeduplicatesAndIgnoresIncompleteRecords() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Captures")
        let store = CaptureHistory(directory: root)
        try store.load()
        let url = folder.appendingPathComponent("ancienne.png")
        let png = try ImageOutput.encoded(image(640))
        try png.write(to: url)
        async let first = store.importPNG(at: url)
        async let second = store.importPNG(at: url)
        let pair = try await (first, second)
        XCTAssertEqual(pair.0.id, pair.1.id)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(try Data(contentsOf: url), png)
        let broken = folder.appendingPathComponent("invalide.png")
        try Data("invalide".utf8).write(to: broken)
        do { _ = try await store.importPNG(at: broken); XCTFail("Un PNG invalide a été accepté.") }
        catch {}
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".partiel"), withIntermediateDirectories: false)
        let reload = CaptureHistory(directory: root)
        try reload.load()
        XCTAssertNil(reload.loadNotice)
        XCTAssertEqual(reload.entries.count, 1)
        XCTAssertEqual(try reload.document(for: reload.entries[0]).original.width, 640)
    }

    @MainActor func testGalleryOpensLatestCaptureAndKeepsPinnedOlderPhotoAcrossLaunches() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureHistory(directory: folder)
        let doc = ImageDocument(try image(12))
        let older = CaptureRecord(image: doc.original, date: Date(timeIntervalSince1970: 1))
        let latest = CaptureRecord(image: doc.original)
        try await store.archive(older, document: doc)
        try await store.archive(latest, document: doc)
        let originalURL = folder.appendingPathComponent(older.id).appendingPathComponent("original.png")
        XCTAssertEqual(try store.fileURL(for: older), originalURL)
        let originalData = try Data(contentsOf: originalURL)

        var shown: HistoryWindow?
        let delegate = AppDelegate(history: store, present: { shown = $0 as? HistoryWindow })
        delegate.showHistory()
        let gallery = try XCTUnwrap(shown)
        let host = try XCTUnwrap(gallery.window?.contentView as? NSHostingView<HistoryGallery>)
        host.rootView.togglePin(older)
        XCTAssertEqual(store.entries.filter(\.isPinned).map(\.id), [older.id])
        XCTAssertEqual(store.entries.first?.id, latest.id)
        XCTAssertEqual(store.recent(including: latest).map(\.id), [latest.id, older.id])

        delegate.presentHistory(focusingLatest: true)
        XCTAssertIdentical(shown, gallery)
        XCTAssertEqual(host.rootView.focusedCaptureID, latest.id)
        let request = host.rootView.scrollRequest
        delegate.presentHistory(focusingLatest: true)
        XCTAssertNotEqual(host.rootView.scrollRequest, request)
        let menu = delegate.makeStatusMenu()
        XCTAssertEqual(menu.items.prefix(2).map(\.title), ["Accueil", "Historique des captures…"])
        let items = menu.items.map(ObjectIdentifier.init)
        delegate.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.map(ObjectIdentifier.init), items)
        XCTAssertFalse(menu.items.contains { $0.title.contains("dernière vidéo") })
        delegate.showHistory()
        XCTAssertNil(host.rootView.focusedCaptureID)

        let reloaded = CaptureHistory(directory: folder)
        try reloaded.load()
        XCTAssertEqual(reloaded.entries.filter(\.isPinned).map(\.id), [older.id])
        XCTAssertEqual(try Data(contentsOf: originalURL), originalData)
        try reloaded.togglePin(for: older)
        let nextLaunch = CaptureHistory(directory: folder)
        try nextLaunch.load()
        XCTAssertEqual(nextLaunch.entries, [latest, older])
    }

    @MainActor func testDefaultHistoryTrimsOldestAt201AndUnlimitedPersists() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        let trash = folder.appendingPathComponent("Corbeille")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("Captures")
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func makeStore(_ defaults: UserDefaults) -> CaptureHistory {
            CaptureHistory(directory: path, defaults: defaults, trashItem: { url in
                let destination = trash.appendingPathComponent(url.lastPathComponent)
                try fm.moveItem(at: url, to: destination)
                return destination
            })
        }
        let store = makeStore(defaults)
        XCTAssertEqual(store.maximum, 200)
        let document = ImageDocument(try image(8))
        let png = try ImageOutput.encoded(document.original)
        func photo(_ index: Int) -> CaptureRecord {
            CaptureRecord(image: document.original, date: Date(timeIntervalSince1970: Double(index)), id: "capture-\(index)")
        }
        for index in 0..<200 { try await store.archive(photo(index), document: document, png: png) }
        try store.togglePin(for: photo(0))
        XCTAssertEqual(store.entries.count, 200)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)

        try await store.archive(photo(200), document: document, png: png)
        XCTAssertEqual(store.entries.map(\.id), (1...200).reversed().map { photo($0).id })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path), [photo(0).id])
        let reloaded = makeStore(defaults)
        try reloaded.load()
        XCTAssertEqual(reloaded.entries.count, 200)
        let unlimited = try reloaded.planLimit(nil)
        XCTAssertTrue(unlimited.removals.isEmpty)
        XCTAssertTrue(try reloaded.applyLimit(unlimited))

        let nextLaunch = makeStore(try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertNil(nextLaunch.maximum)
        try await nextLaunch.archive(photo(201), document: document, png: png)
        XCTAssertEqual(nextLaunch.entries.count, 201)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path), [photo(0).id])
    }

    @MainActor func testInterruptedCleanupUpdatesHistoryAndKeepsPreviousLimitUntilRetry() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        let trash = folder.appendingPathComponent("Corbeille")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("Captures")
        let suite = "KatchikTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var fail = true
        let store = CaptureHistory(directory: path, defaults: defaults, trashItem: { url in
            if fail, url.lastPathComponent == "capture-1" { throw CocoaError(.fileWriteNoPermission) }
            let destination = trash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        })
        let document = ImageDocument(try image(8))
        for index in 0..<4 {
            let record = CaptureRecord(image: document.original, date: Date(timeIntervalSince1970: Double(index)), id: "capture-\(index)")
            try await store.archive(record, document: document)
        }
        XCTAssertThrowsError(try store.planLimit(0))
        let plan = try store.planLimit(1)
        XCTAssertThrowsError(try store.applyLimit(plan))
        XCTAssertEqual(store.maximum, 200)
        XCTAssertEqual(store.entries.map(\.id), ["capture-3", "capture-2", "capture-1"])
        let reloaded = CaptureHistory(directory: path, defaults: defaults)
        try reloaded.load()
        XCTAssertEqual(reloaded.maximum, 200)
        XCTAssertEqual(reloaded.entries, store.entries)

        fail = false
        XCTAssertTrue(try store.applyLimit(store.planLimit(1)))
        XCTAssertEqual(store.maximum, 1)
        XCTAssertEqual(store.entries.map(\.id), ["capture-3"])
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: trash.path)), ["capture-0", "capture-1", "capture-2"])
    }
}

extension HistoryTests {
    @MainActor func testSearchTitlesLegacyAnnotationsAndMediaFilterAcrossLaunches() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureHistory(directory: root)
        let doc = ImageDocument(try image())
        let record = CaptureRecord(image: doc.original)
        try await store.archive(record, document: doc)
        try store.setTitle("  Dossier Alpha  ", for: record)
        let legacy = """
        {"annotations":[{"text":{"_0":"Vérifier le statut","_1":[80,140],"_2":{"red":1,"green":0,"blue":0,"alpha":1},"_3":22}}]}
        """
        try Data(legacy.utf8).write(to: root.appendingPathComponent(record.id).appendingPathComponent("edits.json"))
        let relaunched = CaptureHistory(directory: root)
        try relaunched.load()
        let movie = CaptureRecord(movie: MovieReference(url: root.appendingPathComponent("Atelier.mp4"), duration: 1),
                                  width: 100, height: 100, date: Date())
        let entries = [movie] + relaunched.entries
        XCTAssertEqual(entries[1].title, "Dossier Alpha")
        XCTAssertEqual(HistoryMediaFilter.all.results(in: entries, matching: "alpha VERIFIER statut").map(\.id), [record.id])
        XCTAssertEqual(HistoryMediaFilter.videos.results(in: entries, matching: "atelier").map(\.id), [movie.id])
        XCTAssertTrue(HistoryMediaFilter.photos.results(in: entries, matching: "atelier").isEmpty)
        XCTAssertEqual(HistoryMediaFilter.all.results(in: entries, matching: "").count, 2)
        let edited = try relaunched.document(for: record)
        edited.remove(at: 0)
        try relaunched.saveEdits(edited, for: record)
        XCTAssertTrue(HistoryMediaFilter.all.results(in: relaunched.entries, matching: "statut").isEmpty)
        try relaunched.setTitle("", for: record)
        XCTAssertNil(relaunched.entries[0].title)
        var shown: HistoryWindow?
        let app = AppDelegate(history: relaunched, present: { shown = $0 as? HistoryWindow })
        let cmd = try XCTUnwrap(app.makeMainMenu().items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "f" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(cmd.action), to: cmd.target, from: cmd))
        defer { shown?.close() }
        let host = try XCTUnwrap(shown?.window?.contentView as? NSHostingView<HistoryGallery>)
        XCTAssertNotNil(host.rootView.searchRequest)
    }
}
