import Actions
import AppKit
import Capture
import Emoji
import GWCore
import Inference
import Input
import KeyboardShortcuts
import Memory
import Overlay
import Prompting
import Proofing
import ScreenContext
import os

final class CompletionCoordinator {
    nonisolated private static let log = Logger.gw("Coordinator")
    nonisolated private static let signposter = OSSignposter(logger: log)
    private static let typingWindow: Duration = .milliseconds(1500)
    private static let longestSwapDelay: Duration = .seconds(10)
    private static let deletePause: Duration = .milliseconds(400)
    private static let autoSelectionDelay: Duration = .milliseconds(350)
    private static let briefPause: Duration = .seconds(4)
    private static let draftWords = 80
    private static let examplesRefreshCharacters = 400
    private static let contextReloadAge: Duration = .seconds(10)
    private static let biasStrengths: [Double] = [0, 0.5, 1, 1.5, 2, 3]
    private static let exampleLimits = [0, 1, 2, 2, 3, 4]
    private static let proofreadSelectionLimit = 3000
    /// A proofread of 600 characters took 4.4 to 7.9 s (`gw-eval --proofread --latency-only`); time grows with length.
    private static let proofreadAroundCaretLimit = 600
    /// Web apps read the pasteboard well after Command-V, so the next paste waits.
    private static let pasteSettle: Duration = .milliseconds(150)
    private static let noticeDuration: Duration = .seconds(4)
    private static let undoWindow: Duration = .seconds(6)
    private static let knownWordSessions = 3
    private static let maxSentenceTypos = 6
    /// Languages where `gw-eval --typos` measured automatic fixes as right about 98% of the time.
    private static let autoFixLanguages: Set<String> = ["en", "fr", "de", "es"]
    private static let proofreadPrewarmInterval: Duration = .seconds(300)

    private let preferences: Preferences
    private let appState: AppState
    private let services: AppServices
    private let selectionActions: SelectionActionsController

    private let tracker = FocusTracker()
    private let keys = KeyMonitor()
    private let hotKeys = HotKeyCenter()
    private let overlay = GhostOverlay()
    private let screen = ScreenContextProvider()
    private let recentWindows: RecentWindowTracker
    private let power = PowerMonitor()
    private let models: ModelController
    private let recorder: WritingRecorder

    private var field: FieldSnapshot?
    private var context: SessionContext?
    private var contextTask: Task<SessionContext, Never>?
    /// The page the context was asked for.
    private var contextPage: WindowPage?
    private var suggestion: ActiveSuggestion?
    private var deferred: ActiveSuggestion?
    private var suggestionUsed = false
    private var emoji: (query: String, choices: [EmojiChoice], selected: Int)?
    private var registeredKeys: Set<HotKey> = []
    private var inFlight: (id: Int, mode: CompletionRequest.Mode, task: Task<Void, Never>)?
    private var lastInline: (field: FieldID, textBefore: String, textAfter: String)?
    private var generationCount = 0
    private var refresh: Task<Void, Never>?
    private var autoSelectionTask: Task<Void, Never>?
    private var autoShownSelection: String?
    private var pointerMovedLast = false
    private var caretMove: CaretMove?
    private var caretStaging: Task<Void, Never>?
    private var insertion: Task<Void, Never>?
    private var lastTyping: ContinuousClock.Instant?
    private var pausedUntil: ContinuousClock.Instant?
    private var typedTail = ""
    private var typedSinceRead = ""
    private var readableTerminals: Set<String> = []
    private var convertingField: FieldID?
    private var keyComposition = KeyComposition()
    private var keyCommitPending = false
    private var editedSinceRead = false
    private var terminalSpaces: (visible: String, spaces: String)?
    private var suggestionsWaitUntil: ContinuousClock.Instant?
    private var pauseEnd: Task<Void, Never>?
    private var deleteSettle: Task<Void, Never>?
    private var charactersSinceExamples = 0
    private var acceptWatchdog: Task<Void, Never>?
    private var monitorsStarted = false
    private var permissionTimer: Timer?
    private var shortcutTasks: [Task<Void, Never>] = []
    private var proofreading: Task<Void, Never>?
    /// The proofread has not changed the field yet.
    private var isProofreadPending = false
    private var notice: Task<Void, Never>?
    private var contextStagings = 0
    private var isRenewingPins = false
    private let typoJudge = TypoJudge()
    private var typoCheck: Task<Void, Never>?
    private var pendingUndo: PendingUndo?
    private var undoCount = 0
    /// The keys bound for what is on screen, before the undo key is added to them.
    private var shownBindings: [(HotKey, @MainActor @Sendable () -> Void)] = []
    private var lastProofreadPrewarm: ContinuousClock.Instant?
    private var proofreadTap = ModifierTapRecognizer(key: nil)
    private var workspaceObserver: (any NSObjectProtocol)?

    init(preferences: Preferences, appState: AppState, services: AppServices, selectionActions: SelectionActionsController) {
        self.preferences = preferences
        self.appState = appState
        self.services = services
        self.selectionActions = selectionActions
        models = ModelController(services: services, appState: appState, preferences: preferences, power: power)
        recorder = WritingRecorder(memory: services.memory)
        recentWindows = RecentWindowTracker(screen: screen)
    }

