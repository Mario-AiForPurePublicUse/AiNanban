import Foundation
import Observation
import OSLog

/// What a read action found. Shown to the owner once and not stored: results can be private.
enum ActionResult: Equatable, Sendable {
    case contacts([ContactMatch])
    case events([CalendarEventSummary])
    case slots([DateInterval])
    case reminders([ReminderSummary])
    case memory([MemoryEntry])
    case message(String)
}

enum ProposalOutcome: Equatable {
    /// The action was recorded. Its state says whether it ran, is waiting for approval, or was refused.
    case recorded(ActionRecord)
    /// An identical action already exists, so nothing new was created.
    case duplicate(ActionRecord)
    /// Something is ambiguous. Ask the owner.
    case needsClarification(String)
    case rejected(String)
}

/// Runs secretary actions through one pipeline: validate, gather facts, decide, record, ask or run,
/// recheck, run, verify. Every step that changes anything is saved first.
///
/// The language model appears nowhere in this file. It proposes a `ToolRequest`; everything after
/// that is deterministic code, so a persuasive caller or a confused model cannot widen what happens.
@MainActor @Observable
final class ActionCenter {
    private let ledger: PersistedValue<ActionLedger>
    private let services: SecretaryServices
    private let commitments: CommitmentStore
    private let memory: MemoryStore
    private let preferences: @MainActor () -> SecretaryPreferences
    private let account: @MainActor () -> (isAuthenticated: Bool, key: String?)
    private let timeZone: @MainActor () -> TimeZone
    private let clock: @MainActor () -> Date
    private let approvalLifetime: TimeInterval
    @ObservationIgnored private static let logger = Logger(subsystem: "com.ainanban.AiNanBan", category: "actions")

    /// What read actions returned, kept in memory only.
    private(set) var results: [UUID: ActionResult] = [:]

    init(
        directory: URL = LocalStorage.directory,
        services: SecretaryServices,
        commitments: CommitmentStore,
        memory: MemoryStore,
        preferences: @escaping @MainActor () -> SecretaryPreferences,
        account: @escaping @MainActor () -> (isAuthenticated: Bool, key: String?),
        timeZone: @escaping @MainActor () -> TimeZone = { .current },
        clock: @escaping @MainActor () -> Date = { .now },
        approvalLifetime: TimeInterval = 15 * 60
    ) {
        // Durability matters more than speed here: the record must be on disk before an action runs.
        ledger = PersistedValue(fileName: "actions.json", defaultValue: ActionLedger(), directory: directory)
        self.services = services
        self.commitments = commitments
        self.memory = memory
        self.preferences = preferences
        self.account = account
        self.timeZone = timeZone
        self.clock = clock
        self.approvalLifetime = approvalLifetime
    }

    // MARK: Reading

    var isDemonstration: Bool { services.isDemonstration }
    /// The owner's time zone, for showing times.
    var displayTimeZone: TimeZone { timeZone() }
    var loadError: String? { ledger.loadError }

    /// This account's actions, newest first.
    var records: [ActionRecord] {
        guard let key = account().key else { return [] }
        return ledger.value.actions.filter { $0.accountKey == key }.sorted { $0.createdAt > $1.createdAt }
    }

    func record(_ id: UUID) -> ActionRecord? { records.first { $0.id == id } }

    func approval(for action: ActionRecord) -> ApprovalRecord? {
        guard let id = action.approvalID else { return nil }
        return ledger.value.approvals.first { $0.id == id }
    }

    /// Actions waiting for the owner, whose approval has not expired.
    var pending: [ActionRecord] {
        records.filter { record in
            record.state == .awaitingApproval && (approval(for: record).map { $0.status == .pending && $0.expiresAt > clock() } ?? false)
        }
    }

    @discardableResult
    func adopt(accountKey: String) throws -> AccountAdoption { try ledger.adopt(accountKey: accountKey) }

    // MARK: Proposing

