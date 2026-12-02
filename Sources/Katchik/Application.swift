import AppKit
import ScreenCaptureKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let shortcuts: GlobalShortcuts
    private let defaults: UserDefaults
    private lazy var moviePreferences = MoviePreferences(defaults: defaults)
    private var movieSession: PausableMovieSession?
    private var movieTask: Task<Void, Never>?
    private var movieDisplay: CaptureDisplay?
    private var elapsedTimer: Timer?
    private var movieStartTime: TimeInterval = 0
    private var recordedTime: TimeInterval = 0
    private var moviePhase = MoviePhase.idle {
        didSet {
            guard moviePhase != oldValue else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if oldValue == .recording { recordedTime += now - movieStartTime }
            if moviePhase == .recording { movieStartTime = now }
            if moviePhase == .idle { recordedTime = 0 }
            updateMovieIndicator()
        }
    }
    private let pasteboard: NSPasteboard
    private let downloads: () throws -> URL
    private let history: CaptureHistory
    private let present: @MainActor (NSWindowController) -> Void
    private var gallery: HistoryWindow?
    private var settingsWindow: SettingsWindow?
    private var editor: CaptureEditorWindow?
    private var exportingMovies: Set<String> = []
    private var pendingArchives = 0
    private var waitingToQuit = false
    private let selector = RegionSelector()
    private lazy var launcher = Launcher(shortcuts: shortcuts)
    private var statusItem: NSStatusItem?
    private var capturing = false
    private var selectionDisplays: [CaptureDisplay] = []

    init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general, history: CaptureHistory? = nil,
         downloads: @escaping () throws -> URL = ImageOutput.downloadsDirectory,
         present: (@MainActor (NSWindowController) -> Void)? = nil) {
        self.defaults = defaults
        shortcuts = GlobalShortcuts(defaults: defaults)
        self.pasteboard = pasteboard
        self.downloads = downloads
        self.history = history ?? CaptureHistory(defaults: defaults)
        self.present = present ?? Self.bringToFront
        super.init()
        self.history.onTrim = { [weak self] removed in
            guard let editor = self?.editor, let id = editor.historyID, removed.contains(id) else { return }
            editor.close()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = makeMainMenu()
        shortcuts.onPress = { [weak self] action in
            guard let self else { return }
            if self.launcher.recording != nil { self.launcher.receive(self.shortcuts.shortcut(for: action)) }
            else { self.capture(action) }
        }
        shortcuts.start()
        launcher.onCapture = { [weak self] action in self?.capture(action) }
        launcher.onHistory = { [weak self] in self?.showHistory() }
        launcher.onSettings = { [weak self] in self?.showSettings() }
        launcher.onScreenAccess = { [weak self] in
            guard let self else { return }
            if !CGPreflightScreenCaptureAccess(), CGRequestScreenCaptureAccess() {
                self.launcher.showScreenAccess(true)
            } else {
                self.openScreenSettings()
            }
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        item.menu = makeStatusMenu()
        updateMovieIndicator()
        showLauncher()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLauncher()
        return false
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        let displays = CaptureDisplay.current
        if selector.isSelecting && displays != selectionDisplays { selector.cancel() }
        if let movieDisplay, !displays.contains(movieDisplay) { stopMovie() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if launcher.isWindowLoaded, launcher.window?.isVisible == true {
            launcher.showScreenAccess(CGPreflightScreenCaptureAccess())
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if selector.isSelecting { selector.cancel() }
        elapsedTimer?.invalidate()
        shortcuts.stop()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editor?.finishEditing()
        (editor as? MovieEditor)?.playback.player.pause()
        if selector.isSelecting { selector.cancel() }
        guard pendingArchives > 0 || movieTask != nil else { return .terminateNow }
        waitingToQuit = true
        stopMovie()
        return .terminateLater
    }

    private func archiveFinished() {
        pendingArchives -= 1
        finishQuittingIfReady()
    }

    private func finishQuittingIfReady() {
        if waitingToQuit, pendingArchives == 0, movieTask == nil { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(withTitle: "Accueil", action: #selector(showLauncher), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Historique des captures…", action: #selector(showLatestInHistory), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for action in CaptureAction.available {
            let item = menu.addItem(withTitle: action.title, action: #selector(menuCapture(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(action.rawValue)
            if action == .video {
                menu.addItem(withTitle: "Mettre la vidéo en pause", action: #selector(toggleMoviePause), keyEquivalent: "").target = self
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Revenir à l’éditeur", action: #selector(showLastEditor), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Réglages…", action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quitter Katchik", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            switch item.action {
            case #selector(menuCapture(_:)):
                guard let action = CaptureAction(rawValue: UInt32(item.tag)) else { continue }
                let suffix = shortcuts.isActive(action) ? "    \(shortcuts.shortcut(for: action).display)" : ""
                item.title = (action == .video ? moviePhase.title : action.title) + suffix
                item.isEnabled = action == .video ? moviePhase != .saving : !capturing
            case #selector(toggleMoviePause):
                item.isHidden = ![.recording, .pausing, .paused].contains(moviePhase)
                item.isEnabled = moviePhase == .recording || moviePhase == .paused
                item.title = moviePhase == .paused ? "Reprendre la vidéo" :
                    (moviePhase == .pausing ? "Mise en pause…" : "Mettre la vidéo en pause")
            case #selector(showLastEditor): item.isHidden = editor == nil
            case #selector(showSettings): item.isEnabled = !capturing && !waitingToQuit
            default: break
            }
        }
    }

    private func updateMovieIndicator() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        launcher.showMoviePhase(moviePhase)
        settingsWindow?.updateMoviePhase(moviePhase)
        guard let statusItem, let button = statusItem.button else { return }
        let filming = moviePhase != .idle
        let paused = moviePhase == .paused || moviePhase == .pausing
        let symbol = paused ? "pause.circle.fill" : (filming ? "record.circle.fill" : "camera")
        let description = paused ? "Vidéo en pause" : (filming ? moviePhase.title : "Katchik")
        if let menu = statusItem.menu { menuNeedsUpdate(menu) }
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
        icon?.isTemplate = true
        button.image = icon
        button.contentTintColor = paused ? .systemOrange : (filming ? .systemRed : nil)
        button.imagePosition = filming ? .imageLeading : .imageOnly
        button.toolTip = description
        button.setAccessibilityLabel(filming ? "Katchik · " + description : "Katchik")
        statusItem.length = filming ? NSStatusItem.variableLength : NSStatusItem.squareLength
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        button.title = paused ? " " + movieTime(recordedTime) : (filming ? " …" : "")
        if moviePhase == .recording {
            updateElapsedTime()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.updateElapsedTime() }
            }
            RunLoop.main.add(timer, forMode: .common)
            elapsedTimer = timer
        }
    }

    private func updateElapsedTime() {
        guard moviePhase == .recording else { return }
        statusItem?.button?.title = " " + movieTime(recordedTime + ProcessInfo.processInfo.systemUptime - movieStartTime)
    }

    @objc private func toggleMoviePause() {
        switch moviePhase {
        case .recording: movieSession?.pause()
        case .paused: movieSession?.resume()
        default: break
        }
    }

    private func stopMovie() {
        switch moviePhase {
        case .selecting: selector.cancel()
        case .starting, .recording, .pausing, .paused:
            moviePhase = .saving
            if let movieSession { movieSession.stop() } else { movieTask?.cancel() }
        case .idle, .saving: break
        }
    }

    @objc private func menuCapture(_ sender: NSMenuItem) {
        guard let action = CaptureAction(rawValue: UInt32(sender.tag)) else { return }
        DispatchQueue.main.async { self.capture(action) }
    }

    @objc private func showLauncher() {
        (NSApp.keyWindow?.windowController as? CaptureEditorWindow)?.finishEditing()
        (editor as? MovieEditor)?.playback.player.pause()
        launcher.refresh()
        launcher.showScreenAccess(CGPreflightScreenCaptureAccess())
        present(launcher)
    }

    @objc private func showLastEditor() {
        if let editor { present(editor) }
    }

    private static func bringToFront(_ controller: NSWindowController) {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.deminiaturize(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private func capture(_ action: CaptureAction) {
        if action == .video, moviePhase != .idle { stopMovie(); return }
        guard !capturing, !waitingToQuit, CaptureAction.available.contains(action) else { return }
        statusItem?.menu?.cancelTracking()
        capturing = true
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            capturing = false
            showLauncher()
            return
        }
        let options = action == .video ? moviePreferences.value : nil
        if options != nil { moviePhase = .selecting }
        let displays = CaptureDisplay.current
        selectionDisplays = displays
        let wasActive = NSApp.isActive
        let originApp = NSWorkspace.shared.frontmostApplication
        let keyWindow = NSApp.keyWindow
        let windows = NSApp.orderedWindows.filter { window in
            window.isVisible && !window.isMiniaturized && window.isOnActiveSpace &&
                (window === launcher.window || window === gallery?.window ||
                 window === editor?.window || window === settingsWindow?.window || window is NSColorPanel)
        }
        (editor as? MovieEditor)?.playback.player.pause()
        for window in windows { window.orderOut(nil) }

        var restored = false
        func restore(returnFocus: Bool = true, showWindows: Bool = true) {
            guard !restored else { return }
            restored = true
            if showWindows {
                for window in windows.reversed() {
                    if wasActive { window.orderFront(nil) } else { window.orderBack(nil) }
                }
                if wasActive, let keyWindow, windows.contains(keyWindow) { keyWindow.makeKey() }
            } else if wasActive, NSApp.isActive {
                NSApp.hide(nil)
            }
            if returnFocus, !wasActive, NSApp.isActive { originApp?.activate() }
            selectionDisplays = []
            capturing = false
        }

        selector.begin(on: displays, videoResolution: options?.resolution) { rect in
            guard let rect else {
                if options != nil { self.moviePhase = .idle }
                restore()
                return
            }
            if let options, #available(macOS 15, *) {
                self.beginMovie(rect: rect, displays: displays, settings: options) { hideTools in
                    restore(showWindows: !hideTools)
                }
                return
            }
            Task { @MainActor in
                do {
                    let image = try await ScreenGrab.image(in: rect, displays: displays)
                    restore(returnFocus: action == .copy)
                    await self.acceptCapture(image, action: action)
                } catch {
                    restore()
                    if let captureError = error as? SCStreamError, captureError.code == .userDeclined {
                        self.explainPermission()
                    } else {
                        let alert = NSAlert(error: error)
                        NSApp.activate(ignoringOtherApps: true)
                        alert.runModal()
                    }
                }
            }
        }
    }

    @available(macOS 15, *)
    private func beginMovie(rect: CGRect, displays: [CaptureDisplay], settings: MovieSettings,
                            restore: @escaping (Bool) -> Void) {
        moviePhase = .starting
        let date = Date()
        movieTask = Task { [self] in
            defer {
                movieDisplay = nil
                movieTask = nil
                moviePhase = .idle
                finishQuittingIfReady()
            }
            do {
                let region = try MovieRegion(rect: rect, displays: displays, resolution: settings.resolution)
                movieDisplay = region.display
                try Task.checkCancellation()
                try await MoviePreferences.prepareMicrophone(settings.microphone)
                try Task.checkCancellation()
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                guard CaptureDisplay.current.contains(region.display),
                      let display = content.displays.first(where: { $0.displayID == region.display.id }) else { throw MovieError.display }
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let destination = try MovieDestination(in: downloads(), container: settings.container, date: date)
                let url = try await recordMovie(into: destination, makeSegment: { file, started in
                    try NativeMovieSegment(filter: filter, configuration: region.configuration(for: settings),
                                           settings: settings, file: file, onStart: started)
                }, didStart: { restore(true) })
                restore(true)
                moviePhase = .saving
                do { try await acceptMovie(at: url, date: date) }
                catch { if !waitingToQuit { report(error, title: "La vidéo enregistrée dans Téléchargements ne peut pas être ouverte.") } }
            } catch {
                restore(false)
                guard !Task.isCancelled, !(error is CancellationError), !waitingToQuit else { return }
                if let captureError = error as? SCStreamError, captureError.code == .userDeclined { explainPermission() }
                else { report(error, title: "L’enregistrement vidéo a échoué.") }
            }
        }
    }

    func recordMovie(into destination: MovieDestination, makeSegment: @escaping PausableMovieSession.MakeSegment,
                     didStart: @escaping () -> Void) async throws -> URL {
        let session = PausableMovieSession(destination: destination, makeSegment: makeSegment) { [weak self] phase in
            if phase == .recording { didStart() }
            self?.moviePhase = phase
        }
        movieSession = session
        defer { movieSession = nil }
        return try await session.record()
    }

    func acceptCapture(_ image: CGImage, action: CaptureAction) async {
        guard action != .video else { return }
        pendingArchives += 1
        defer { archiveFinished() }
        let record = CaptureRecord(image: image)
        let document = ImageDocument(image)
        var png: Data?
        var copyError: Error?
        if action == .annotate {
            edit(document, record: record)
        } else {
            do { png = try ImageOutput.copy(image, to: pasteboard) }
            catch { copyError = error }
        }
        do { try await history.archive(record, document: document, png: png) }
        catch { report(error, title: "L’historique n’a pas pu conserver cette capture.") }
        if let copyError { report(copyError, title: "La copie de l’image a échoué.") }
    }

    @discardableResult func acceptMovie(at url: URL, date: Date, replacing originalID: String? = nil) async throws -> CaptureRecord {
        pendingArchives += 1
        defer { archiveFinished() }
        let record = try await CaptureRecord.readMovie(at: url, date: date)
        if !waitingToQuit, originalID == nil || editor?.historyID == originalID, let movie = record.movie {
            editMovie(at: url, record: record, reference: movie)
        }
        do { try await history.archiveMovie(record, at: url) }
        catch {
            if !waitingToQuit { report(error, title: "Vidéo enregistrée dans Téléchargements. Ajout à l’historique impossible.") }
        }
        return record
    }

    private func recent(_ record: CaptureRecord, original: CGImage? = nil) -> RecentCaptures {
        RecentCaptures(history: history, current: record, original: original,
                       open: { [weak self] in self?.openRecord($0) },
                       togglePin: { [weak self] in self?.togglePin($0) },
                       remove: { [weak self] in self?.requestRemoval($0, fromRecent: true) },
                       showHome: { [weak self] in self?.showLauncher() },
                       showAll: { [weak self] in self?.showHistory() })
    }

    private func showEditor(_ controller: CaptureEditorWindow) {
        editor = controller
        controller.onClose = { [weak self, weak controller] in
            if self?.editor === controller { self?.editor = nil }
        }
        launcher.window?.orderOut(nil)
        present(controller)
    }

    private func edit(_ document: ImageDocument, record: CaptureRecord) {
        let tray = recent(record, original: document.original)
        let photo: Editor
        if let existing = editor as? Editor {
            existing.display(document, recent: tray)
            photo = existing
        } else {
            photo = Editor(document: document, recent: tray, pasteboard: pasteboard, downloads: downloads,
                           reusing: editor?.takeWindow())
        }
        photo.onDocumentChange = { [weak history] document in try history?.saveEdits(document, for: record) }
        showEditor(photo)
    }

    private func editMovie(at url: URL, record: CaptureRecord, reference: MovieReference) {
        let viewer = MovieEditor(url: url, record: record, reference: reference, recent: recent(record), pasteboard: pasteboard,
                                 reusing: editor?.takeWindow()) { [weak self] cut in
            guard let self else { throw CancellationError() }
            try await self.saveMovieCopy(at: reference.fileURL(), recordID: record.id, cut: cut)
        }
        showEditor(viewer)
    }

    private func saveMovieCopy(at source: URL, recordID: String, cut: MovieCut) async throws {
        guard exportingMovies.insert(recordID).inserted else { throw MovieCutError.busy }
        pendingArchives += 1
        defer {
            exportingMovies.remove(recordID)
            archiveFinished()
        }
        let url = try await MovieCutExporter.export(source: source, cut: cut, into: downloads())
        // Once the file exists in Downloads, finish adding it to history even if Cancel arrives here.
        _ = try await Task { try await self.acceptMovie(at: url, date: Date(), replacing: recordID) }.value
    }

    @objc func searchHistory() {
        presentHistory(focusingLatest: false)
        gallery?.focusSearch()
    }

    @objc func showHistory() { presentHistory(focusingLatest: false) }
    @objc private func showLatestInHistory() { presentHistory(focusingLatest: true) }

    func presentHistory(focusingLatest: Bool) {
        (NSApp.keyWindow?.windowController as? CaptureEditorWindow)?.finishEditing()
        do { try history.load() }
        catch { report(error, title: "L’historique ne peut pas être ouvert."); return }
        if gallery == nil {
            let view = HistoryGallery(history: history, open: { [weak self] in self?.openRecord($0) },
                                      copy: { [weak self] in self?.copyRecord($0) },
                                      reveal: { [weak self] in self?.revealRecord($0) },
                                      togglePin: { [weak self] in self?.togglePin($0) },
                                      remove: { [weak self] in self?.requestRemoval($0) },
                                      importImages: { [weak self] in self?.chooseImages() },
                                      showHome: { [weak self] in self?.showLauncher() },
                                      showSettings: { [weak self] in self?.presentSettings(.history) })
            gallery = HistoryWindow(gallery: view)
        }
        if let gallery {
            gallery.focusCapture(focusingLatest ? history.entries.first?.id : nil)
            present(gallery)
        }
    }

    @objc func showSettings() { presentSettings(.top) }

    private func presentSettings(_ destination: SettingsDestination) {
        guard !capturing, !waitingToQuit else { return }
        let shortcut = shortcuts.isActive(.video) ? shortcuts.shortcut(for: .video).display : ""
        if let options = settingsWindow {
            if options.window?.attachedSheet == nil { options.focus(destination, shortcut: shortcut) }
            present(options)
            return
        }
        (NSApp.keyWindow?.windowController as? CaptureEditorWindow)?.finishEditing()
        let view = KatchikSettingsView(history: history, movie: CaptureAction.available.contains(.video) ? moviePreferences : nil,
                                       showHome: { [weak self] in self?.showLauncher() },
                                       record: { [weak self] in
                                           guard let self, self.moviePhase == .idle else { return }
                                           self.capture(.video)
                                       }, shortcut: shortcut, movieBusy: moviePhase != .idle, destination: destination)
        let options = SettingsWindow(view: view)
        options.onClose = { [weak self] in self?.settingsWindow = nil }
        settingsWindow = options
        present(options)
    }

    func openRecord(_ record: CaptureRecord) {
        if let editor, editor.historyID == record.id { present(editor); return }
        if let movie = record.movie {
            do { editMovie(at: try movie.fileURL(), record: record, reference: movie) }
            catch { report(error, title: "La vidéo ne peut pas être ouverte.") }
            return
        }
        do {
            let document = try history.document(for: record)
            edit(document, record: record)
        }
        catch { report(error, title: "Cette capture ne peut pas être ouverte.") }
    }

    private func copyRecord(_ record: CaptureRecord) {
        do {
            if let movie = record.movie {
                try MovieReference.copyFile(at: movie.fileURL(), to: pasteboard)
                return
            }
            let active = editor?.historyID == record.id ? editor as? Editor : nil
            active?.finishEditing()
            let document = try active?.canvas.document ?? history.document(for: record)
            try ImageOutput.copy(document.rendered(), to: pasteboard)
        } catch {
            report(error, title: record.movie == nil ? "La copie de l’image a échoué." : "La copie du fichier vidéo a échoué.")
        }
    }

    private func requestRemoval(_ record: CaptureRecord, fromRecent: Bool = false) {
        guard history.entries.contains(where: { $0.id == record.id }) else { return }
        guard history.confirmsManualDeletion else {
            removeRecord(record, fromRecent: fromRecent)
            return
        }
        guard let window = fromRecent ? editor?.window : gallery?.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let movie = record.movie {
            let name = (try? movie.fileURL())?.lastPathComponent ?? movie.exportedURL.lastPathComponent
            alert.messageText = "Placer cette vidéo dans la corbeille ?"
            alert.informativeText = "Le fichier « \(name) » ira dans la corbeille du Mac et la vidéo sera retirée de l’historique."
        } else {
            let date = record.date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(Locale(identifier: "fr_FR")))
            alert.messageText = "Placer cette photo dans la corbeille ?"
            alert.informativeText = "La photo du \(date) sera retirée de l’historique. Son original archivé et ses annotations iront dans la corbeille du Mac."
        }
        alert.addButton(withTitle: "Annuler").keyEquivalent = "\r"
        alert.addButton(withTitle: "Placer dans la corbeille").hasDestructiveAction = true
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Ne plus demander"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            if self.removeRecord(record, fromRecent: fromRecent), alert.suppressionButton?.state == .on {
                self.history.confirmsManualDeletion = false
            }
        }
    }

    @discardableResult private func removeRecord(_ record: CaptureRecord, fromRecent: Bool) -> Bool {
        guard history.entries.contains(where: { $0.id == record.id }) else { return false }
        let active = editor?.historyID == record.id ? editor : nil
        active?.finishEditing()
        let recent = fromRecent && active != nil ? history.recent(including: record) : []
        do {
            try history.moveToTrash(record)
            if recent.count > 1, let index = recent.firstIndex(where: { $0.id == record.id }) {
                let neighbor = index + 1 < recent.count ? index + 1 : index - 1
                openRecord(recent[neighbor])
            }
            if editor?.historyID == record.id { active?.close() }
            return true
        } catch {
            report(error, title: "Impossible de placer cette capture dans la corbeille.")
            return false
        }
    }

    private func revealRecord(_ record: CaptureRecord) {
        do {
            let url = try history.fileURL(for: record)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { report(error, title: "Le fichier ne peut pas être affiché dans le Finder.") }
    }

    private func togglePin(_ record: CaptureRecord) {
        do { try history.togglePin(for: record) }
        catch { report(error, title: "L’épingle ne peut pas être modifiée.") }
    }

    private func chooseImages() {
        guard let window = gallery?.window else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.png]
        picker.allowsMultipleSelection = true
        picker.directoryURL = try? downloads()
        picker.prompt = "Importer"
        picker.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            self.pendingArchives += 1
            Task { @MainActor in
                defer { self.archiveFinished() }
                for url in picker.urls {
                    do { try await self.history.importPNG(at: url) }
                    catch { self.report(error, title: "Import impossible pour \(url.lastPathComponent).") }
                }
            }
        }
    }

    private func report(_ error: Error, title: String) {
        let alert = NSAlert(error: error)
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func explainPermission() {
        let location = (Bundle.main.bundlePath as NSString).abbreviatingWithTildeInPath
        let alert = NSAlert()
        alert.messageText = "Autoriser la capture d’écran"
        alert.informativeText = """
        Dans les réglages d’enregistrement de l’écran, activez Katchik. Si l’accès reste bloqué et que Katchik ou son ancien nom Déclic est déjà coché, sélectionnez cette ligne et retirez-la avec « − ». Cliquez sur « + », puis sur ⌘⇧G et saisissez \(location).

        Si macOS le propose, cliquez sur « Quitter et rouvrir ».
        """
        alert.addButton(withTitle: "Ouvrir les réglages")
        alert.addButton(withTitle: "Plus tard")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { openScreenSettings() }
    }

    private func openScreenSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            menu.addItem(item)
            let sub = NSMenu(title: title)
            item.submenu = sub
            return sub
        }
        let app = submenu("Katchik")
        app.addItem(withTitle: "Réglages…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "Raccourcis…", action: #selector(showLauncher), keyEquivalent: "").target = self
        app.addItem(withTitle: "Quitter Katchik", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("Fichier")
        file.addItem(withTitle: "Accueil", action: #selector(showLauncher), keyEquivalent: "n").target = self
        file.addItem(withTitle: "Historique des captures", action: #selector(showHistory), keyEquivalent: "y").target = self
        file.addItem(withTitle: "Enregistrer dans Téléchargements", action: #selector(Editor.saveCapture(_:)), keyEquivalent: "s")
        file.addItem(withTitle: "Fermer", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu("Édition")
        edit.addItem(withTitle: "Annuler", action: #selector(Editor.undo(_:)), keyEquivalent: "z")
        edit.addItem(withTitle: "Rétablir", action: #selector(Editor.redo(_:)), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Supprimer l’annotation", action: #selector(Editor.deleteAnnotation(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Rechercher dans l’historique", action: #selector(searchHistory), keyEquivalent: "f").target = self
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }
}