    func start() {
        Task.detached(priority: .utility) { _ = EmojiIndex.shared }
        recorder.isAllowed = { [weak self] snapshot in self?.mayRecord(snapshot) ?? false }
        tracker.ruleProvider = { [weak self] key in self?.rule(forKey: key) }
        tracker.onEvent = { [weak self] event in self?.handle(event) }
        tracker.onFocusedWindowChange = { [weak self] app in self?.recentWindows.entered(app) }
        tracker.onTerminalReadability = { [weak self] bundleID, readable in
            guard let self else { return }
            if readable {
                readableTerminals.insert(bundleID)
                appState.unreadableTerminals.remove(bundleID)
            } else if !readableTerminals.contains(bundleID) {
                appState.unreadableTerminals.insert(bundleID)
            }
        }
        setUpRecentWindows()
        appActivated(NSWorkspace.shared.frontmostApplication.map(Self.identity))
        keys.onKey = { [weak self] event in self?.handleKey(event) }
        keys.onPointer = { [weak self] isClick in self?.pointerMoved(isClick: isClick) }
        keys.onModifiers = { [weak self] change in self?.modifiersChanged(change) }
        power.onChange = { [weak self] in self?.models.reconcile() }
        models.onReady = { [weak self] in self?.prewarm() }
        services.onWritingErased = { [weak self] in self?.models.forgetSections() }
        BackgroundSampling.isAllowed = { [weak self] in self?.preferences.ocrEnabled ?? false }
        power.start()
        models.start()
        ClipboardReader.startMonitoring()
        if preferences.ocrEnabled, appState.screenRecordingGranted {
            Task { await ScreenContextProvider.prewarmOCR() }
        }
        listenForShortcuts()
        followFeatureShortcuts()
        followPracticeField()
        followTerminalAgentPrompts()
        followActiveApp()
        followSuggestionSwitch()
        startMonitorsWhenTrusted()
        guard !monitorsStarted else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.startMonitorsWhenTrusted() }
        }
    }

    func stop() {
        overlay.resetBackground()
        recorder.finish()
        hideAll()
        cancelGeneration()
        tracker.stop()
        permissionTimer?.invalidate()
        shortcutTasks.forEach { $0.cancel() }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        workspaceObserver = nil
    }

    // MARK: Monitors and shortcuts

    /// A turned-off feature must not keep its shortcut: the key combination would be swallowed system-wide.
    private func followFeatureShortcuts() {
        withObservationTracking {
            setShortcut(.longDraft, enabled: preferences.draftEnabled)
            setShortcut(.selectionActions, enabled: preferences.selectionActionsEnabled && appState.foundationModelsUnavailableReason == nil)
            setShortcut(.proofread, enabled: preferences.proofreadEnabled)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followFeatureShortcuts() }
        }
    }

    private func setShortcut(_ name: KeyboardShortcuts.Name, enabled: Bool) {
        if enabled {
            KeyboardShortcuts.enable(name)
        } else {
            KeyboardShortcuts.disable(name)
        }
    }

    private func followPracticeField() {
        withObservationTracking {
            tracker.includesOwnApp = appState.practiceFieldVisible
        } onChange: { [weak self] in
            Task { @MainActor in self?.followPracticeField() }
        }
    }

    private func followTerminalAgentPrompts() {
        withObservationTracking {
            tracker.readsTerminalAgentPrompts = preferences.terminalAgentPrompts
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTerminalAgentPrompts() }
        }
    }

    private var suggestionSwitch: SuggestionSwitch {
        SuggestionSwitch(preferences: preferences, appState: appState, appRules: services.appRules)
    }

    private var isOnEverywhere: Bool { suggestionSwitch.isOnEverywhere }

    private func followSuggestionSwitch() {
        let isOn = withObservationTracking {
            isOnEverywhere
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSuggestionSwitch() }
        }
        guard monitorsStarted else { return }
        if isOn {
            tracker.start()
        } else {
            refresh?.cancel()
            leaveField()
            tracker.stop()
            recentWindows.reset()
        }
    }

    private var readsRecentWindows: Bool {
        preferences.screenContextEnabled && preferences.recentWindowEnabled
    }

    private func setUpRecentWindows() {
        recentWindows.isEnabled = { [weak self] in
            guard let self else { return false }
            return self.readsRecentWindows && self.isOnEverywhere
        }
        recentWindows.mayRead = { [weak self] app in
            guard let self, app.pid != ProcessInfo.processInfo.processIdentifier,
                  !self.appState.isPaused(bundleID: app.bundleID) else { return false }
            return WindowSourceRules.allowsApp(app.bundleID, rule: self.services.appRules.effectiveRule(for: app.bundleID))
        }
        recentWindows.allowsWindow = { [weak self] app, urls, title in
            guard let self, !PrivateWindow.isPrivate(bundleID: app.bundleID, appName: app.name, title: title) else { return false }
            return WindowSourceRules.allowsPages(urls, in: app.bundleID) { self.services.appRules.rule(for: $0) }
        }
    }

    private func followActiveApp() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map(Self.identity)
            MainActor.assumeIsolated { self?.appActivated(app) }
        }
    }

    nonisolated private static func identity(_ app: NSRunningApplication) -> AppIdentity {
        AppIdentity(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "", pid: app.processIdentifier)
    }

    private func appActivated(_ app: AppIdentity?) {
        if let app, isOnEverywhere { recentWindows.entered(app) }
        guard let field, app?.pid != field.app.pid else { return }
        fieldAppLeft()
    }

    /// The field keeps its focus while another app is in front, but keys pressed now go to that app.
    private func fieldAppLeft() {
        overlay.resetBackground()
        forgetTyped()
        clearPendingUndo()
        endDeleting()
        hideAll()
        cancelGeneration()
    }

    private func startMonitorsWhenTrusted() {
        appState.refreshPermissions()
        guard appState.accessibilityGranted, !monitorsStarted else { return }
        monitorsStarted = keys.start()
        guard monitorsStarted else {
            Self.log.error("The key monitor could not start")
            return
        }
        permissionTimer?.invalidate()
        permissionTimer = nil
        if isOnEverywhere { tracker.start() }
        Self.log.info("Completion pipeline started")
    }

    private func listenForShortcuts() {
        let bindings: [(KeyboardShortcuts.Name, @MainActor @Sendable () -> Void)] = [
            (.forceComplete, { [weak self] in self?.forceComplete() }),
            (.longDraft, { [weak self] in self?.requestDraft() }),
            (.selectionActions, { [weak self] in self?.presentSelectionActions() }),
            (.proofread, { [weak self] in self?.proofread() }),
        ]
        shortcutTasks = bindings.map { name, action in
            Task {
                for await _ in KeyboardShortcuts.events(.keyDown, for: name) {
                    action()
                }
            }
        }
    }

    // MARK: Field events

    private func handle(_ event: FocusEvent) {
        let signpost = Self.signposter.beginInterval("FieldEvent")
        defer { Self.signposter.endInterval("FieldEvent", signpost) }
        guard isOnEverywhere else { return }
        switch event {
        case .focused(let snapshot), .changed(let snapshot):
            if field?.id == snapshot.id {
                textChanged(snapshot)
            } else {
                focusMoved(to: snapshot)
            }
        case .unfocused:
            leaveField()
        }
    }

    private func focusMoved(to snapshot: FieldSnapshot) {
        leaveField()
        recentWindows.entered(snapshot.app)
        field = snapshot
        appState.lastFieldApp = snapshot.app
        recorder.begin(snapshot)
        loadContext(for: snapshot)
        if preferences.midLineEnabled {
            overlay.prepareBackground(for: snapshot)
        }
        prewarmProofreading(for: snapshot)
    }

    private func leaveField() {
        overlay.resetBackground()
        recorder.finish()
        autoSelectionTask?.cancel()
        typoCheck?.cancel()
        clearPendingUndo()
        endDeleting()
        if selectionActions.isPassive { selectionActions.dismiss() }
        hideAll()
        cancelGeneration()
        field = nil
        context = nil
        models.forgetSections()
        contextTask?.cancel()
        contextTask = nil
        forgetTyped()
        editedSinceRead = false
        terminalSpaces = nil
        caretMove = nil
    }

    private func textChanged(_ read: FieldSnapshot) {
        let snapshot = read.kind == .terminal ? withTypedSpaces(read) : read
        guard snapshot != field else {
            if keyCommitPending, isTyping {
                keyCommitPending = false
                requestCompletion(for: snapshot)
            }
            restageAtUnmovedCaret(snapshot)
            rereadLaggingTerminal(snapshot)
            return
        }
        keyCommitPending = false
        settleTyped(against: snapshot)
        // The read does not show everything typed or inserted yet (apps report late, long accepts go in chunks).
        // The suggestion already follows that text and the engine has it or gets it from the next read, so a
        // request for this shorter text would only send the engine back.
        let lagging = !typedSinceRead.isEmpty
        let titleChanged = snapshot.windowTitle != field?.windowTitle
        let sameText = field.map {
            $0.id == snapshot.id && $0.textBefore == snapshot.textBefore && $0.textAfter == snapshot.textAfter
                && $0.selectedText == snapshot.selectedText
        } ?? false
        let selectionChanged = field?.selectedText != snapshot.selectedText
        let startsDraft = field?.textBefore.isEmpty == true && !snapshot.textBefore.isEmpty
        if field?.id == snapshot.id {
            keyComposition.read(textBefore: snapshot.textBefore)
        } else {
            keyComposition.end()
        }
        field = snapshot
        if (snapshot.composingLength ?? 0) > 0 {
            convertingField = snapshot.id
        }
        if appState.isPaused(bundleID: snapshot.app.bundleID) {
            hideAll()
            cancelGeneration()
            return
        }
        if selectionChanged {
            selectionMoved(in: snapshot)
        }
        recorder.update(snapshot)
        if replaceContextOfAnotherPage(for: snapshot) {
            hideSuggestion()
        } else if titleChanged, let context, ContinuousClock.now - context.loadedAt > Self.contextReloadAge {
            // Recent contexts are kept: titles also change with edit markers right after focus.
            Self.log.info("Reloading context: the window title changed")
            loadContext(for: snapshot, refreshScreen: true)
        } else if startsDraft, let transcript = snapshot.transcript, let context, context.transcript != transcript {
            Self.log.info("Reloading context: new output above the prompt")
            loadContext(for: snapshot)
        } else if startsDraft, [.chat, .aiPrompt, .email].contains(snapshot.kind),
                  preferences.screenContextEnabled, rule(for: snapshot).screenContextEnabled != false,
                  let context, ContinuousClock.now - context.loadedAt > Self.contextReloadAge {
            loadContext(for: snapshot, refreshScreen: true)
        }
        if let current = suggestion {
            if snapshot.selectedText.isEmpty, !endsTypingThrough(snapshot),
               var next = current.advanced(to: snapshot.textBefore + typedSinceRead) {
                guard !lagging else {
                    rereadLaggingTerminal(snapshot)
                    return
                }
                if let later = deferred?.advanced(to: snapshot.textBefore),
                   ShownSuggestion.normalized(later.text).hasPrefix(ShownSuggestion.normalized(next.text)) {
                    next = later
                }
                deferred = nil
                show(next, in: snapshot)
                // The engine follows the typed text through its beams, so the phrase can grow as the user types into it.
                if next.kind == .completion, isTyping, !power.prefersEconomy {
                    refreshExamplesIfNeeded(for: snapshot)
                    requestCompletion(for: snapshot)
                }
                return
            }
            hideSuggestion()
        }
        guard !lagging else {
            rereadLaggingTerminal(snapshot)
            return
        }
        guard isTyping else {
            // A read that only moves the caret rect, style or title keeps the request for this text, such as one
            // asked for on demand.
            guard !sameText else {
                restageAtUnmovedCaret(snapshot)
                return
            }
            hidePicker()
            detachSuggestions()
            stageAtCaret(snapshot)
            return
        }
        if showEmojiPickerIfNeeded(for: snapshot) || deleteSettle != nil || checkTyposIfNeeded(for: snapshot) {
            cancelGeneration()
            return
        }
        refreshExamplesIfNeeded(for: snapshot)
        requestCompletion(for: snapshot)
    }

    /// A terminal shows no spaces after the last character, so spaces typed at the end of a draft are added back
    /// while the terminal still shows the same text, and the caret moves on one cell for each.
    private func withTypedSpaces(_ read: FieldSnapshot) -> FieldSnapshot {
        var snapshot = read
        snapshot.textBefore += typedSpaces(after: read)
        if let width = read.cellWidth {
            snapshot.caretRect.origin.x += CGFloat(snapshot.textBefore.count - read.textBefore.count) * width
        }
        return snapshot
    }

    private func typedSpaces(after read: FieldSnapshot) -> String {
        var spaces = ""
        if let terminalSpaces, terminalSpaces.visible == read.textBefore {
            spaces = terminalSpaces.spaces
        } else {
            terminalSpaces = nil
        }
        guard !editedSinceRead, let field, field.id == read.id,
              let appended = TextContinuation.appended(from: field.textBefore, to: read.textBefore + spaces),
              typedSinceRead.hasPrefix(appended) else { return spaces.isEmpty ? spacesAfterTypedTail(in: read) : spaces }
        let rest = typedSinceRead.dropFirst(appended.count)
        guard !rest.isEmpty, rest.allSatisfy({ $0 == " " }) else {
            return spaces.isEmpty ? spacesAfterTypedTail(in: read) : spaces
        }
        terminalSpaces = (read.textBefore, spaces + rest)
        return spaces + rest
    }

    /// The reads cannot show the spaces after a deletion or in the first read of a draft, so the last typed
    /// characters tell: when the terminal shows them up to their trailing spaces, those spaces are still there.
    private func spacesAfterTypedTail(in read: FieldSnapshot) -> String {
        let spaces = TextContinuation.trailingSpaces(typed: typedTail, visible: read.textBefore)
        if !spaces.isEmpty {
            terminalSpaces = (read.textBefore, spaces)
        }
        return spaces
    }

    /// Terminals report no text changes, and their text follows a keystroke a few frames late.
    private func rereadLaggingTerminal(_ snapshot: FieldSnapshot) {
        guard snapshot.kind == .terminal, !typedSinceRead.isEmpty, isTyping else { return }
        scheduleRefresh(after: .milliseconds(30))
    }

    private func settleTyped(against snapshot: FieldSnapshot) {
        defer { editedSinceRead = false }
        guard !typedSinceRead.isEmpty, !editedSinceRead, let previous = field, previous.id == snapshot.id,
              let appended = TextContinuation.appended(from: previous.textBefore, to: snapshot.textBefore),
              typedSinceRead.hasPrefix(appended)
        else {
            typedSinceRead = ""
            return
        }
        typedSinceRead.removeFirst(appended.count)
    }

    private var isComposing: Bool {
        (field?.composingLength ?? 0) > 0 || keyComposition.isActive
    }

    /// A field that reported text an input method still converts shows when it is committed. Other apps never
    /// report it (Chrome), so there the keys tell.
    private func isCommitted(_ snapshot: FieldSnapshot) -> Bool {
        if let length = snapshot.composingLength, length > 0 { return false }
        return snapshot.id == convertingField || !keyComposition.isActive
    }

    private var isTyping: Bool {
        guard let lastTyping else { return false }
        return ContinuousClock.now - lastTyping < Self.typingWindow
    }

    // MARK: Keys

    private func handleKey(_ event: KeyEvent) {
        let signpost = Self.signposter.beginInterval("Key")
        defer { Self.signposter.endInterval("Key", signpost) }
        proofreadTap.interrupt(keyCode: event.keyCode)
        let pressed = HotKey(keyCode: event.keyCode, modifierFlags: NSEvent.ModifierFlags(rawValue: event.modifiers))
        guard !registeredKeys.contains(pressed), !isProofreadShortcut(pressed) else { return }
        pointerMovedLast = false
        caretMove = CaretMove(event.kind)
        hideNotice()
        clearPendingUndo()
        if event.kind != .other {
            endDeleting()
        }
        if selectionActions.isPassive {
            selectionActions.dismiss()
        }
        if [.character, .deleteBackward, .deleteForward, .returnKey, .tab].contains(event.kind) {
            cancelChecks()
        }
        if [.navigation, .shortcut].contains(event.kind) {
            typoCheck?.cancel()
        }
        switch event.kind {
        case .character:
            lastTyping = .now
            holdSuggestionsForPause()
            let focus = tracker.keyboardFocusPID()
            let isFollowed = followsTyping(in: focus)
            if isFollowed {
                typedTail = String((typedTail + event.characters).suffix(64))
            } else {
                forgetTyped()
            }
            recordTyped(event.characters.count, in: focus)
            charactersSinceExamples += event.characters.count
            // An input method turns keys into other text, so only the field read shows what was typed.
            switch InputSource.current {
            case .keyboardLayout where isFollowed:
                typedSinceRead += event.characters
                followTypedCharacters(event.characters)
            case .inputMethod:
                keyComposition.typed(event.characters, textBefore: field?.textBefore, commitsOnSpace: InputSource.commitsOnSpace)
                if keyComposition.isActive { hideSuggestion() }
            case .keyboardLayout, .inlineInputMethod:
                break
            }
            expandSnippetIfNeeded()
            scheduleRefresh()
        case .deleteBackward, .deleteForward:
            lastTyping = .now
            holdSuggestionsForPause()
            editedSinceRead = true
            terminalSpaces = nil
            typedTail = String(typedTail.dropLast())
            hideSuggestion()
            if let current = emoji, !current.query.isEmpty {
                emoji?.query = String(current.query.dropLast())
            } else {
                hidePicker()
            }
            scheduleRefresh()
            settleAfterDeleting()
        case .returnKey where keyComposition.isActive:
            // Return commits the composition. The text often stays as it was, so the next read may show no change.
            lastTyping = .now
            holdSuggestionsForPause()
            keyComposition.committed()
            keyCommitPending = true
            scheduleRefresh()
        case .returnKey, .tab:
            if isComposing { lastTyping = .now }
            holdSuggestionsForPause()
            typedTail = ""
            editedSinceRead = true
            hideSuggestion()
            scheduleRefresh()
        case .escape:
            proofreading?.cancel()
            hideAll()
            cancelGeneration()
        case .navigation where isComposing:
            // The arrows pick among the input method's candidates.
            scheduleRefresh()
        case .navigation, .shortcut:
            if event.isPaste { recordTyped(0, in: tracker.keyboardFocusPID()) }
            typedTail = ""
            lastTyping = nil
            hideAll()
            cancelGeneration()
            scheduleRefresh(after: .milliseconds(60))
        case .other:
            break
        }
    }

    /// Typing makes the result of a proofread or typo check useless, but not the work: each scoring or rewrite step ends
    /// the suggestion request that waits in the engine, so no suggestion shows until the last step.
    private func cancelChecks() {
        typoCheck?.cancel()
        if isProofreadPending { proofreading?.cancel() }
    }

    /// Whether keys pressed in the app `pid` go to the followed field. What is typed anywhere else is not kept.
    private func followsTyping(in pid: pid_t?) -> Bool {
        guard let app = field?.app, app.pid == pid else { return false }
        return suggestionSwitch.isOnEverywhere && suggestionSwitch.isOn(in: app.bundleID)
    }

    /// Where fields are not followed, the recorder learns only that something was written in the app, never what.
    private func recordTyped(_ count: Int, in pid: pid_t?) {
        guard let pid else { return }
        if isOnEverywhere, field?.app.pid == pid {
            recorder.typed(count)
        } else if !isOnEverywhere || !suggestionSwitch.isOn(in: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "") {
            recorder.wroteUnfollowed(in: pid)
        }
    }

    private func forgetTyped() {
        typedTail = ""
        typedSinceRead = ""
    }

    /// Suggestions keep following the typed text unseen, so the one for the final text is ready when the pause ends.
    private func holdSuggestionsForPause() {
        pauseEnd?.cancel()
        let pause = preferences.suggestionPause
        guard pause > 0 else {
            suggestionsWaitUntil = nil
            return
        }
        let end = ContinuousClock.now + .seconds(pause)
        suggestionsWaitUntil = end
        if let current = suggestion, current.kind == .completion, current.isDrawn {
            suggestion?.isDrawn = false
            suggestion?.isRest = true
            overlay.hide()
            bindKeys([])
        }
        pauseEnd = Task { [weak self] in
            do {
                try await Task.sleep(until: end, clock: .continuous)
            } catch {
                return
            }
            // A key pressed as the pause ended cancels too late to stop the sleep.
            guard !Task.isCancelled else { return }
            self?.showHeldSuggestion()
        }
    }

    /// While typed text is still missing from the field, the read that brings it shows the suggestion.
    private func showHeldSuggestion() {
        suggestionsWaitUntil = nil
        guard let current = suggestion, current.kind == .completion, !current.isDrawn, typedSinceRead.isEmpty,
              let field, let next = current.advanced(to: field.textBefore) else { return }
        show(next, in: field)
    }

    private func showSuggestionsAtOnce() {
        pauseEnd?.cancel()
        suggestionsWaitUntil = nil
    }

    /// Accept keys can fire before the field read that follows a keystroke, so the suggestion and the
    /// emoji query follow typed characters right away.
    private func followTypedCharacters(_ characters: String) {
        if let current = suggestion {
            if let next = current.advanced(to: current.anchor + characters) {
                suggestion = next
            } else {
                hideSuggestion()
            }
        }
        if let current = emoji {
            if characters.allSatisfy({ EmojiIndex.isQueryCharacter($0) }) {
                emoji?.query = current.query + characters
            } else {
                hidePicker()
            }
        }
    }

    private func settleAfterDeleting() {
        deleteSettle = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.deletePause)
            } catch {
                return
            }
            guard let self else { return }
            deleteSettle = nil
            guard let field else { return }
            if showEmojiPickerIfNeeded(for: field) || checkTyposIfNeeded(for: field) {
                cancelGeneration()
                return
            }
            refreshExamplesIfNeeded(for: field)
            requestCompletion(for: field)
        }
    }

    private func endDeleting() {
        deleteSettle?.cancel()
        deleteSettle = nil
    }

    private func pointerMoved(isClick: Bool) {
        pointerMovedLast = true
        proofreadTap.interrupt()
        // A click commits what an input method composes; a scroll leaves it.
        if isClick {
            keyComposition.end()
            caretMove = .click
            typoCheck?.cancel()
        }
        clearPendingUndo()
        endDeleting()
        guard field != nil else { return }
        typedTail = ""
        lastTyping = nil
        hideAll()
        cancelGeneration()
        scheduleRefresh(after: .milliseconds(80))
    }

    /// Re-reads the field after a keystroke or an accept, for apps that report text changes late or not at all.
    private func scheduleRefresh(after delay: Duration = .milliseconds(15), afterInsertion: Bool = false) {
        guard isOnEverywhere else { return }
        refresh?.cancel()
        let pending = afterInsertion ? insertion : nil
        refresh = Task { [weak self, tracker] in
            await pending?.value
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let snapshot = await tracker.snapshot(), !Task.isCancelled else { return }
            self?.handle(.changed(snapshot))
        }
    }

    // MARK: Generation

    private enum Trigger { case typing, acceptance, manual }

    /// Inline text changes replace the running request without cancelling the engine. It keeps whatever of its
    /// search still fits the new text.
    private func requestCompletion(for read: FieldSnapshot, mode: CompletionRequest.Mode = .inline, trigger: Trigger = .typing) {
        let forced = trigger == .manual
        let snapshot = withoutComposedLetter(read)
        guard mayComplete(snapshot, forced: forced) else {
            cancelGeneration()
            return
        }
        if mode == .inline, !forced, let last = lastInline, last.field == snapshot.id, last.textBefore == snapshot.textBefore,
           last.textAfter == snapshot.textAfter {
            return
        }
        if forced || mode == .draft || inFlight?.mode == .draft {
            cancelGeneration()
        } else {
            detachSuggestions()
        }
        startGeneration(for: snapshot, mode: mode, trigger: trigger)
    }

    /// A lone Hangul letter at the caret is the start of a syllable the input method still composes. The model
    /// writes that syllable, and the suggestion follows the keys typed into it.
    private func withoutComposedLetter(_ read: FieldSnapshot) -> FieldSnapshot {
        guard let last = read.textBefore.last, Hangul.isJamo(last), InputSource.current == .inlineInputMethod
        else { return read }
        var snapshot = read
        snapshot.textBefore.removeLast()
        return snapshot
    }

    private func startGeneration(for snapshot: FieldSnapshot, mode: CompletionRequest.Mode, trigger: Trigger) {
        caretStaging?.cancel()
        let delay: Duration = trigger != .manual && BuiltInAppRules.isTerminal(snapshot.app.bundleID) ? .milliseconds(30) : .zero
        generationCount += 1
        let id = generationCount
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            await self?.generate(for: snapshot, mode: mode, id: id, trigger: trigger)
            self?.generationFinished(id)
        }
        inFlight = (id, mode, task)
        lastInline = mode == .inline ? (snapshot.id, snapshot.textBefore, snapshot.textAfter) : nil
    }

    private func generationFinished(_ id: Int) {
        guard inFlight?.id == id else { return }
        inFlight = nil
    }

    private func cancelGeneration() {
        caretStaging?.cancel()
        lastInline = nil
        guard let inFlight else { return }
        inFlight.task.cancel()
        self.inFlight = nil
        services.engine.cancel()
    }

    private func detachSuggestions() {
        lastInline = nil
        guard let inFlight, inFlight.mode == .inline else { return }
        inFlight.task.cancel()
        self.inFlight = nil
    }

    private func generate(for snapshot: FieldSnapshot, mode: CompletionRequest.Mode, id: Int, trigger: Trigger) async {
        guard let builder = models.builder else { return }
        let keystroke = lastTyping
        let started = ContinuousClock.now
        let erasures = services.memory?.erasureCount
        let sessionContext = await currentContext()
        let contextReady = ContinuousClock.now
        guard !Task.isCancelled else { return }
        let midLine = snapshot.isMidLine
        var prompt = await buildPrompt(for: snapshot, context: sessionContext, mode: mode, builder: builder)
        let renewsLater = prompt.isOutdated && mayStage(snapshot)
        if prompt.isOutdated, !renewsLater {
            prompt = await buildPrompt(for: snapshot, context: sessionContext, mode: mode, renewsPins: true, builder: builder)
        }
        if mode == .inline { keepPins(prompt.pins, from: sessionContext.pins, for: snapshot) }
        let length = completionLength
        var tuning = SearchTuning()
        tuning.unsureChance = length.unsureChance
        let request = CompletionRequest(
            prompt: prompt.text,
            partialWord: prompt.partialWord,
            localSuffix: prompt.localSuffix,
            textAfter: midLine ? Self.restOfLine(snapshot.textAfter) : "",
            maxWords: mode == .draft ? Self.draftWords : length.maxWords,
            mode: mode,
            bias: await bias(for: prompt.language),
            tuning: tuning,
            stopStrings: BuiltPrompt.stopStrings
        )
        guard !Task.isCancelled, services.memory?.erasureCount == erasures else { return }
        let promptReady = ContinuousClock.now
        if renewsLater { renewPins() }
        if mode == .inline {
            await streamSuggestions(for: request, from: snapshot, keystroke: keystroke, preparation: promptReady - started, trigger: trigger)
            return
        }
        do {
            let candidates = try await services.engine.complete(request) { [weak self] partial in
                Task { @MainActor in self?.showDraftProgress(partial, from: snapshot, generation: id) }
            }
            let done = ContinuousClock.now
            let stats = await services.engine.lastStats
            Self.log.info("Timing ms: context \(Self.ms(contextReady - started), privacy: .public), prompt \(Self.ms(promptReady - contextReady), privacy: .public), engine \(Self.ms(done - promptReady), privacy: .public) (prefill \(Int(stats.prefillMilliseconds), privacy: .public), search \(Int(stats.searchMilliseconds), privacy: .public)), tokens \(stats.reusedTokens, privacy: .public)/\(stats.promptTokens, privacy: .public) reused, \(candidates.count, privacy: .public) candidates")
            guard !Task.isCancelled else { return }
            present(candidates.map(\.phrase), from: snapshot, kind: .draft)
        } catch is CancellationError {
            return
        } catch {
            Self.log.error("Completion failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func streamSuggestions(
        for request: CompletionRequest, from snapshot: FieldSnapshot, keystroke: ContinuousClock.Instant?, preparation: Duration,
        trigger: Trigger
    ) async {
        let subscription = services.engine.suggestions(for: request, automaticStart: trigger == .typing && suggestion == nil)
        var logged = false
        for await update in subscription.updates {
            guard !Task.isCancelled else { return }
            if !logged, !update.candidates.isEmpty {
                logged = true
                let sinceKey = keystroke.map { Self.ms(ContinuousClock.now - $0) } ?? -1
                Self.log.info("Suggestion ms: \(sinceKey, privacy: .public) after the keystroke, prompt \(Self.ms(preparation), privacy: .public), engine \(Int(update.milliseconds), privacy: .public), \(update.reused ? "reused" : "new", privacy: .public) search, \(update.isFinal ? "final" : "growing", privacy: .public)")
            }
            present(update.candidates.map(\.phrase), from: snapshot, kind: .completion)
        }
        if !logged, !Task.isCancelled {
            Self.log.info("Suggestion: none for this text (\(snapshot.isMidLine ? "mid-line" : "line end", privacy: .public))")
            if trigger == .manual { NSSound.beep() }
        }
    }

    private func buildPrompt(
        for snapshot: FieldSnapshot, context: SessionContext, mode: CompletionRequest.Mode, renewsPins: Bool = false,
        builder: PromptBuilder
    ) async -> BuiltPrompt {
        let rule = rule(for: snapshot)
        return await Self.build(PromptContext(
            instructions: instructions(for: rule),
            userName: preferences.userName.isEmpty ? nil : preferences.userName,
            appName: snapshot.app.name,
            windowTitle: context.windowTitle ?? snapshot.windowTitle,
            domain: snapshot.url?.host(),
            fieldKind: snapshot.kind,
            fieldLabel: snapshot.label,
            examples: preferences.personalizationStrength > 0 && context.erasureCount == services.memory?.erasureCount
                ? context.examples : [],
            clipboard: context.clipboard,
            screenText: context.screenText,
            recentWindow: context.recentWindow,
            textBefore: snapshot.textBefore,
            textAfter: snapshot.isMidLine ? snapshot.textAfter : "",
            mode: mode == .draft ? .draft : .inline,
            pins: context.pins,
            renewsPins: renewsPins
        ), with: builder)
    }

    /// Keeps the pins of a prompt built from `used`, unless other pins took their place while it was built.
    private func keepPins(_ pins: PromptPins?, from used: PromptPins?, for snapshot: FieldSnapshot) {
        guard field?.id == snapshot.id, context?.pins == used else { return }
        context?.pins = pins
    }

    @concurrent
    nonisolated private static func build(_ context: PromptContext, with builder: PromptBuilder) async -> BuiltPrompt {
        builder.build(context)
    }

    /// Decodes the focused field's prompt before the first request, which then starts from the same pins.
    private func prewarm() {
        guard let context else { return }
        Task {
            guard let current = field, let prompt = await renewedPrompt(for: current, context: context) else { return }
            keepPins(prompt.pins, from: context.pins, for: current)
            _ = await stage(prompt)
        }
    }

    /// Stages the prompt with a new cut and new lines while key presses keep the old one, then switches to it.
    /// When it cannot be staged the old pins stay, and the next request tries again until their grace ends.
    private func renewPins() {
        guard !isRenewingPins, contextStagings == 0, let session = contextTask, let context, let outdated = context.pins
        else { return }
        isRenewingPins = true
        Task {
            defer { isRenewingPins = false }
            guard let current = field, let prompt = await renewedPrompt(for: current, context: context),
                  contextStagings == 0, contextTask == session, await stage(prompt, besideOnly: true),
                  contextTask == session, self.context?.pins?.pinsSamePrompt(as: outdated) == true else { return }
            self.context?.pins = prompt.pins
        }
    }

    // WARNING: keep the context's pins as they are, or the next key press builds another prompt than the staged one.
    private func stageAtCaret(_ snapshot: FieldSnapshot) {
        caretStaging?.cancel()
        guard let caretMove, !power.prefersEconomy else { return }
        let delay = caretMove.settleDelay(keyRepeatDelay: .seconds(NSEvent.keyRepeatDelay))
        caretStaging = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self else { return }
            self.caretMove = nil
            var typed = snapshot
            typed.textBefore += "a"
            guard mayComplete(typed, forced: false), !isRenewingPins, contextStagings == 0, let context,
                  let prompt = await stageablePrompt(for: snapshot, context: context, renewsPins: false),
                  !Task.isCancelled, !isRenewingPins, contextStagings == 0 else { return }
            _ = await stage(prompt, besideOnly: true)
        }
    }

    private func restageAtUnmovedCaret(_ snapshot: FieldSnapshot) {
        guard caretStaging?.isCancelled ?? true else { return }
        stageAtCaret(snapshot)
    }

    private func mayComplete(_ snapshot: FieldSnapshot, forced: Bool) -> Bool {
        guard case .ready = appState.modelStatus, snapshot.selectedText.isEmpty else { return false }
        guard !appState.isPaused(bundleID: snapshot.app.bundleID) else { return false }
        let rule = rule(for: snapshot)
        guard rule.completionsEnabled != false, isOnEverywhere else { return false }
        if forced { return true }
        if isBrieflyPaused { return false }
        if InputSource.current == .inputMethod, !isCommitted(snapshot) { return false }
        if power.isOnBattery, preferences.batteryOnDemandOnly { return false }
        if snapshot.isSingleWord { return false }
        if snapshot.isMidLine, !(rule.midLineEnabled ?? preferences.midLineEnabled) { return false }
        let currentLine = snapshot.textBefore.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        return currentLine.contains(where: \.isLetter)
    }

    private var isBrieflyPaused: Bool {
        guard let pausedUntil else { return false }
        return ContinuousClock.now < pausedUntil
    }

    private var completionLength: CompletionLength {
        var length = preferences.completionLength
        if power.isOnBattery, preferences.batteryShorterCompletions, length.rawValue > CompletionLength.medium.rawValue {
            length = .medium
        }
        return length
    }

    private static func ms(_ duration: Duration) -> Int {
        Int(duration / .milliseconds(1))
    }

    private static func restOfLine(_ text: String) -> String {
        String(text.prefix { !$0.isNewline })
    }

    private func instructions(for rule: AppRule) -> String? {
        let parts = [preferences.customInstructions, rule.customInstructions ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    // MARK: Context

    /// An app can show another chat or page around the field that has focus. True when the context was of another one.
    @discardableResult
    private func replaceContextOfAnotherPage(for snapshot: FieldSnapshot) -> Bool {
        guard contextPage?.isSame(as: WindowPage(snapshot)) == false else { return false }
        Self.log.info("Reloading context: the window shows another page")
        cancelGeneration()
        context = nil
        models.forgetSections()
        loadContext(for: snapshot)
        return true
    }

    private func loadContext(for snapshot: FieldSnapshot, refreshScreen: Bool = false) {
        let rule = rule(for: snapshot)
        let request = ContextRequest(
            snapshot: snapshot,
            exampleLimit: Self.exampleLimits[preferences.personalizationStrength],
            includeScreen: preferences.screenContextEnabled && rule.screenContextEnabled != false,
            includeRecentWindow: readsRecentWindows,
            allowOCR: preferences.ocrEnabled && appState.screenRecordingGranted,
            clipboard: preferences.clipboardContextEnabled ? ClipboardReader.recentText(maxAge: 120, maxCharacters: 1500) : nil,
            sessionKey: recorder.key, refreshScreen: refreshScreen
        )
        charactersSinceExamples = 0
        contextPage = WindowPage(snapshot)
        let task = Task { [memory = services.memory, screen, recentWindows, builder = models.builder] in
            await request.load(memory: memory, screen: screen, recentWindows: recentWindows, builder: builder)
        }
        contextTask = task
        Task { [weak self] in
            var loaded = await task.value
            guard let self, self.contextTask == task else { return }
            if refreshScreen {
                loaded.pins = await self.stage(loaded)
                guard self.contextTask == task else { return }
            }
            self.context = loaded
            self.models.forgetSections()
            Self.log.info("Context loaded: screen \(loaded.screenText?.count ?? 0, privacy: .public) chars, left window \(loaded.recentWindow?.text.count ?? 0, privacy: .public) chars, \(loaded.examples.count, privacy: .public) examples")
            if !refreshScreen { self.prewarm() }
            await self.swapInOCRText(from: request, session: task)
        }
        Task { _ = await bias(for: LanguageDetector.language(ofTextBefore: snapshot.textBefore)) }
    }

    private func swapInOCRText(from request: ContextRequest, session: Task<SessionContext, Never>) async {
        guard let text = await request.screenTextAfterOCR(screen: screen) else { return }
        let previous = context?.screenText?.count ?? 0
        guard contextTask == session, var next = context, text.count > previous else { return }
        next.screenText = text
        guard await swapIn(next, session: session, change: { $0.screenText = text }) else { return }
        Self.log.info("Swapped in screen text from OCR: \(previous, privacy: .public) -> \(text.count, privacy: .public) chars")
    }

    /// Makes a change that only improves the context, `next` being the current context with that change. When its
    /// prompt could not be staged beside the one in use, waits for a pause in typing, so that no key press waits for
    /// the decode, but at most `longestSwapDelay`. Returns false when the field's context was loaded anew meanwhile.
    private func swapIn(
        _ next: SessionContext, session: Task<SessionContext, Never>, change: (inout SessionContext) -> Void
    ) async -> Bool {
        let pins = await stage(next, besideOnly: true)
        if pins == nil { await typingPause(within: Self.longestSwapDelay) }
        guard contextTask == session, var changed = context else { return false }
        change(&changed)
        if let pins { changed.pins = pins }
        context = changed
        models.forgetSections()
        if pins == nil { prewarm() }
        return true
    }

    private func typingPause(within limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while isTyping, let lastTyping, ContinuousClock.now < deadline {
            do {
                try await Task.sleep(until: min(lastTyping + Self.typingWindow, deadline), clock: .continuous)
            } catch {
                return
            }
        }
    }

    /// Decodes the prompt `next` gives the focused field beside the one in use, a few dozen tokens at a time
    /// while no suggestion request needs the engine; returns once that is done, replaced by a newer one, or
    /// skipped. Callers keep the current context, whose prompt the engine serves meanwhile, until this returns,
    /// so no keystroke waits for the new context's decode (about a second for a screenful of text). The staged
    /// prompt has new pins, which the caller takes over with the context.
    private func stage(_ next: SessionContext, besideOnly: Bool = false) async -> PromptPins? {
        contextStagings += 1
        defer { contextStagings -= 1 }
        guard let current = field, let prompt = await renewedPrompt(for: current, context: next),
              await stage(prompt, besideOnly: besideOnly) else { return nil }
        return prompt.pins
    }

    private func renewedPrompt(for snapshot: FieldSnapshot, context: SessionContext) async -> BuiltPrompt? {
        await stageablePrompt(for: snapshot, context: context, renewsPins: true)
    }

    private func stageablePrompt(for snapshot: FieldSnapshot, context: SessionContext, renewsPins: Bool) async -> BuiltPrompt? {
        guard let builder = models.builder, mayStage(snapshot) else { return nil }
        let erasures = services.memory?.erasureCount
        let prompt = await buildPrompt(for: snapshot, context: context, mode: .inline, renewsPins: renewsPins, builder: builder)
        return services.memory?.erasureCount == erasures ? prompt : nil
    }

    private func stage(_ prompt: BuiltPrompt, besideOnly: Bool = false) async -> Bool {
        let started = ContinuousClock.now
        let staged = await services.engine.stage(prompt: prompt.text, besideOnly: besideOnly)
        Self.log.info("Staged a prompt in \(Self.ms(ContinuousClock.now - started), privacy: .public) ms\(staged ? "" : ", not taken", privacy: .public)")
        return staged
    }

    private func mayStage(_ snapshot: FieldSnapshot) -> Bool {
        mayComplete(snapshot, forced: true) && preferences.completionsEnabled && !isBrieflyPaused
            && !(power.isOnBattery && preferences.batteryOnDemandOnly)
    }

    private func currentContext() async -> SessionContext {
        if let context { return context }
        guard let contextTask else { return SessionContext() }
        return await contextTask.value
    }

    private func refreshExamplesIfNeeded(for snapshot: FieldSnapshot) {
        guard context != nil, let session = contextTask, charactersSinceExamples > Self.examplesRefreshCharacters else { return }
        charactersSinceExamples = 0
        let limit = Self.exampleLimits[preferences.personalizationStrength]
        Task { [weak self, memory = services.memory, key = recorder.key] in
            let erasures = memory?.erasureCount ?? 0
            let examples = await ContextRequest.examples(for: snapshot, limit: limit, excluding: key, memory: memory)
            guard let self, self.contextTask == session, var next = self.context,
                  next.examples != examples || next.erasureCount != erasures else { return }
            next.examples = examples
            next.erasureCount = erasures
            let swapped = await self.swapIn(next, session: session) {
                $0.examples = memory?.erasureCount ?? 0 == erasures ? examples : []
                $0.erasureCount = erasures
            }
            guard swapped else { return }
            Self.log.info("Swapped in \(examples.count, privacy: .public) refreshed examples")
        }
    }

    private func bias(for language: String?) async -> TokenBias? {
        let strength = Self.biasStrengths[preferences.personalizationStrength]
        guard strength > 0, let memory = services.memory else { return nil }
        let loaded = await Task.detached {
            do {
                return try memory.followers(language: language, limit: 8)
            } catch {
                Self.log.error("Loading word preferences failed: \(error.localizedDescription, privacy: .public)")
                return [:]
            }
        }.value
        return loaded.isEmpty ? nil : TokenBias(followers: loaded, strength: strength)
    }

    // MARK: Showing suggestions

    private func present(_ phrases: [Phrase], from snapshot: FieldSnapshot, kind: ActiveSuggestion.Kind) {
        let signpost = Self.signposter.beginInterval("Present")
        defer { Self.signposter.endInterval("Present", signpost) }
        let candidates = phrases.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let current = field, current.id == snapshot.id, !candidates.isEmpty, emoji == nil, !editedSinceRead,
              Self.restOfLine(current.textAfter) == Self.restOfLine(snapshot.textAfter) else { return }
        if case .typos = suggestion?.kind { return }
        let textBefore = current.textBefore + typedSinceRead
        let fresh = ActiveSuggestion(fieldID: snapshot.id, anchor: snapshot.textBefore, candidates: candidates, kind: kind)
        guard var next = fresh.advanced(to: textBefore) else { return }
        if kind == .completion, let shown = suggestion, shown.kind == .completion, let aligned = shown.advanced(to: textBefore) {
            next = aligned.merged(with: next)
        }
        guard next != suggestion else { return }
        // Until the field reports the typed text the caret position is stale; the read that follows shows it.
        // Meanwhile the text on screen stays, so an accept inserts only what the user saw.
        if !typedSinceRead.isEmpty, let shown = suggestion?.advanced(to: textBefore), shown.isDrawn, shown.text != next.text {
            deferred = next
            return
        }
        if let shown = suggestion, shown.text == next.text, shown.anchor == next.anchor {
            next.isDrawn = shown.isDrawn
            suggestion = next
            return
        }
        if !typedSinceRead.isEmpty {
            suggestion = next
            return
        }
        show(next, in: current)
    }

    private func showDraftProgress(_ partial: String, from snapshot: FieldSnapshot, generation: Int) {
        guard inFlight?.id == generation, let current = field, current.id == snapshot.id,
              current.textBefore == snapshot.textBefore, !partial.isEmpty else { return }
        show(ActiveSuggestion(fieldID: snapshot.id, anchor: snapshot.textBefore, candidates: [Phrase(partial)], kind: .draft), in: current)
    }

    private func show(_ next: ActiveSuggestion, in snapshot: FieldSnapshot) {
        acceptWatchdog?.cancel()
        acceptWatchdog = nil
        if next.kind == .completion, let suggestionsWaitUntil, ContinuousClock.now < suggestionsWaitUntil {
            suggestion = next
            suggestion?.isDrawn = false
            deferred = nil
            return
        }
        var appearance = overlay.appearance
        appearance.opacity = preferences.overlayOpacity
        overlay.appearance = appearance
        let wraps = next.kind == .draft || (!snapshot.isMidLine && snapshot.fieldFrame.height > snapshot.caretRect.height * 2.5)
        let shown = if case .typos(let fixes) = next.kind {
            showTypos(fixes, in: snapshot)
        } else {
            overlay.show(
                next.text, for: snapshot, multiline: wraps,
                hint: preferences.showsAcceptKeyHint ? Self.hintName(acceptKey(for: snapshot)) : nil
            )
        }
        guard shown else {
            hideSuggestion()
            return
        }
        if next.kind == .completion, !next.isRest, suggestion?.isDrawn != true {
            suggestionUsed = false
            recordSuggestion(.shown, bundleID: snapshot.app.bundleID)
        }
        suggestion = next
        suggestion?.isDrawn = true
        deferred = nil
        bindSuggestionKeys(for: snapshot)
    }

    private func hideSuggestion() {
        acceptWatchdog?.cancel()
        acceptWatchdog = nil
        if case .typos = suggestion?.kind {
            overlay.hideFixPreview()
            overlay.hideMarks()
        }
        suggestion = nil
        deferred = nil
        overlay.hide()
        bindKeys([])
    }

    private func hidePicker() {
        guard emoji != nil else { return }
        emoji = nil
        overlay.hideEmojiStrip()
        bindKeys([])
    }

    private func hideAll() {
        hideSuggestion()
        hidePicker()
    }

    // MARK: Accept keys

    private func bindSuggestionKeys(for snapshot: FieldSnapshot) {
        let bindings: [(HotKey, @MainActor @Sendable () -> Void)] = [
            (preferences.acceptFullKey, { [weak self] in self?.acceptAll() }),
            (preferences.acceptWordKey, { [weak self] in self?.acceptWord() }),
            (.optionTab, { [weak self] in self?.passTab() }),
            (.escape, { [weak self] in self?.dismissOrIgnoreTypos() }),
        ]
        bindKeys(bindings, for: snapshot)
    }

    private func bindKeys(_ bindings: [(HotKey, @MainActor @Sendable () -> Void)], for snapshot: FieldSnapshot) {
        let tabAllowed = rule(for: snapshot).tabAcceptEnabled != false
        let escapeAllowed = preferences.escapeBehavior != .passToApp
        bindKeys(bindings.filter { key, _ in
            if key == .tab || key == .optionTab { return tabAllowed }
            if key == .escape { return escapeAllowed }
            return true
        })
    }

    private func bindKeys(_ bindings: [(HotKey, @MainActor @Sendable () -> Void)]) {
        shownBindings = bindings
        var bindings = bindings
        if pendingUndo != nil, preferences.escapeBehavior != .passToApp {
            bindings.removeAll { $0.0 == .escape }
            bindings.append((.escape, { [weak self] in self?.undoPending() }))
        }
        let wanted = Set(bindings.map(\.0))
        for key in registeredKeys.subtracting(wanted) {
            hotKeys.unregister(key)
        }
        for (key, action) in bindings where !hotKeys.register(key, action: { [weak self] in self?.pressed(key, action) }) {
            Self.log.error("Registering hot key \(key.keyCode) failed")
        }
        registeredKeys = wanted
    }

    /// The key that takes a suggestion or the offered fixes: the word key, unless this app keeps Tab.
    private func acceptKey(for snapshot: FieldSnapshot) -> HotKey {
        rule(for: snapshot).tabAcceptEnabled != false ? preferences.acceptWordKey : preferences.acceptFullKey
    }

    private static func hintName(_ key: HotKey) -> String {
        key.displayName.lowercased()
    }

    /// Registered keys never reach `handleKey`, so each press clears what any other key press clears there.
    /// Hot keys fire in whichever app is in front: a press there acts on the field only if that app owns it.
    private func pressed(_ key: HotKey, _ action: () -> Void) {
        if let front = tracker.keyboardFocusPID(), let field, front != field.app.pid {
            fieldAppLeft()
            TextInserter.post(key, to: front)
            return
        }
        if key != .escape { clearPendingUndo() }
        action()
    }

    private func acceptWord() {
        guard let current = suggestion, current.isDrawn, let snapshot = field else { return }
        if case .typos = current.kind {
            acceptTypos()
            return
        }
        let chunk = WordSplitter.nextChunk(
            of: current.candidates.first?.text ?? "",
            includeTrailingSpace: preferences.includeTrailingSpace,
            includeTrailingPunctuation: preferences.includeTrailingPunctuation
        )
        guard !chunk.isEmpty else { return }
        noteUsed(current, in: snapshot)
        let insertion = committingComposition(current.insertion(of: chunk), in: snapshot, after: current.anchor)
        let predicted = followInsertion(insertion, into: snapshot)
        suggestion = current.advanced(to: String(current.anchor.dropLast(insertion.replacing)) + insertion.text)
        // The ghost stays up: the inserted word lands on its own ghost letters, and the field read that
        // follows redraws the rest at the new caret.
        if suggestion == nil {
            overlay.hide()
            bindKeys([])
        }
        insert(insertion, into: snapshot, kind: .word)
        accepted(predicting: predicted)
        watchForInsertEcho()
    }

    /// An accept counts as typing, so a suggestion follows it however long the user read first. The engine
    /// starts on the text the accept produces before the field reports it, and the field is read once the
    /// insertion is posted, for apps that report it late or not at all.
    private func accepted(predicting predicted: FieldSnapshot) {
        showSuggestionsAtOnce()
        lastTyping = .now
        scheduleRefresh(after: .milliseconds(40), afterInsertion: true)
        guard suggestion == nil || !power.prefersEconomy else { return }
        requestCompletion(for: predicted, trigger: .acceptance)
    }

    /// Some apps (Chrome) drop a paste while an input method still composes the last syllable or word. Selecting
    /// that character commits it, and the insertion then replaces it.
    private func committingComposition(
        _ insertion: (text: String, replacing: Int), in snapshot: FieldSnapshot, after textBefore: String
    ) -> (text: String, replacing: Int) {
        guard insertion.replacing == 0, snapshot.kind != .terminal, typedSinceRead.isEmpty,
              InputSource.current == .inlineInputMethod, let last = textBefore.last, last.isLetter
        else { return insertion }
        return (String(last) + insertion.text, 1)
    }

    /// The field text an accept produces. Typed text only ever extends the field, so a replacing accept leaves
    /// the next read to show the field.
    private func followInsertion(_ insertion: (text: String, replacing: Int), into snapshot: FieldSnapshot) -> FieldSnapshot {
        var predicted = snapshot
        if insertion.replacing == 0 {
            typedSinceRead += insertion.text
            predicted.textBefore += typedSinceRead
        } else {
            typedSinceRead = ""
            editedSinceRead = true
            predicted.textBefore = String(snapshot.textBefore.dropLast(insertion.replacing)) + insertion.text
        }
        return predicted
    }

    /// The rest of the suggestion shows again when the field reports the inserted word. If a last read
    /// still does not show it (field limit, dropped events), the suggestion must not keep the accept keys.
    private func watchForInsertEcho() {
        guard suggestion != nil else { return }
        acceptWatchdog?.cancel()
        let pending = insertion
        acceptWatchdog = Task { [weak self, tracker] in
            await pending?.value
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            // Showing the advanced suggestion cancels this task.
            if let snapshot = await tracker.snapshot(), !Task.isCancelled { self?.handle(.changed(snapshot)) }
            guard !Task.isCancelled else { return }
            self?.hideSuggestion()
        }
    }

    private func acceptAll() {
        guard let current = suggestion, current.isDrawn, let snapshot = field else { return }
        if case .typos = current.kind {
            acceptTypos()
            return
        }
        noteUsed(current, in: snapshot)
        let insertion = committingComposition(current.insertion(of: current.text), in: snapshot, after: current.anchor)
        let predicted = followInsertion(insertion, into: snapshot)
        hideSuggestion()
        insert(insertion, into: snapshot, kind: current.kind == .draft ? .draft : .full)
        accepted(predicting: predicted)
    }

    private func dismiss() {
        hideAll()
        cancelGeneration()
        switch preferences.escapeBehavior {
        case .pauseBriefly:
            pausedUntil = .now + Self.briefPause
        case .offUntilAppSwitch:
            if let bundleID = field?.app.bundleID {
                appState.pause(bundleID: bundleID, .untilAppSwitch)
            }
        case .passToApp:
            break
        }
    }

    private func passTab() {
        guard let pid = field?.app.pid else { return }
        holdSuggestionsForPause()
        hideSuggestion()
        TextInserter.post(.tab, to: pid)
    }

    private func insert(_ insertion: (text: String, replacing: Int), into snapshot: FieldSnapshot, kind: AcceptanceEvent.Kind) {
        let text = insertion.text
        let mode: InsertionMode = text.contains(where: \.isNewline) ? .paste : rule(for: snapshot).insertionMode ?? .standard
        let pid = snapshot.app.pid
        let terminal = snapshot.kind == .terminal
        let composes = terminal && InputSource.current == .inlineInputMethod && snapshot.textBefore.last?.isLetter == true
        enqueueInsertion {
            if terminal {
                // A terminal pastes before the syllable or word still being composed, and its cursor moves on
                // Shift-Left instead of selecting.
                if composes { await TextInserter.commitComposition(in: pid) }
                await TextInserter.deleteBackward(count: insertion.replacing, in: pid)
            } else {
                await TextInserter.selectBackward(count: insertion.replacing, in: pid)
            }
            await TextInserter.insert(text, into: pid, mode: mode)
        }
        recorder.inserted(text, into: snapshot.id, after: String(snapshot.textBefore.dropLast(insertion.replacing)))
        recordAcceptance(of: text, kind: kind, bundleID: snapshot.app.bundleID)
    }

    private func enqueueInsertion(_ work: @escaping @MainActor () async -> Void) {
        let previous = insertion
        insertion = Task {
            await previous?.value
            await work()
        }
    }

    private func noteUsed(_ current: ActiveSuggestion, in snapshot: FieldSnapshot) {
        guard current.kind == .completion, !suggestionUsed else { return }
        suggestionUsed = true
        recordSuggestion(.used, bundleID: snapshot.app.bundleID)
    }

    private func countsTowardStatistics(_ bundleID: String) -> Bool {
        bundleID != Bundle.main.bundleIdentifier
    }

    private func recordSuggestion(_ outcome: SuggestionOutcome, bundleID: String) {
        guard countsTowardStatistics(bundleID), let memory = services.memory else { return }
        Task.detached {
            do {
                try memory.recordSuggestion(outcome, bundleID: bundleID)
            } catch {
                Self.log.error("Recording a suggestion count failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func recordAcceptance(of text: String, kind: AcceptanceEvent.Kind, bundleID: String) {
        guard isOnEverywhere else { return }
        guard countsTowardStatistics(bundleID) else {
            appState.practiceAcceptances.insert(kind)
            return
        }
        guard let memory = services.memory else { return }
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        let event = AcceptanceEvent(kind: kind, bundleID: bundleID, words: words, characters: text.count)
        Task.detached { [appState, services] in
            do {
                try memory.recordAcceptance(event)
            } catch {
                Self.log.error("Recording an acceptance failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            await services.statisticsDidChange(in: appState)
        }
    }

    // MARK: Typos

    /// A suggestion the user types into would hide an emoji query or a misspelled word the suggestion also holds.
    private func endsTypingThrough(_ snapshot: FieldSnapshot) -> Bool {
        guard isTyping else { return false }
        if preferences.emojiEnabled, EmojiIndex.pendingQuery(in: snapshot.textBefore) != nil { return true }
        return typoCandidates(in: snapshot) != nil
    }

    private func checkTyposIfNeeded(for snapshot: FieldSnapshot) -> Bool {
        guard let (candidates, language) = typoCandidates(in: snapshot) else { return false }
        typoCheck?.cancel()
        typoCheck = Task { [weak self] in await self?.judge(candidates, in: snapshot, language: language) }
        return true
    }

    private func typoCandidates(in snapshot: FieldSnapshot) -> (misspellings: [Misspelling], language: String?)? {
        let rule = rule(for: snapshot)
        guard rule.typoFixesEnabled != false, (rule.typoFixesEnabled ?? preferences.typoFixesEnabled) || preferences.suppressOnTypo,
              snapshot.selectedText.isEmpty, snapshot.kind != .code, snapshot.kind != .terminal,
              SpellCheck.finishesWord(snapshot.textBefore), !InputSource.isInputMethodActive else { return nil }
        let language = LanguageDetector.language(ofTextBefore: snapshot.textBefore)
        let found = preferences.sentenceTypoCheck && SpellCheck.endsSentence(snapshot.textBefore)
            ? SpellCheck.sentence(endingAt: snapshot.textBefore, language: language)
            : SpellCheck.lastWord(in: snapshot.textBefore, language: language).map { [$0] } ?? []
        let ignored = Set(preferences.ignoredTypoWords)
        let candidates = found.filter { !ignored.contains($0.word.lowercased()) }.suffix(Self.maxSentenceTypos)
        return candidates.isEmpty ? nil : (Array(candidates), language)
    }

    private func judge(_ found: [Misspelling], in snapshot: FieldSnapshot, language: String?) async {
        var fixes: [TypoFix] = []
        var automatic = true
        for (index, misspelling) in found.enumerated() {
            guard !Task.isCancelled else { return }
            if await isKnownWord(misspelling.word) { continue }
            let context = misspelling.scoringContext(
                in: snapshot.textBefore, next: found.indices.contains(index + 1) ? found[index + 1] : nil, earlierFixes: fixes
            )
            let judgment = await typoJudge.judge(
                misspelling, score: await typoScorer(for: snapshot, before: context.before, after: context.after)
            )
            guard let correction = judgment.verdict.correction else { continue }
            if case .offer = judgment.verdict { automatic = false }
            fixes.append(TypoFix(word: misspelling.word, correction: correction, distanceFromEnd: misspelling.distanceFromEnd))
        }
        guard !Task.isCancelled, let current = field, current.id == snapshot.id, current.textBefore == snapshot.textBefore,
              typedSinceRead.isEmpty, suggestion == nil else { return }
        let offers = rule(for: snapshot).typoFixesEnabled ?? preferences.typoFixesEnabled
        guard offers, !fixes.isEmpty else {
            if fixes.isEmpty || !preferences.suppressOnTypo { requestCompletion(for: snapshot) }
            return
        }
        if preferences.autoFixTypos, automatic, fixes.count == 1, let fix = fixes.first, fix.endsText(snapshot.textBefore),
           Self.autoFixLanguages.contains(language ?? "") {
            guard let latest = await tracker.snapshot(), !Task.isCancelled, latest.hasSameText(as: snapshot) else {
                Self.log.info("Typo fix skipped: the field changed")
                return
            }
            applyFixes([fix], ignoring: [fix.word], in: snapshot)
            return
        }
        let candidates = [Phrase(fixes.map(\.correction).joined(separator: " "))]
        show(ActiveSuggestion(fieldID: snapshot.id, anchor: snapshot.textBefore, candidates: candidates, kind: .typos(fixes)), in: snapshot)
    }

    private func isKnownWord(_ word: String) async -> Bool {
        guard let memory = services.memory else { return false }
        let threshold = Self.knownWordSessions
        return await Task.detached {
            do {
                return try memory.sessionCount(containing: word) >= threshold
            } catch {
                Self.log.error("Looking up a word in the writing history failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }.value
    }

    private func typoScorer(
        for snapshot: FieldSnapshot, before textBefore: String, after suffix: String
    ) async -> TypoJudge.Score? {
        guard case .ready = appState.modelStatus, let builder = models.builder else { return nil }
        var before = snapshot
        before.textBefore = textBefore
        before.textAfter = ""
        let prompt = await buildPrompt(for: before, context: await currentContext(), mode: .inline, builder: builder)
        let engine = services.engine
        let (text, partial) = (prompt.text, prompt.partialWord)
        return { candidates in try await engine.logprobs(of: candidates.map { partial + $0 + suffix }, after: text) }
    }

    /// Underlines the misspelled words and shows the text as it reads fixed, in a card below the caret's line.
    private func showTypos(_ fixes: [TypoFix], in snapshot: FieldSnapshot) -> Bool {
        clearPendingUndo()
        hideNotice()
        overlay.hide()
        var keys = [Self.hintName(acceptKey(for: snapshot))]
        if preferences.escapeBehavior != .passToApp { keys.append(Self.hintName(.escape)) }
        let preview = FixPreview(TypoFix.preview(fixes, in: snapshot.textBefore).map { FixPreview.Segment($0.text, isFix: $0.isFix) })
        guard overlay.showFixPreview(preview, keys: keys, for: snapshot) else { return false }
        mark(TypoFix.words(fixes, in: snapshot.textBefore), style: .offered, in: snapshot) { [weak self] in
            guard case .typos(let shown) = self?.suggestion?.kind else { return false }
            return shown == fixes
        }
        return true
    }

    /// Underlines `words` at once where they can be measured from the caret, then again with the field's own bounds,
    /// as long as `stillWanted` holds.
    private func mark(
        _ words: [CaretWord], style: MarkStyle, in snapshot: FieldSnapshot, fadeAfter: Duration? = nil,
        stillWanted: @escaping @MainActor () -> Bool
    ) {
        let targets = words.map { MarkTarget(word: $0.word, rect: nil, untilCaret: $0.untilCaret) }
        overlay.showMarks(targets, style: style, for: snapshot, fadeAfter: fadeAfter)
        Task { [weak self, tracker] in
            let rects = await tracker.textBounds(of: words.map(\.span), in: snapshot.id)
            guard let self, stillWanted() else { return }
            let located = zip(words, rects).map { MarkTarget(word: $0.word, rect: $1, untilCaret: $0.untilCaret) }
            overlay.showMarks(located, style: style, for: snapshot, fadeAfter: fadeAfter)
        }
    }

    private func acceptTypos() {
        guard let current = suggestion, case .typos(let fixes) = current.kind, let snapshot = field else { return }
        hideSuggestion()
        applyFixes(fixes, ignoring: [], in: snapshot)
    }

    /// Counts as typing, so the read that shows the corrected text asks for a suggestion.
    private func applyFixes(_ fixes: [TypoFix], ignoring words: [String], in snapshot: FieldSnapshot) {
        guard let edit = edit(applying: fixes, in: snapshot) else { return }
        recordAcceptance(of: fixes.map(\.correction).joined(separator: " "), kind: .typo, bundleID: snapshot.app.bundleID)
        armUndo(.typed(edit, ignoring: words), in: snapshot)
        markChanged(TypoFix.correctedWords(fixes, in: snapshot.textBefore), filled: false, endingWith: edit.corrected, in: snapshot)
        showSuggestionsAtOnce()
        lastTyping = .now
        scheduleRefresh(after: .milliseconds(40), afterInsertion: true)
    }

    private func edit(applying fixes: [TypoFix], in snapshot: FieldSnapshot) -> Proofread? {
        guard let tail = TypoFix.tail(of: snapshot.textBefore, applying: fixes) else {
            Self.log.info("Typo fix skipped: the text moved")
            return nil
        }
        let edit = Proofread(original: tail.original, corrected: tail.corrected)
        apply(edit, in: snapshot)
        recordCorrection(edit, in: snapshot)
        return edit
    }

    private func dismissOrIgnoreTypos() {
        guard case .typos(let fixes) = suggestion?.kind else {
            dismiss()
            return
        }
        fixes.forEach { preferences.ignoreTypo($0.word) }
        hideSuggestion()
    }

    // MARK: Undo

    private struct PendingUndo {
        enum Revert {
            /// Typed over the text before the caret; undoing a fix the user did not choose ignores the word from then on.
            case typed(Proofread, ignoring: [String])
            case proofread(Correction)
        }

        var id: Int
        var field: FieldID
        var page: WindowPage
        var revert: Revert
        var expiry: Task<Void, Never>

        func belongs(to snapshot: FieldSnapshot) -> Bool {
            field == snapshot.id && page.isSame(as: WindowPage(snapshot))
        }
    }

    /// Esc takes back the change while its marks show; any other key, a click or leaving the field keeps it.
    private func armUndo(_ revert: PendingUndo.Revert, in snapshot: FieldSnapshot, badge: Badge? = nil) {
        clearPendingUndo()
        undoCount += 1
        let id = undoCount
        let expiry = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.undoWindow)
            } catch {
                return
            }
            guard self?.pendingUndo?.id == id else { return }
            self?.clearPendingUndo()
        }
        pendingUndo = PendingUndo(id: id, field: snapshot.id, page: WindowPage(snapshot), revert: revert, expiry: expiry)
        bindKeys(shownBindings)
        let hint = undoHint(for: revert)
        if let badge {
            showNotice(Badge(badge.text, icon: badge.icon, hint: hint), in: snapshot, for: Self.undoWindow)
        } else if let hint {
            showNotice(Badge("Undo", icon: .undo, hint: KeyHint(hint.key)), in: snapshot, for: Self.undoWindow)
        }
    }

    private func undoHint(for revert: PendingUndo.Revert) -> KeyHint? {
        if preferences.escapeBehavior != .passToApp { return KeyHint(Self.hintName(.escape), action: "undo") }
        guard case .proofread = revert else { return nil }
        if preferences.proofreadsOnTap { return KeyHint(preferences.proofreadTapKey.displayName.lowercased(), action: "undo") }
        return KeyboardShortcuts.getShortcut(for: .proofread).map { KeyHint("\($0)", action: "undo") }
    }

    /// Underlines `words` once the change has reached the field, whose text before the caret then ends with `suffix`.
    private func markChanged(_ words: [CaretWord], filled: Bool, endingWith suffix: String? = nil, in snapshot: FieldSnapshot) {
        guard let id = pendingUndo?.id else { return }
        let landing = insertion
        Task { [weak self, tracker] in
            await landing?.value
            guard self?.pendingUndo?.id == id else { return }
            do {
                try await Task.sleep(for: Self.pasteSettle)
            } catch {
                return
            }
            guard let fresh = await tracker.snapshot(), fresh.id == snapshot.id, suffix.map { fresh.textBefore.hasSuffix($0) } ?? true,
                  let self, self.pendingUndo?.id == id else { return }
            self.mark(words, style: .changed(filled: filled), in: fresh, fadeAfter: Self.undoWindow) { [weak self] in
                self?.pendingUndo?.id == id
            }
        }
    }

    private func undoPending() {
        guard let undo = pendingUndo else { return }
        clearPendingUndo()
        switch undo.revert {
        case .typed(let edit, let ignoring):
            guard let snapshot = field, undo.belongs(to: snapshot),
                  edit.canRevert(textBefore: snapshot.textBefore + typedSinceRead, selectedText: snapshot.selectedText)
            else {
                Self.log.info("Typo fix undo skipped: the text moved")
                if let pid = field?.app.pid { TextInserter.post(.escape, to: pid) }
                return
            }
            hideAll()
            cancelGeneration()
            apply(edit.reverted, in: snapshot)
            // Not typing: the read of the restored words does not offer the same fixes again.
            lastTyping = nil
            ignoring.forEach { preferences.ignoreTypo($0) }
        case .proofread(let correction):
            guard proofreading == nil else { return }
            proofreading = Task { [weak self, tracker] in
                defer { self?.proofreading = nil }
                guard let snapshot = await tracker.snapshot(), undo.belongs(to: snapshot) else { return }
                await self?.undoProofread(correction, in: snapshot)
            }
        }
    }

    private func clearPendingUndo() {
        guard let undo = pendingUndo else { return }
        undo.expiry.cancel()
        pendingUndo = nil
        overlay.hideMarks()
        hideNotice()
        bindKeys(shownBindings)
    }

    private func prewarmProofreading(for snapshot: FieldSnapshot) {
        guard preferences.proofreadEnabled, appState.foundationModelsUnavailableReason == nil,
              lastProofreadPrewarm.map({ ContinuousClock.now - $0 > Self.proofreadPrewarmInterval }) ?? true,
              proofreadUsesAppleModel(in: snapshot) else { return }
        lastProofreadPrewarm = .now
        services.assistant.prewarm()
    }

    /// Whether a proofread in this field would get its fixes from Apple's model. An empty field goes by the user's
    /// preferred languages.
    private func proofreadUsesAppleModel(in snapshot: FieldSnapshot) -> Bool {
        let ready = if case .ready = appState.modelStatus { true } else { false }
        let languages = LanguageDetector.language(ofTextBefore: snapshot.textBefore + snapshot.textAfter).map { [$0] } ?? Locale.preferredLanguages
        return languages.contains { FixProposer(language: $0, suggestionModelReady: ready, appleModelAvailable: true) == .apple }
    }

    // MARK: Emoji

    private func showEmojiPickerIfNeeded(for snapshot: FieldSnapshot) -> Bool {
        guard preferences.emojiEnabled, let query = EmojiIndex.pendingQuery(in: snapshot.textBefore) else {
            hidePicker()
            return false
        }
        let results = EmojiIndex.shared.search(query, limit: Self.emojiChoices, recent: preferences.recentEmoji)
        guard !results.isEmpty else {
            hidePicker()
            return false
        }
        let choices = results.map { EmojiChoice(emoji: $0.emoji, name: $0.shortcode) }
        let selected = emoji.flatMap { current in
            let userChose = current.selected > 0 && current.choices.indices.contains(current.selected)
            return userChose ? choices.firstIndex { $0.emoji == current.choices[current.selected].emoji } : nil
        } ?? 0
        emoji = (query, choices, selected)
        guard showEmojiStrip(in: snapshot) else {
            hidePicker()
            return false
        }
        let pick: @MainActor @Sendable () -> Void = { [weak self] in self?.pickEmoji(self?.emoji?.selected ?? 0) }
        bindKeys([
            (preferences.acceptWordKey, pick),
            (preferences.acceptFullKey, pick),
            (.returnKey, pick),
            (.leftArrow, { [weak self] in self?.moveEmojiSelection(visually: -1) }),
            (.rightArrow, { [weak self] in self?.moveEmojiSelection(visually: 1) }),
            (.escape, { [weak self] in self?.hidePicker() }),
        ], for: snapshot)
        return true
    }

    private static let emojiChoices = 8

    private func showEmojiStrip(in snapshot: FieldSnapshot) -> Bool {
        guard let emoji, let first = emoji.query.first else { return false }
        let query = String(first) + emoji.query.dropFirst().replacingOccurrences(of: "-", with: "_")
        return overlay.showEmojiStrip(
            emoji.choices, selected: emoji.selected, query: query, key: Self.hintName(acceptKey(for: snapshot)), for: snapshot
        ) { [weak self] index in
            self?.pickEmoji(index)
        }
    }

    /// Right moves right on screen, which in right-to-left text is back toward the first choice.
    private func moveEmojiSelection(visually step: Int) {
        guard let current = emoji, let snapshot = field else { return }
        let step = snapshot.direction == .leftToRight ? step : -step
        emoji?.selected = min(max(current.selected + step, 0), current.choices.count - 1)
        _ = showEmojiStrip(in: snapshot)
    }

    private func pickEmoji(_ index: Int) {
        guard let emoji, emoji.choices.indices.contains(index), let snapshot = field else { return }
        let choice = emoji.choices[index].emoji
        let length = emoji.query.count + 1
        hidePicker()
        let pid = snapshot.app.pid
        let mode = rule(for: snapshot).insertionMode ?? .standard
        enqueueInsertion {
            await TextInserter.deleteBackward(count: length, in: pid)
            await TextInserter.insert(choice, into: pid, mode: mode)
        }
        recorder.inserted(choice, into: snapshot.id, after: String(snapshot.textBefore.dropLast(length)))
        recordAcceptance(of: choice, kind: .emoji, bundleID: snapshot.app.bundleID)
        preferences.usedEmoji(choice)
    }

    // MARK: Snippets

    private func expandSnippetIfNeeded() {
        let bundleID = field?.app.bundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard isOnEverywhere, !appState.isPaused(bundleID: bundleID) else { return }
        let engine = SnippetEngine(snippets: services.snippets.enabledSnippets)
        guard let match = engine.match(typedTail: typedTail) else { return }
        typedTail = ""
        Task { [weak self] in await self?.expand(match, engine: engine) }
    }

    private func expand(_ match: SnippetMatch, engine: SnippetEngine) async {
        do {
            try await Task.sleep(for: .milliseconds(40))
        } catch {
            return
        }
        guard let snapshot = await tracker.snapshot(), snapshot.textBefore.hasSuffix(match.snippet.trigger) else { return }
        hideAll()
        cancelGeneration()
        let assistant = services.assistant
        let surrounding = String(snapshot.textBefore.suffix(800))
        let expansion = await engine.expand(
            match.snippet,
            clipboard: SnippetEngine.usesClipboard(match.snippet) ? NSPasteboard.general.string(forType: .string) : nil,
            now: .now,
            ai: { instruction in
                do {
                    return try await assistant.fill(instruction: instruction, context: surrounding)
                } catch {
                    Self.log.error("Snippet AI fill failed: \(error.localizedDescription)")
                    return ""
                }
            }
        )
        guard let latest = await tracker.snapshot(), latest.id == snapshot.id, latest.textBefore == snapshot.textBefore else {
            Self.log.info("Snippet skipped: the field changed while expanding")
            return
        }
        let pid = snapshot.app.pid
        let mode: InsertionMode = expansion.text.contains(where: \.isNewline) ? .paste : rule(for: snapshot).insertionMode ?? .standard
        enqueueInsertion {
            await TextInserter.deleteBackward(count: match.triggerLength, in: pid)
            await TextInserter.insert(expansion.text, into: pid, mode: mode)
            await TextInserter.moveCaret(by: -expansion.cursorOffsetFromEnd, in: pid)
        }
        recorder.inserted(expansion.text, into: snapshot.id, after: String(snapshot.textBefore.dropLast(match.triggerLength)))
        recordAcceptance(of: expansion.text, kind: .snippet, bundleID: snapshot.app.bundleID)
    }

    // MARK: Shortcuts

    private func forceComplete() {
        guard isOnEverywhere else { return }
        showSuggestionsAtOnce()
        Task { [weak self, tracker] in
            guard let snapshot = await tracker.snapshot() else { return }
            self?.startOnDemand(for: snapshot, mode: .inline)
        }
    }

    private func requestDraft() {
        guard preferences.draftEnabled, isOnEverywhere else { return }
        showSuggestionsAtOnce()
        Task { [weak self, tracker] in
            guard let snapshot = await tracker.snapshot() else { return }
            self?.startOnDemand(for: snapshot, mode: .draft)
        }
    }

    private func startOnDemand(for snapshot: FieldSnapshot, mode: CompletionRequest.Mode) {
        if field?.id != snapshot.id { focusMoved(to: snapshot) }
        field = snapshot
        replaceContextOfAnotherPage(for: snapshot)
        typedSinceRead = ""
        editedSinceRead = false
        hideAll()
        // A multi-sentence draft in the middle of a line breaks the text after the caret (eval: half of mid-line rows).
        let mode: CompletionRequest.Mode = snapshot.isMidLine ? .inline : mode
        requestCompletion(for: snapshot, mode: mode, trigger: .manual)
    }

    private func presentSelectionActions() {
        guard preferences.selectionActionsEnabled else { return }
        Task { [weak self, tracker] in
            guard let self else { return }
            guard let snapshot = await tracker.snapshot(), !snapshot.selectedText.isEmpty else {
                NSSound.beep()
                return
            }
            self.showSelectionActions(for: snapshot, near: PopupAnchor.rect(for: snapshot), takesFocus: true)
        }
    }

    private func showSelectionActions(for snapshot: FieldSnapshot, near rect: CGRect, takesFocus: Bool) {
        hideAll()
        cancelGeneration()
        let surrounding = String(snapshot.textBefore.suffix(400)) + snapshot.selectedText + String(snapshot.textAfter.prefix(400))
        selectionActions.present(
            selectedText: snapshot.selectedText, near: rect, surroundingText: surrounding, takesFocus: takesFocus
        ) { [weak self] replacement in
            self?.replaceSelection(in: snapshot, with: replacement)
        }
    }

    private func selectionMoved(in snapshot: FieldSnapshot) {
        autoSelectionTask?.cancel()
        let selected = snapshot.selectedText
        if selectionActions.isPassive, selectionActions.presentedText != selected {
            selectionActions.dismiss()
        }
        if selected.isEmpty { autoShownSelection = nil }
        guard preferences.showsSelectionActionsOnSelect, preferences.selectionActionsEnabled,
              appState.foundationModelsUnavailableReason == nil,
              !selected.allSatisfy(\.isWhitespace), selected != autoShownSelection
        else { return }
        autoSelectionTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.autoSelectionDelay)
                while NSEvent.pressedMouseButtons != 0 {
                    try await Task.sleep(for: .milliseconds(50))
                }
            } catch {
                return
            }
            guard let self, let field = self.field, field.id == snapshot.id, field.selectedText == selected,
                  !self.selectionActions.isPresented
            else { return }
            self.autoShownSelection = selected
            self.showSelectionActions(for: field, near: self.pointerMovedLast ? .zero : PopupAnchor.rect(for: field), takesFocus: false)
        }
    }

    private func replaceSelection(in snapshot: FieldSnapshot, with text: String) {
        let pid = snapshot.app.pid
        if tracker.keyboardFocusPID() != pid {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
        let mode: InsertionMode = text.contains(where: \.isNewline) || text.count > 200 ? .paste : rule(for: snapshot).insertionMode ?? .standard
        enqueueInsertion {
            do {
                try await Task.sleep(for: .milliseconds(60))
            } catch {
                return
            }
            await TextInserter.insert(text, into: pid, mode: mode)
        }
        recorder.inserted(text, into: snapshot.id, after: snapshot.textBefore)
        recordAcceptance(of: text, kind: .action, bundleID: snapshot.app.bundleID)
    }

    // MARK: Proofreading

    private func modifiersChanged(_ change: ModifierChange) {
        guard !SecureInput.isEnabled else {
            proofreadTap.interrupt()
            return
        }
        proofreadTap.key = preferences.proofreadEnabled && preferences.proofreadsOnTap ? preferences.proofreadTapKey : nil
        if proofreadTap.handle(change) { proofread(byTap: true) }
    }

    /// A tap of a modifier key on its own is often not meant as a proofread, so it does not beep when there is
    /// nothing to proofread.
    private func proofread(byTap: Bool = false) {
        guard preferences.proofreadEnabled, proofreading == nil else { return }
        let pending = pendingUndo
        proofreading = Task { [weak self, tracker] in
            defer { self?.proofreading = nil }
            guard let snapshot = await tracker.snapshot() else {
                if !byTap { NSSound.beep() }
                return
            }
            await self?.proofread(snapshot, byTap: byTap, pending: pending)
        }
    }

    private func isProofreadShortcut(_ key: HotKey) -> Bool {
        guard let shortcut = KeyboardShortcuts.getShortcut(for: .proofread) else { return false }
        return key == HotKey(keyCode: UInt16(shortcut.carbonKeyCode), modifierFlags: shortcut.modifiers)
    }

    /// The same trigger again, while the last proofread's marks show, takes it back. `pending` is the undo armed when
    /// the trigger came, before the field read.
    private func proofread(_ snapshot: FieldSnapshot, byTap: Bool, pending: PendingUndo?) async {
        if let pending, pending.id == pendingUndo?.id, pending.belongs(to: snapshot), case .proofread(let correction) = pending.revert {
            clearPendingUndo()
            await undoProofread(correction, in: snapshot)
            return
        }
        clearPendingUndo()
        if field?.id != snapshot.id { focusMoved(to: snapshot) }
        field = snapshot
        replaceContextOfAnotherPage(for: snapshot)
        lastTyping = nil
        hideAll()
        cancelGeneration()
        guard let scope = CorrectionScope.resolve(
            textBefore: snapshot.textBefore, textAfter: snapshot.textAfter, selectedText: snapshot.selectedText,
            limit: snapshot.selectedText.isEmpty ? Self.proofreadAroundCaretLimit : Self.proofreadSelectionLimit, cutBefore: snapshot.textBeforeIsCut,
            cutAfter: snapshot.textAfterIsCut
        ) else {
            showNotice(Badge("Select less text", icon: .alert), in: snapshot)
            return
        }
        guard scope.text.contains(where: \.isLetter) else {
            if !byTap { NSSound.beep() }
            return
        }
        let language = LanguageDetector.language(ofTextBefore: scope.text)
        let score = await correctionScorer()
        let proposer = FixProposer(
            language: language, suggestionModelReady: score != nil, appleModelAvailable: appState.foundationModelsUnavailableReason == nil
        )
        let propose: Corrector.Propose? = switch proposer {
        case .suggestionModel(let proofreader): exampleProposer(proofreader, sentenceStart: scope.sentenceStart)
        case .apple: appleProposer()
        case .none: nil
        }
        guard propose != nil || score != nil else {
            showNotice(Badge("Download a model first", icon: .alert), in: snapshot)
            return
        }
        showNotice(.busy, in: snapshot, for: nil)
        let outcome: Corrector.Outcome
        isProofreadPending = true
        defer { isProofreadPending = false }
        do {
            outcome = try await Corrector().corrections(
                in: scope.text, language: language, propose: propose, score: score,
                ignoredWords: Set(preferences.ignoredTypoWords), isKnownWord: { [weak self] word in await self?.isKnownWord(word) ?? false },
                proposesFirst: proposer.runsOnTheScoringModel, sentenceStart: scope.sentenceStart
            )
        } catch is CancellationError {
            hideNotice()
            return
        } catch {
            Self.log.error("Proofreading failed: \(error.localizedDescription, privacy: .public)")
            showNotice(Badge("Proofread failed", icon: .alert), in: snapshot)
            return
        }
        guard let latest = await unchanged(snapshot) else { return }
        if let error = outcome.proposerError {
            Self.log.info("Proofread without a rewrite to propose edits: \(error.localizedDescription, privacy: .public)")
        }
        Self.log.info("Proofread \(scope.text.count, privacy: .public) characters\(scope.isSelection ? " (selection)" : "", privacy: .public) with \(proposer.description, privacy: .public): \(outcome.edits.count, privacy: .public) edits; \(outcome.counts.description, privacy: .public)")
        guard !outcome.edits.isEmpty else {
            let failed = score == nil && outcome.proposerError != nil
            showNotice(failed ? Badge("Proofread failed", icon: .alert) : Badge("No errors", icon: .check), in: latest)
            return
        }
        guard await keysReleased(in: latest), await unchanged(latest) != nil else { return }
        isProofreadPending = false
        let correction = Correction(scope: scope, edits: outcome.edits)
        let applied = await perform(
            EditPlan.steps(for: outcome.edits, caret: scope.caret), on: scope.text, caret: scope.caret,
            collapsingSelection: scope.isSelection, in: latest
        )
        guard applied else { return }
        record(correction, in: latest)
        recordAcceptance(of: outcome.edits.map(\.replacement).joined(separator: " "), kind: .typo, bundleID: latest.app.bundleID)
        let after = await tracker.snapshot() ?? latest
        armUndo(.proofread(correction), in: after, badge: Badge("\(outcome.edits.count) fixed", icon: .check))
        markChanged(correction.changedWords, filled: true, in: after)
    }

    /// The field as it reads now, or nil when its text, selection or page changed or the proofread was cancelled.
    private func unchanged(_ snapshot: FieldSnapshot) async -> FieldSnapshot? {
        guard let latest = await tracker.snapshot(), !Task.isCancelled, latest.hasSameText(as: snapshot),
              WindowPage(latest).isSame(as: WindowPage(snapshot)) else {
            Self.log.info("Proofread skipped: the field changed")
            hideNotice()
            return nil
        }
        return latest
    }

    private func undoProofread(_ correction: Correction, in snapshot: FieldSnapshot) async {
        isProofreadPending = true
        defer { isProofreadPending = false }
        guard let undo = correction.undo(textBefore: snapshot.textBefore, textAfter: snapshot.textAfter, selectedText: snapshot.selectedText)
        else {
            Self.log.info("Proofread undo skipped: the text moved")
            return
        }
        hideAll()
        cancelGeneration()
        guard await keysReleased(in: snapshot), await unchanged(snapshot) != nil else { return }
        isProofreadPending = false
        guard await perform(undo.steps, on: undo.text, caret: undo.caret, collapsingSelection: false, in: snapshot) else { return }
        showNotice(Badge("Undone", icon: .undo), in: snapshot)
    }

    private func exampleProposer(_ proofreader: ExampleProofreader, sentenceStart: String) -> Corrector.Propose {
        let engine = services.engine
        return { text in
            try await proofreader.correct(text, sentenceStart: sentenceStart) { prompt, draft, maxTokens in
                try await engine.rewrite(prompt: prompt, draft: draft, maxTokens: maxTokens).text
            }
        }
    }

    private func appleProposer() -> Corrector.Propose {
        let assistant = services.assistant
        return { text in
            var output = text
            for try await partial in assistant.run(.fixGrammar, on: text) { output = partial }
            return output
        }
    }

    /// Scores raw text, without the suggestion prompt's header: edits are judged on the words alone.
    private func correctionScorer() async -> EditVerifier.Score? {
        guard case .ready = appState.modelStatus else { return nil }
        let engine = services.engine
        return { before, continuations in try await engine.logprobs(of: continuations, after: before) }
    }

    /// Marks the corrected text before the caret, from the first corrected word, as inserted, so it is not saved
    /// as writing.
    private func record(_ correction: Correction, in snapshot: FieldSnapshot) {
        guard let first = correction.edits.first, first.range.lowerBound < correction.scope.caret else { return }
        let corrected = Array(correction.corrected)
        let outside = snapshot.selectedText.isEmpty ? snapshot.textBefore.dropLast(correction.scope.caret) : Substring(snapshot.textBefore)
        recorder.inserted(
            String(corrected[first.range.lowerBound..<correction.caretAfter]), into: snapshot.id,
            after: String(outside) + String(corrected[..<first.range.lowerBound])
        )
    }

    /// Moves and selects through Accessibility where the app reports the field's text at the same offsets and the
    /// selection back as set, since arrow keys take a few milliseconds per character; otherwise with arrow keys,
    /// except in right-to-left text, where they move visually. Typed text and Accessibility travel separately, so
    /// each change must reach the caret before the next selection, and a paste must be read before the next one.
    /// Before each replacement the selection must hold the expected word, or the rest is left undone. In a
    /// terminal Shift-Left moves the cursor instead of selecting, so the word is deleted instead. A selection
    /// collapses to its end first, where the plan's caret starts. False when it stopped.
    private func perform(
        _ steps: [EditStep], on text: String, caret: Int, collapsingSelection: Bool, in snapshot: FieldSnapshot
    ) async -> Bool {
        let pid = snapshot.app.pid
        let mode = rule(for: snapshot).insertionMode ?? .standard
        let isTerminal = snapshot.kind == .terminal
        let arrowsAreSafe = snapshot.direction != .rightToLeft && !Self.hasRightToLeftLetters(text)
        let placed = EditPlayback.place(steps, in: text, caret: caret)
        let caretUTF16 = EditPlayback.utf16Offset(caret, in: text)
        let textUTF16 = text.utf16.count
        var completed = false
        enqueueInsertion { [weak self] in
            var position = caretUTF16
            var selection = isTerminal ? nil : FocusedSelection.range(in: pid)
            if collapsingSelection {
                if let range = selection, !range.isEmpty, await FocusedSelection.select(range.upperBound..<range.upperBound, in: pid) {
                    selection = range.upperBound..<range.upperBound
                } else if arrowsAreSafe {
                    await TextInserter.moveCaret(by: 1, in: pid)
                    selection = isTerminal ? nil : FocusedSelection.range(in: pid)
                } else {
                    self?.stopEditing("right-to-left text in an app that does not let its selection be set", notice: Self.rightToLeftNotice)
                    return
                }
            }
            var base = selection.flatMap { range -> Int? in
                let start = range.lowerBound - position
                guard range.isEmpty, start >= 0, FocusedSelection.text(in: start..<(start + textUTF16), of: pid) == text else { return nil }
                return start
            }
            guard base != nil || arrowsAreSafe else {
                self?.stopEditing("right-to-left text in an app that does not let its selection be set", notice: Self.rightToLeftNotice)
                return
            }
            var deleted = false
            /// True when Accessibility set the range; false when it left the caret where it was, for arrow keys.
            func select(_ range: Range<Int>) async -> Bool? {
                guard let start = base else { return false }
                if await FocusedSelection.select((start + range.lowerBound)..<(start + range.upperBound), in: pid) { return true }
                base = nil
                guard arrowsAreSafe else { return nil }
                return FocusedSelection.range(in: pid) == (start + position)..<(start + position) ? false : nil
            }
            func settle(at caret: Int, pasted: Bool) async -> Bool {
                defer { position = caret }
                guard let start = base else {
                    guard pasted else { return true }
                    do {
                        try await Task.sleep(for: Self.pasteSettle)
                        return true
                    } catch {
                        return false
                    }
                }
                return await FocusedSelection.waitForCaret(at: start + caret, in: pid)
            }
            for step in placed {
                switch step {
                case .moveCaret(let offset, let target):
                    guard let moved = await select(target..<target) else {
                        self?.stopEditing("the caret went elsewhere")
                        return
                    }
                    if !moved { await TextInserter.moveCaret(by: offset, in: pid) }
                    position = target
                case .select(let count, _, _) where isTerminal:
                    await TextInserter.deleteBackward(count: count, in: pid)
                    deleted = true
                case .select(let count, let range, let expected):
                    guard let selected = await select(range) else {
                        self?.stopEditing("the caret went elsewhere")
                        return
                    }
                    if !selected { await TextInserter.selectBackward(count: count, in: pid) }
                    guard await FocusedSelection.waitForSelectedText(expected, in: pid) else {
                        self?.stopEditing("the selection did not hold the word")
                        return
                    }
                case .insert(let replacement, let caret):
                    let pastes = replacement.contains(where: \.isNewline) || mode == .paste
                    await TextInserter.insert(replacement, into: pid, mode: pastes ? .paste : mode)
                    deleted = false
                    guard await settle(at: caret, pasted: pastes || base == nil) else {
                        self?.stopEditing("the typed text did not arrive")
                        return
                    }
                case .deleteBackward(let caret):
                    if !deleted { await TextInserter.deleteBackward(count: 1, in: pid) }
                    deleted = false
                    guard await settle(at: caret, pasted: false) else {
                        self?.stopEditing("the deletion did not arrive")
                        return
                    }
                }
            }
            completed = true
        }
        await insertion?.value
        return completed
    }

    private static func hasRightToLeftLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFF).contains($0.value)
        }
    }

    private static let rightToLeftNotice = "Can't edit right-to-left here"

    private func stopEditing(_ reason: String, notice: String = "Stopped, text changed") {
        Self.log.info("Proofread stopped: \(reason, privacy: .public)")
        if let field { showNotice(Badge(notice, icon: .alert), in: field) }
    }

    private func keysReleased(in snapshot: FieldSnapshot) async -> Bool {
        guard await TextInserter.waitForModifierRelease() else {
            guard !Task.isCancelled else {
                hideNotice()
                return false
            }
            Self.log.info("Proofread skipped: modifier keys stayed down")
            showNotice(Badge("Release keys", icon: .alert), in: snapshot)
            return false
        }
        return true
    }

    private func apply(_ proofread: Proofread, in snapshot: FieldSnapshot) {
        let pid = snapshot.app.pid
        let mode = insertionMode(for: proofread.insertion, in: snapshot)
        enqueueInsertion {
            await TextInserter.deleteBackward(count: proofread.deleteCount, in: pid)
            await TextInserter.insert(proofread.insertion, into: pid, mode: mode)
        }
    }

    private func recordCorrection(_ proofread: Proofread, in snapshot: FieldSnapshot) {
        let replacement = proofread.replacement
        recorder.inserted(
            replacement.text, into: snapshot.id, after: String(snapshot.textBefore.dropLast(replacement.deleteCount))
        )
    }

    private func insertionMode(for text: String, in snapshot: FieldSnapshot) -> InsertionMode {
        text.contains(where: \.isNewline) || text.count > 200 ? .paste : rule(for: snapshot).insertionMode ?? .standard
    }

    private func showNotice(_ badge: Badge, in snapshot: FieldSnapshot, for duration: Duration? = CompletionCoordinator.noticeDuration) {
        notice?.cancel()
        guard overlay.showBadge(badge, near: PopupAnchor.rect(for: snapshot), direction: snapshot.direction) else {
            notice = nil
            return
        }
        notice = Task { [weak self] in
            guard let duration else { return }
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            self?.hideNotice()
        }
    }

    private func hideNotice() {
        guard let notice else { return }
        notice.cancel()
        self.notice = nil
        overlay.hideBadge()
    }

    // MARK: Rules

    /// A private browser window is never learned from, whatever the app's or the site's rule says.
    private func rule(for snapshot: FieldSnapshot) -> AppRule {
        let rule = appAndSiteRule(for: snapshot)
        guard PrivateWindow.isPrivate(bundleID: snapshot.app.bundleID, appName: snapshot.app.name, title: snapshot.windowTitle)
        else { return rule }
        return PrivateWindow.rule(rule, suggests: preferences.privateWindowSuggestions)
    }

    private func appAndSiteRule(for snapshot: FieldSnapshot) -> AppRule {
        let appRule = services.appRules.effectiveRule(for: snapshot.app.bundleID)
        guard let url = snapshot.url, let host = url.host() else { return appRule }
        let key = "domain:" + Self.normalizedHost(host)
        return appRule.merged(with: BuiltInAppRules.domainRule(for: url)).merged(with: services.appRules.rule(for: key))
    }

    /// Site keys give only the user's rule: the tracker adds the built-in one, which depends on the page's URL.
    private func rule(forKey key: String) -> AppRule? {
        key.hasPrefix("domain:") ? services.appRules.rule(for: key) : services.appRules.effectiveRule(for: key)
    }

    private static func normalizedHost(_ host: String) -> String {
        let lowered = host.lowercased()
        return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
    }

    private func mayRecord(_ snapshot: FieldSnapshot) -> Bool {
        guard snapshot.app.bundleID != Bundle.main.bundleIdentifier, isOnEverywhere,
              !appState.isPaused(bundleID: snapshot.app.bundleID),
              preferences.recordWriting, rule(for: snapshot).recordWriting != false else { return false }
        switch snapshot.kind {
        case .search, .terminal, .code, .form: return false
        case .email, .chat, .document, .aiPrompt, .commitMessage, .unknown: return true
        }
    }
}