    /// Validates a model's tool request, decides, and either runs it, asks for approval, or refuses.
    func propose(_ request: ToolRequest, origin: RequestOrigin, requestID: UUID, requestText: String) async -> ProposalOutcome {
        let (authenticated, key) = account()
        guard authenticated, let key else { return .rejected("Sign in first.") }
        expireStale()

        let context = ValidationContext(now: clock(), timeZone: timeZone())
        var action: ProposedAction
        switch ActionValidator.validate(request, context: context) {
        case let .valid(valid): action = valid
        case let .clarify(question): return .needsClarification(question)
        case let .rejected(reason): return .rejected(reason)
        }

        switch await resolveContact(in: action) {
        case let .resolved(updated): action = updated
        case let .ambiguous(question): return .needsClarification(question)
        }

        let digest = action.digest
        if !action.kind.isRead, let existing = duplicate(of: digest, key: key) { return .duplicate(existing) }

        let facts = await gatherFacts(for: action)
        let decision = PermissionEngine.decide(action, origin: origin, context: permissionContext(facts))

        let now = clock()
        var record = ActionRecord(
            id: UUID(), accountKey: key, requestID: requestID, requestText: String(requestText.prefix(200)), origin: origin,
            isDemonstration: services.isDemonstration, action: action, digest: digest, decision: DecisionRecord(decision),
            state: .proposed, createdAt: now, updatedAt: now,
            history: [ActionHistoryEntry(state: .proposed, at: now, note: "Proposed")]
        )
        ledger.value.actions.append(record)

        switch decision {
        case let .denied(reason):
            _ = move(record.id, to: .denied, note: reason.code) { $0.followUp = reason.text }
        case let .requiresApproval(reason):
            let approval = makeApproval(for: record, facts: facts)
            ledger.value.approvals.append(approval)
            _ = move(record.id, to: .awaitingApproval, note: reason.code) { $0.approvalID = approval.id; $0.followUp = reason.text }
        case let .allowed(reason):
            _ = move(record.id, to: .approved, note: reason.code)
            await execute(record.id)
        }
        record = self.record(record.id) ?? record
        return .recorded(record)
    }

    // MARK: Owner decisions

    /// The owner approved the exact action shown. `digest` is the digest on the card they saw, so an
    /// approval can never apply to parameters other than the ones they read.
    @discardableResult
    func approve(actionID: UUID, digest: String) async -> ActionRecord? {
        expireStale()
        guard let record = record(actionID), record.state == .awaitingApproval,
              let approval = approval(for: record), approval.status == .pending else { return self.record(actionID) }

        guard record.digest == digest, approval.parametersDigest == digest else {
            return reject(record, approval: approval, status: .revoked, note: "The action changed after it was shown. Review it again.")
        }
        guard approval.accountKey == account().key, account().isAuthenticated else {
            return reject(record, approval: approval, status: .revoked, note: "This approval belongs to a different account or session.")
        }
        guard approval.expiresAt > clock() else {
            return reject(record, approval: approval, status: .expired, note: "The approval expired. Ask me again.")
        }
        let facts = await gatherFacts(for: record.action, excluding: record.id)
        guard approval.permissionVersion == permissionVersion(facts) else {
            return reject(record, approval: approval, status: .revoked, note: "Your permissions changed after you were asked. Ask me again.")
        }
        // The same card tapped twice: the second tap finds the state already moved on and does nothing.
        guard self.record(actionID)?.state == .awaitingApproval else { return self.record(actionID) }

        updateApproval(approval.id) { $0.status = .approved; $0.decidedAt = clock() }
        _ = move(actionID, to: .approved, note: "Approved by the owner")
        await execute(actionID)
        return self.record(actionID)
    }

    func decline(actionID: UUID) {
        guard let record = record(actionID), record.state == .awaitingApproval else { return }
        if let approval = approval(for: record) { updateApproval(approval.id) { $0.status = .declined; $0.decidedAt = clock() } }
        _ = move(actionID, to: .denied, note: "Declined by the owner") { $0.followUp = nil }
    }

