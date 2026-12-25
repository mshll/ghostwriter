import Foundation
import GWCore
import Memory
import Prompting
import os

final class WritingRecorder {
    private struct Session {
        var key = UUID().uuidString
        let bundleID: String
    }

    private struct Field {
        var state: FieldWriting
        var used: Date
    }

    nonisolated private static let log = Logger.gw("WritingRecorder")
    private static let saveInterval: TimeInterval = 30
    private static let languageSampleLength = 2_000
    private static let trackedFields = 20

    var isAllowed: (FieldSnapshot) -> Bool = { _ in false }

    private let memory: MemoryStore?
    private(set) var key = ""
    /// One session per field for the app's lifetime, so returning to a field continues its session
    /// instead of storing a near-copy that would come back as an example of itself.
    private var sessions: [FieldID: Session] = [:]
    private var writing: [FieldID: Field] = [:]
    /// Fields whose text is not to be stored, and apps the user wrote in while their fields were not followed, where
    /// that goes for every field. It ends for a field once it is seen empty.
    private var leftOut: Set<FieldID> = []
    private var unfollowedApps: Set<pid_t> = []
    private var latest: FieldSnapshot?
    private var saved: (text: String, sends: Int)?
    private var lastSave = Date.distantPast
    private var saving: Task<Void, Never>?
    private var erasures: Int

    init(memory: MemoryStore?) {
        self.memory = memory
        erasures = memory?.erasureCount ?? 0
    }

    func begin(_ snapshot: FieldSnapshot) {
        finish()
        let session = sessions[snapshot.id] ?? Session(bundleID: snapshot.app.bundleID)
        sessions[snapshot.id] = session
        key = session.key
        latest = snapshot
        if writing[snapshot.id] == nil {
            writing[snapshot.id] = Field(state: FieldWriting(baseline: Self.text(of: snapshot)), used: .now)
            if leftOut.contains(snapshot.id) || unfollowedApps.contains(snapshot.id.pid) { leaveOut(snapshot.id) }
            forgetOldestField()
        } else {
            writing[snapshot.id]?.state.refocused()
            writing[snapshot.id]?.used = .now
        }
        resumeIfEmpty(snapshot)
    }

    func update(_ snapshot: FieldSnapshot) {
        guard let previous = latest, previous.id == snapshot.id else { return }
        forgetErasedWriting()
        latest = snapshot
        if !isAllowed(snapshot), Self.text(of: snapshot) != Self.text(of: previous) { leaveOut(snapshot.id) }
        if Self.isEmpty(snapshot), !Self.isEmpty(previous) {
            writing[snapshot.id]?.state.emptied(
                from: Self.text(of: previous), to: Self.text(of: snapshot), keepsMessage: isAllowed(previous)
            )
            leftOut.remove(snapshot.id)
        }
        if Date.now.timeIntervalSince(lastSave) > Self.saveInterval {
            save()
        }
    }

    func typed(_ count: Int) {
        guard let latest else { return }
        if isAllowed(latest) {
            writing[latest.id]?.state.typed(count)
        } else {
            leaveOut(latest.id)
        }
    }

    /// The user wrote in an app whose fields are not followed, so any of its fields may hold that text later.
    func wroteUnfollowed(in pid: pid_t) {
        unfollowedApps.insert(pid)
        writing.keys.filter { $0.pid == pid }.forEach(leaveOut)
    }

    /// What was saved from the field before stays as it is: a later save gets a session of its own.
    private func leaveOut(_ id: FieldID) {
        leftOut.insert(id)
        guard id == latest?.id else {
            writing[id] = nil
            sessions[id]?.key = UUID().uuidString
            return
        }
        guard writing[id]?.state.holdsUnrecordedText == false else { return }
        writing[id]?.state.typedUnrecorded()
        key = UUID().uuidString
        sessions[id]?.key = key
        saved = nil
    }

    private func resumeIfEmpty(_ snapshot: FieldSnapshot) {
        guard Self.isEmpty(snapshot), leftOut.remove(snapshot.id) != nil else { return }
        writing[snapshot.id]?.state = FieldWriting(baseline: Self.text(of: snapshot))
    }

    func inserted(_ text: String, into field: FieldID, after textBefore: String) {
        writing[field]?.state.inserted(text, after: textBefore)
    }

    func finish() {
        save()
        if let id = latest?.id, let state = writing[id]?.state, !state.hasTyped || state.holdsUnrecordedText {
            writing[id] = nil
        }
        latest = nil
    }

    /// Fields whose writing was erased still show it, so nothing more is saved from them until they are emptied.
    private func forgetErasedWriting() {
        guard let memory else { return }
        let count = memory.erasureCount
        guard count != erasures else { return }
        for (id, session) in sessions where memory.wasErased(session.bundleID, since: erasures) { leaveOut(id) }
        erasures = count
        if let latest { resumeIfEmpty(latest) }
    }

    private func forgetOldestField() {
        guard writing.count > Self.trackedFields,
              let oldest = writing.min(by: { $0.value.used < $1.value.used })?.key else { return }
        writing[oldest] = nil
    }

    private func save() {
        lastSave = .now
        forgetErasedWriting()
        guard let memory, let snapshot = latest, isAllowed(snapshot), let state = writing[snapshot.id]?.state else { return }
        let text = Self.text(of: snapshot)
        guard saved?.text != text || saved?.sends != state.sends else { return }
        saved = (text, state.sends)
        let key = key
        let erasures = erasures
        let sampleLength = Self.languageSampleLength
        let previous = saving
        let current = Task.detached {
            await previous?.value
            guard let excerpt = state.excerpt(of: text) else { return }
            let session = WritingSession(
                key: key,
                bundleID: snapshot.app.bundleID,
                domain: snapshot.url?.host(),
                fieldLabel: snapshot.label,
                text: excerpt,
                language: LanguageDetector.dominantLanguage(of: String(excerpt.suffix(sampleLength)))
            )
            do {
                try memory.upsertSession(session, unlessErasedSince: erasures, refreshesFollowers: false)
            } catch {
                Self.log.error("Saving a writing session failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        saving = current
        Task.detached(priority: .utility) {
            await current.value
            memory.refreshFollowers()
        }
    }

    private static func isEmpty(_ snapshot: FieldSnapshot) -> Bool {
        snapshot.showsWholeText && FieldWriting.isBlank(text(of: snapshot))
    }

    private static func text(of snapshot: FieldSnapshot) -> String {
        snapshot.textBefore + snapshot.selectedText + snapshot.textAfter
    }
}
