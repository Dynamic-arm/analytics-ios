import Foundation

/// Consent, the opt-out's reach and memory-only mode (see Consent and
/// Persistence): the same rules as the web and Android SDKs. Until storing
/// is allowed, IDs and the cached config live in memory (`ids`) and queued
/// events too (`persist`); `attachIDs` and `attachQueue` move them to the
/// device; denying consent removes what the SDK stored.
extension Analytics {
    /// Passes on the user's choice: `.granted` sends what was kept while
    /// pending; `.denied` drops it and removes what the SDK stored.
    public func setConsent(_ choice: Consent) {
        let was = state.withLock {
            defer {
                consent = choice
                consentGiven = true
            }
            return consent
        }
        if choice == .denied {
            idLock.withLock {
                state.withLock {
                    attached = false
                    ids = MemoryStore()
                }
            }
            sdk { self.forget() }
        } else if choice == .granted && was != .granted {
            _ = attachIDs()
            sdk {
                self.attachQueue()
                self.refreshConfig()
                self.schedule()
            }
        }
    }

    public var consentState: Consent { state.withLock { consent } }

    /// collecting: events may be made (kept in memory while consent is
    /// pending). sendable: they may leave the device.
    func collecting() -> Bool {
        !optedOut && state.withLock { consent != .denied && config?.enabled != false }
    }

    func sendable() -> Bool { collecting() && state.withLock { consent == .granted } }

    func storageAllowed() -> Bool { state.withLock { !memoryOnly && consent == .granted } }

    /// Moves the IDs to the device's storage once it is allowed, at once on
    /// the caller's thread (UserDefaults is fast), so anonymousID never hands
    /// out an ID that is replaced later: a returning user's stored anonymous
    /// ID wins over one made in memory while consent was pending. True when
    /// it attached now.
    func attachIDs() -> Bool {
        let attachedNow: Bool = idLock.withLock {
            guard !state.withLock({ attached }), storageAllowed() else { return false }
            let memory = currentIDs
            if state.withLock({ resetBeforeAttach }) {
                store.remove(Keys.user)
                store.remove(Keys.anon)
            }
            let memAnon = memory.get(Keys.anon)
            let storedAnon = store.get(Keys.anon)
            if let memAnon, let storedAnon, memAnon != storedAnon {
                state.withLock { rename = (memAnon, storedAnon) }
            } else if let memAnon {
                store.set(Keys.anon, memAnon)
            }
            if let user = memory.get(Keys.user) { store.set(Keys.user, user) }
            state.withLock {
                ids = store
                attached = true
            }
            return true
        }
        guard attachedNow else { return false }
        // The last config this device saw applies at once (a kill switch
        // works before the first request returns).
        if let cached = store.get(Keys.config), let c = RemoteConfig.parse(Data(cached.utf8)) { apply(c) }
        return true
    }

    /// On the SDK's queue: stores the events kept in memory (with the stored
    /// anonymous ID), loads earlier launches' events and runs the automatic
    /// events that were waiting for storage.
    func attachQueue() {
        guard !queueAttached, state.withLock({ attached }) else { return }
        queueAttached = true
        if let pair = state.withLock({ rename }) {
            renameAnon(from: pair.from, to: pair.to)
            state.withLock { rename = nil }
        }
        persist = queueStore
        if !queue.isEmpty { persist.add(queue) }
        loadStored()
        let ready = state.withLock {
            defer { storageReady.removeAll() }
            return storageReady
        }
        ready.forEach { $0(store) }
    }

    func renameAnon(from original: String, to replacement: String) {
        let pairs = [
            ("\"anonymous_id\":\"\(original)\"", "\"anonymous_id\":\"\(replacement)\""),
            ("\"previous_id\":\"\(original)\"", "\"previous_id\":\"\(replacement)\""),
        ]
        queue = queue.map { e in
            guard var text = String(bytes: e.json, encoding: .utf8) else { return e }
            for (a, b) in pairs { text = text.replacingOccurrences(of: a, with: b) }
            return QueuedEvent(id: e.id, json: Data(text.utf8), name: e.name)
        }
    }

    /// Drops the queue and everything the SDK stored, then goes on in memory
    /// (consent denied). On the SDK's queue.
    func forget() {
        dropQueue()
        clearStored()
        queueAttached = false
        state.withLock { rename = nil }
        persist = MemoryQueue()
    }

    /// Removes the IDs, the cached config, the automatic events' notes and
    /// the queue's folder (not the opt-out). Nothing is created to be removed.
    func clearStored() {
        if memoryOnly { return }
        for key in [Keys.anon, Keys.user, Keys.config, LifecycleCapture.keyBuild, LifecycleCapture.keyVersion] {
            store.remove(key)
        }
        queueStore.clear()
    }
}