    func cancel(actionID: UUID) {
        guard let record = record(actionID), !record.state.isTerminal, record.state != .executing else { return }
        if let approval = approval(for: record), approval.status == .pending {
            updateApproval(approval.id) { $0.status = .revoked; $0.decidedAt = clock() }
        }
        _ = move(actionID, to: .cancelled, note: "Cancelled by the owner")
    }

    /// Asks iOS for the access an action needs. Never grants anything itself.
    func requestAccess(for kind: ActionKind) async -> Bool {
        do {
            switch kind {
            case .readCalendar, .checkAvailability: return try await services.calendar.requestAccess(full: true)
            case .createEvent: return try await services.calendar.requestAccess(full: false)
            case .readReminders, .createReminder: return try await services.reminders.requestAccess()
            case .searchContacts: return try await services.contacts.requestAccess()
            default: return true
            }
        } catch {
            Self.logger.error("Access request failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Marks approvals that ran out of time and cancels what was waiting on them.
    func expireStale() {
        let now = clock()
        for approval in ledger.value.approvals where approval.status == .pending && approval.expiresAt <= now {
            updateApproval(approval.id) { $0.status = .expired; $0.decidedAt = now }
            if let record = ledger.value.actions.first(where: { $0.approvalID == approval.id }), record.state == .awaitingApproval {
                _ = move(record.id, to: .cancelled, note: "Approval expired") { $0.followUp = "This approval expired. Ask me again if you still want it." }
            }
        }
    }

    // MARK: Executing

    private func execute(_ id: UUID) async {
        guard let record = record(id), record.state == .approved else { return }
        let (authenticated, key) = account()
        guard authenticated, key == record.accountKey else {
            _ = move(id, to: .cancelled, note: "The account changed before this ran") { $0.followUp = "Nothing was done." }
            return
        }

        // Recheck everything that could have changed since the decision.
        let facts = await gatherFacts(for: record.action, excluding: id)
        let origin: RequestOrigin = record.approvalID != nil ? .ownerTyped : record.origin
        let decision = PermissionEngine.decide(record.action, origin: origin, context: permissionContext(facts))
        guard self.record(id)?.state == .approved else { return }

        switch decision {
        case let .denied(reason):
            _ = move(id, to: .denied, note: "Rechecked before running: \(reason.code)") { $0.followUp = reason.text }
            return
        case let .requiresApproval(reason):
            let approved = record.approvalID.flatMap { id in ledger.value.approvals.first { $0.id == id } }
            let conflictsGrew = (approved.map { facts.conflictCount > $0.conflictsAtCreation } ?? false)
            if approved == nil || conflictsGrew {
                // A policy approval no longer holds, or something new appeared that the owner was not told about.
                if let approved { updateApproval(approved.id) { $0.status = .superseded; $0.decidedAt = clock() } }
                let fresh = makeApproval(for: record, facts: facts)
                ledger.value.approvals.append(fresh)
                _ = move(id, to: .awaitingApproval, note: "Needs approval again: \(reason.code)") { $0.approvalID = fresh.id; $0.followUp = reason.text }
                return
            }
        case .allowed:
            break
        }

        if let approval = approval(for: record), approval.status == .approved {
            // An approval is good for one execution.
            updateApproval(approval.id) { $0.status = .consumed }
        }
        // Saved before anything outside the app is touched.
        guard move(id, to: .executing, note: "Started", mutate: { $0.attempt += 1 }) else { return }

        let outcome = await perform(record.action, actionID: id)
        guard self.record(id)?.state == .executing else { return }
        switch outcome {
        case let .succeeded(evidence, result, followUp):
            if let result { results[id] = result }
            _ = move(id, to: .completed, note: evidence.status == .verified ? "Verified" : "Done, not verified") {
                $0.evidence = evidence
                $0.followUp = followUp
            }
        case let .failed(failure):
            _ = move(id, to: .failed, note: failure.message) { $0.failure = failure; $0.followUp = "Nothing was changed. You can ask me again." }
        }
    }

    private enum Outcome {
        case succeeded(VerificationEvidence, ActionResult?, followUp: String?)
        case failed(ActionFailure)
    }

    private func perform(_ action: ProposedAction, actionID: UUID) async -> Outcome {
        let now = clock()
        let zone = timeZone()
        func evidence(_ status: VerificationEvidence.Status, _ detail: String, id: String? = nil) -> VerificationEvidence {
            VerificationEvidence(status: status, identifier: id, detail: detail, at: now)
        }
        do {
            switch action {
            case let .searchContacts(query):
                let found = try services.contacts.search(query)
                return .succeeded(evidence(.verified, "\(found.count) found"), .contacts(found), followUp: found.isEmpty ? "No contact matched “\(query)”." : nil)

            case let .readCalendar(start, end):
                let events = try services.calendar.events(from: start, to: end)
                return .succeeded(evidence(.verified, "\(events.count) events"), .events(events), followUp: nil)

            case let .checkAvailability(start, end, minutes):
                let busy = try services.calendar.events(from: start, to: end).filter(\.isBusy).map { DateInterval(start: $0.start, end: $0.end) }
                let slots = AvailabilityPlanner.freeSlots(
                    in: DateInterval(start: start, end: end), duration: TimeInterval(minutes * 60), busy: busy,
                    workingHours: preferences().workingHours, timeZone: zone, now: now
                )
                return .succeeded(evidence(.verified, "\(slots.count) free slots"), .slots(slots), followUp: slots.isEmpty ? "I couldn't find a free \(minutes)-minute slot in that range." : nil)

            case let .createEvent(p):
                return try await createEvent(p, actionID: actionID, zone: zone, now: now)

            case let .readReminders(due, list):
                let reminders = try await services.reminders.reminders(dueBefore: due, list: list)
                return .succeeded(evidence(.verified, "\(reminders.count) reminders"), .reminders(reminders), followUp: nil)

            case let .createReminder(p):
                return try await createReminder(p, actionID: actionID, zone: zone, now: now)

            case let .retrieveMemory(query):
                let found = KnowledgeRetriever.relevant(to: query, in: memory.entries)
                return .succeeded(evidence(.verified, "\(found.count) notes"), .memory(found), followUp: found.isEmpty ? "I don't have a note about “\(query)”." : nil)

            case let .proposeMemory(text, category):
                let ref = ActionMarker.text(for: actionID)
                if !memory.entries.contains(where: { ($0.source ?? "").contains(ref) }) {
                    memory.add(MemoryEntry(
                        category: category.flatMap(MemoryCategory.init(rawValue:)) ?? .background, detail: text,
                        provenance: .confirmedFromConversation, source: "From a conversation you confirmed \(ref)"
                    ))
                }
                return .succeeded(evidence(.verified, "Saved to your memory"), nil, followUp: nil)

            case .createCommitment, .requestCallback:
                guard commitments.add(from: action, actionID: actionID, now: now) != nil else {
                    return .failed(ActionFailure(stage: "saving", code: "not-trackable", message: "This kind of request can't be tracked."))
                }
                return .succeeded(evidence(.verified, "Saved in your commitments"), nil, followUp: nil)
            }
        } catch {
            let failure = (error as? ServiceError).map { service -> ActionFailure in
                switch service {
                case let .failed(stage, underlying): ActionFailure(stage: stage, code: "service-failed", message: underlying)
                case .notAuthorized: ActionFailure(stage: "checking access", code: "not-authorized", message: service.localizedDescription)
                case .notFound: ActionFailure(stage: "finding the target", code: "not-found", message: service.localizedDescription)
                case .calendarNotWritable: ActionFailure(stage: "choosing the calendar", code: "not-writable", message: service.localizedDescription)
                }
            } ?? ActionFailure(stage: "running the action", code: "unexpected", message: error.localizedDescription)
            return .failed(failure)
        }
    }

    private func createEvent(_ p: EventParameters, actionID: UUID, zone: TimeZone, now: Date) async throws -> Outcome {
        let marker = ActionMarker.text(for: actionID)
        let canRead = services.calendar.authorization.canRead
        let window = (p.start.addingTimeInterval(-86_400), p.end.addingTimeInterval(86_400))
        // If a previous attempt already created it, that is the result: never a second copy.
        if canRead, let existing = try services.calendar.events(containing: marker, from: window.0, to: window.1).first {
            return .succeeded(VerificationEvidence(status: .verified, identifier: existing.id, detail: "It was already on your calendar, so nothing was added twice.", at: now), nil, followUp: nil)
        }
        let identifier = try services.calendar.createEvent(EventDraft(
            title: p.title, start: p.start, end: p.end, isAllDay: p.isAllDay, calendarName: p.calendarName,
            location: p.location, timeZone: zone, marker: marker
        ))
        guard canRead else {
            return .succeeded(VerificationEvidence(
                status: .unverified, identifier: identifier,
                detail: "Added, but I can't read your calendar to confirm it. Check it in the Calendar app.", at: now
            ), nil, followUp: "I couldn't confirm it was saved.")
        }
        if let found = try services.calendar.event(identifier: identifier), found.title == p.title, found.start == p.start, found.end == p.end {
            return .succeeded(VerificationEvidence(status: .verified, identifier: identifier, detail: "Found on your calendar as “\(found.title)”.", at: now), nil, followUp: nil)
        }
        return .succeeded(VerificationEvidence(
            status: .unverified, identifier: identifier,
            detail: "Added, but what I read back differs from what I sent. Check it in the Calendar app.", at: now
        ), nil, followUp: "I couldn't confirm the details.")
    }

    private func createReminder(_ p: ReminderParameters, actionID: UUID, zone: TimeZone, now: Date) async throws -> Outcome {
        let marker = ActionMarker.text(for: actionID)
        if let existing = try await services.reminders.reminders(containing: marker).first {
            return .succeeded(VerificationEvidence(status: .verified, identifier: existing.id, detail: "It was already in Reminders, so nothing was added twice.", at: now), nil, followUp: nil)
        }
        let identifier = try services.reminders.createReminder(ReminderDraft(title: p.title, due: p.due, listName: p.listName, notes: p.notes, timeZone: zone, marker: marker))
        if let found = try await services.reminders.reminder(identifier: identifier), found.title == p.title {
            return .succeeded(VerificationEvidence(status: .verified, identifier: identifier, detail: "Found in Reminders as “\(found.title)”.", at: now), nil, followUp: nil)
        }
        return .succeeded(VerificationEvidence(status: .unverified, identifier: identifier, detail: "Added, but I couldn't read it back to confirm.", at: now), nil, followUp: "I couldn't confirm it was saved.")
    }

    // MARK: Recovery

    /// After a restart: anything that was running may or may not have happened. Settle it honestly,
    /// and never run it again blindly.
    func recoverInterrupted() async {
        guard account().key != nil else { return }
        // Approved, but the app stopped before it started. Running it now, possibly hours later and
        // after things have changed, would surprise the owner. It is cancelled and can be asked again.
        for record in records where record.state == .approved {
            _ = move(record.id, to: .cancelled, note: "The app stopped before this ran") { $0.followUp = "It was not run. Ask me again if you still want it." }
        }
        for record in records where record.state == .executing {
            _ = move(record.id, to: .outcomeUncertain, note: "The app stopped while this was running")
            _ = move(record.id, to: .awaitingReconciliation, note: "Checking what happened")
        }
        for record in records where record.state == .awaitingReconciliation {
            await reconcile(record.id)
        }
    }

    private func reconcile(_ id: UUID) async {
        guard let record = record(id), record.state == .awaitingReconciliation else { return }
        let now = clock()
        func finish(found: Bool, identifier: String?) {
            if found {
                _ = move(id, to: .completed, note: "Found after the restart") {
                    $0.evidence = VerificationEvidence(status: .verified, identifier: identifier, detail: "It was created before the app stopped.", at: now)
                    $0.followUp = nil
                }
            } else {
                _ = move(id, to: .failed, note: "Not found after the restart") {
                    $0.failure = ActionFailure(stage: "reconciling", code: "not-created", message: "It was not created before the app stopped.")
                    $0.followUp = "It was not created. It is safe to ask me again."
                }
            }
        }
        let marker = ActionMarker.text(for: id)
        do {
            switch record.action {
            case let .createEvent(p):
                guard services.calendar.authorization.canRead else { return needsManualCheck(id) }
                let found = try services.calendar.events(containing: marker, from: p.start.addingTimeInterval(-86_400), to: p.end.addingTimeInterval(86_400))
                finish(found: !found.isEmpty, identifier: found.first?.id)
            case .createReminder:
                guard services.reminders.authorization == .granted else { return needsManualCheck(id) }
                let found = try await services.reminders.reminders(containing: marker)
                finish(found: !found.isEmpty, identifier: found.first?.id)
            case .createCommitment, .requestCallback:
                finish(found: commitments.contains(actionID: id), identifier: nil)
            case .proposeMemory:
                finish(found: memory.entries.contains { ($0.source ?? "").contains(marker) }, identifier: nil)
            default:
                finish(found: false, identifier: nil)
            }
        } catch {
            needsManualCheck(id)
        }
    }

    private func needsManualCheck(_ id: UUID) {
        updateRecord(id) { $0.followUp = "I can't check whether this happened. Look in the Calendar or Reminders app, then tell me." }
    }

    /// The owner looked for themselves and says what happened.
    func resolveManually(actionID: UUID, happened: Bool) {
        guard let record = record(actionID), record.state == .awaitingReconciliation else { return }
        let now = clock()
        if happened {
            _ = move(actionID, to: .completed, note: "Confirmed by the owner") {
                $0.evidence = VerificationEvidence(status: .unverified, identifier: nil, detail: "You confirmed it was created.", at: now)
                $0.followUp = nil
            }
        } else {
            _ = move(actionID, to: .failed, note: "The owner says it did not happen") {
                $0.failure = ActionFailure(stage: "reconciling", code: "owner-says-no", message: "You said it was not created.")
                $0.followUp = "It is safe to ask me again."
            }
        }
    }

    // MARK: Facts and decisions

    private func permissionContext(_ facts: ActionFacts) -> PermissionContext {
        let prefs = preferences()
        return PermissionContext(
            isAuthenticated: account().isAuthenticated, authority: prefs.authority, masterSwitchOn: prefs.isActive,
            requireApproval: prefs.requireApproval, facts: facts
        )
    }

    private func permissionVersion(_ facts: ActionFacts) -> String {
        let prefs = preferences()
        return PermissionEngine.permissionVersion(authority: prefs.authority, masterSwitchOn: prefs.isActive, requireApproval: prefs.requireApproval, facts: facts)
    }

    /// Reads what is true now from the real services. The model contributes nothing here.
    /// `excluding` is the action itself when it is being rechecked: an event it already created is not a conflict.
    private func gatherFacts(for action: ProposedAction, excluding actionID: UUID? = nil) async -> ActionFacts {
        var facts = ActionFacts(
            calendar: services.calendar.authorization, reminders: services.reminders.authorization, contacts: services.contacts.authorization
        )
        guard case let .createEvent(p) = action else { return facts }
        facts.withinWorkingHours = AvailabilityPlanner.isWithinWorkingHours(start: p.start, end: p.end, hours: preferences().workingHours, timeZone: timeZone())
        if let name = p.calendarName, let calendars = try? services.calendar.calendars(), !calendars.isEmpty {
            facts.targetCalendarWritable = calendars.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }?.allowsModifications ?? false
        }
        if facts.calendar.canRead, let events = try? services.calendar.events(from: p.start, to: p.end) {
            var own = Set<String>()
            if let actionID {
                let marker = ActionMarker.text(for: actionID)
                own = Set((try? services.calendar.events(containing: marker, from: p.start.addingTimeInterval(-86_400), to: p.end.addingTimeInterval(86_400)))?.map(\.id) ?? [])
            }
            let clashes = AvailabilityPlanner.conflicts(start: p.start, end: p.end, in: events).filter { !own.contains($0.id) }
            facts.availability = clashes.isEmpty ? .free : .conflicts(clashes.count)
        } else {
            facts.availability = .unknown
        }
        return facts
    }

    private enum ContactResolution {
        case resolved(ProposedAction)
        case ambiguous(String)
    }

    /// A commitment "with Priya" must not silently attach to the wrong Priya.
    private func resolveContact(in action: ProposedAction) async -> ContactResolution {
        guard case var .createCommitment(p) = action, let name = p.contactName, services.contacts.authorization == .granted,
              let matches = try? services.contacts.search(name) else { return .resolved(action) }
        let exact = matches.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        let candidates = exact.isEmpty ? matches : exact
        if candidates.count > 1 {
            let names = candidates.prefix(4).map(\.name).joined(separator: ", ")
            return .ambiguous("Which \(name) do you mean? I found \(names).")
        }
        if let only = candidates.first {
            p.contactName = only.name
            p.contactIdentifier = only.id
        }
        return .resolved(.createCommitment(p))
    }

    private func duplicate(of digest: String, key: String) -> ActionRecord? {
        let now = clock()
        return ledger.value.actions.first {
            $0.accountKey == key && $0.digest == digest &&
                ($0.state.isInFlight || ($0.state == .completed && now.timeIntervalSince($0.updatedAt) < 3600))
        }
    }

    private func makeApproval(for record: ActionRecord, facts: ActionFacts) -> ApprovalRecord {
        let now = clock()
        return ApprovalRecord(
            id: UUID(), actionID: record.id, accountKey: record.accountKey, requestID: record.requestID, kind: record.kind,
            parametersDigest: record.digest, summary: record.action.summary(in: timeZone()), target: target(of: record.action),
            createdAt: now, expiresAt: now.addingTimeInterval(approvalLifetime), permissionVersion: permissionVersion(facts),
            conflictsAtCreation: facts.conflictCount, status: .pending
        )
    }

    private func target(of action: ProposedAction) -> String {
        switch action {
        case let .createEvent(p): "Calendar: \(p.calendarName ?? "default calendar")"
        case let .createReminder(p): "Reminders: \(p.listName ?? "default list")"
        case .proposeMemory: "Your memory"
        case .createCommitment, .requestCallback: "Your commitments"
        default: "This device"
        }
    }

    // MARK: Persistence helpers

    /// Moves an action to a new state if that move is legal, saving the record. An illegal move is a
    /// defect: it is logged and refused rather than applied.
    @discardableResult
    private func move(_ id: UUID, to state: ActionState, note: String, mutate: ((inout ActionRecord) -> Void)? = nil) -> Bool {
        guard let index = ledger.value.actions.firstIndex(where: { $0.id == id }) else { return false }
        let current = ledger.value.actions[index].state
        guard current.canMove(to: state) else {
            Self.logger.error("Refused illegal action transition \(current.rawValue, privacy: .public) to \(state.rawValue, privacy: .public)")
            return false
        }
        var updated = ledger.value.actions[index]
        updated.state = state
        updated.updatedAt = clock()
        updated.history.append(ActionHistoryEntry(state: state, at: updated.updatedAt, note: note))
        mutate?(&updated)
        ledger.value.actions[index] = updated
        return true
    }

    private func updateRecord(_ id: UUID, _ change: (inout ActionRecord) -> Void) {
        guard let index = ledger.value.actions.firstIndex(where: { $0.id == id }) else { return }
        change(&ledger.value.actions[index])
    }

    private func updateApproval(_ id: UUID, _ change: (inout ApprovalRecord) -> Void) {
        guard let index = ledger.value.approvals.firstIndex(where: { $0.id == id }) else { return }
        change(&ledger.value.approvals[index])
    }

    /// Settles an approval that cannot be used and cancels the action waiting on it.
    private func reject(_ record: ActionRecord, approval: ApprovalRecord, status: ApprovalRecord.Status, note: String) -> ActionRecord? {
        updateApproval(approval.id) { $0.status = status; $0.decidedAt = clock() }
        _ = move(record.id, to: .cancelled, note: note) { $0.followUp = note }
        return self.record(record.id)
    }

    func erase() throws {
        results.removeAll()
        try ledger.erase()
    }
}
