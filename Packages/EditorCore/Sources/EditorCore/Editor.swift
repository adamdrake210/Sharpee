import Foundation
import Observation

/// Who made a change. Shown in the History popover, so AI and agent runs are labelled.
public enum Origin: Codable, Sendable, Hashable {
    case user
    case assistant(cost: Double?)      // the in-app command bar; cost in USD (NFR-007)
    case agent(name: String)           // e.g. "Claude Code" over MCP
    case recorder
}

/// A group of operations applied together. One transaction = one undo step, so an AI run of
/// fifty edits is reverted with a single ⌘Z (AI-009).
public struct Transaction: Codable, Sendable, Identifiable, Hashable {
    public var id = UUID()
    public var label: String
    public var origin: Origin
    public var ops: [EditOperation]
    public var timestamp: Date
    /// For an agent run merged from several calls (AI-009): its first label and how many calls.
    public var runLabel: String?
    public var runCalls: Int?
    /// The run it belongs to, when the caller knows it (one ⌘K request = one run).
    public var runID: UUID?
}

/// The one place every edit goes through (design doc §4.2).
///
/// `@Observable` means SwiftUI views that read `editor.project` redraw automatically when it
/// changes. `@MainActor` keeps all edits on the main thread, where the UI reads them.
@MainActor
@Observable
public final class Editor {
    public private(set) var project: Project
    /// Applied transactions, oldest first. The History popover lists these.
    public private(set) var history: [Transaction] = []
    /// Goes up by one on every change (apply, undo, redo, load). Views use it to know when
    /// cached results (resolved times, script tokens) need rebuilding.
    public private(set) var revision = 0
    /// Called after each successful transaction (e.g. to append to the audit log and autosave).
    @ObservationIgnored public var onApply: ((Transaction, Project) -> Void)?

    // Undo keeps a full copy of the project from before each transaction. Project is made of
    // value types and arrays are copy-on-write, so a copy is cheap, and undo is always exact.
    private var undoStack: [(transaction: Transaction, before: Project)] = []
    private var redoStack: [(transaction: Transaction, after: Project)] = []
    private let maxUndo = 200

    public init(project: Project) { self.project = project }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoLabel: String? { history.last?.label }

    /// Applies operations as one transaction. If any of them fails, nothing changes.
    @discardableResult
    public func apply(_ ops: [EditOperation], label: String, origin: Origin = .user) throws -> Transaction {
        try apply(ops, label: label, origin: origin, run: nil)
    }

    /// `run`: the agent run it starts (kept on the transaction and in the audit log line, so the
    /// log can tell which edits one AI run made; `SkillFeedback` reads it).
    private func apply(_ ops: [EditOperation], label: String, origin: Origin, run: UUID?) throws -> Transaction {
        let (ops, draft) = try drafted(ops)
        let tx = Transaction(label: label, origin: origin, ops: ops, timestamp: Date(), runID: run)
        undoStack.append((tx, project))
        history.append(tx)
        if undoStack.count > maxUndo { undoStack.removeFirst(); history.removeFirst() }
        redoStack.removeAll()
        project = draft
        revision += 1
        onApply?(tx, draft)
        return tx
    }

    /// Applies operations as part of an agent's run (AI-009): if the last undo step is the
    /// same agent's, from less than `window` seconds ago, these join it, so one ⌘Z reverts the
    /// whole run however many calls it took. Otherwise it's a new step. With a `run` id (known
    /// runs, like one ⌘K request), they join the last step only if it's the same run.
    @discardableResult
    public func applyAsRun(_ ops: [EditOperation], label: String, origin: Origin, run: UUID? = nil,
                           window: TimeInterval = 120) throws -> Transaction {
        let sameRun: Bool = {
            guard let last = undoStack.last, last.transaction.origin == origin, redoStack.isEmpty else { return false }
            if let run { return last.transaction.runID == run }
            return Date().timeIntervalSince(last.transaction.timestamp) < window
        }()
        guard sameRun, let last = undoStack.last else {
            return try apply(ops, label: label, origin: origin, run: run)
        }
        let (ops, draft) = try drafted(ops)
        var tx = last.transaction
        tx.ops += ops
        tx.timestamp = Date()
        // "Add logo512 + 2 more": the run's first edit and how many followed.
        let first = tx.runLabel ?? tx.label
        let calls = (tx.runCalls ?? 1) + 1
        tx.runLabel = first
        tx.runCalls = calls
        tx.label = "\(first) + \(calls - 1) more"
        undoStack[undoStack.count - 1] = (tx, last.before)
        history[history.count - 1] = tx
        project = draft
        revision += 1
        onApply?(Transaction(label: label, origin: origin, ops: ops, timestamp: tx.timestamp, runID: tx.runID), draft)
        return tx
    }

    /// Applies operations, joining the last undo step if it has the same label and was made
    /// less than `window` seconds ago (e.g. a run of arrow-key nudges: one ⌘Z puts the
    /// picture back where the run started). Otherwise it's a new step, like `apply`.
    @discardableResult
    public func applyJoining(_ ops: [EditOperation], label: String, window: TimeInterval = 1.5) throws -> Transaction {
        guard let last = undoStack.last, last.transaction.label == label, last.transaction.origin == .user,
              redoStack.isEmpty, Date().timeIntervalSince(last.transaction.timestamp) < window else {
            return try apply(ops, label: label)
        }
        let (ops, draft) = try drafted(ops)
        var tx = last.transaction
        tx.ops += ops
        tx.timestamp = Date()
        undoStack[undoStack.count - 1] = (tx, last.before)
        history[history.count - 1] = tx
        project = draft
        revision += 1
        onApply?(Transaction(label: label, origin: .user, ops: ops, timestamp: tx.timestamp), draft)
        return tx
    }

    /// The project with `ops` applied, and the operations as they'll be recorded: after an edit
    /// that cuts, items that hung from a cut word are pinned again where they were
    /// (`KeepItemsInPlace`), in the same undo step.
    private func drafted(_ ops: [EditOperation]) throws -> ([EditOperation], Project) {
        var draft = project
        for op in ops { try draft.apply(op) }
        let cut = Set(ops.compactMap(\.cutsVideo))
        guard !cut.isEmpty else { return (ops, draft) }
        let fixes = KeepItemsInPlace.operations(before: project, after: draft, videos: cut)
        for op in fixes { try draft.apply(op) }
        return (ops + fixes, draft)
    }

    /// Convenience for a single operation.
    @discardableResult
    public func apply(_ op: EditOperation, label: String, origin: Origin = .user) throws -> Transaction {
        try apply([op], label: label, origin: origin)
    }

    public func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((last.transaction, project))
        project = last.before
        history.removeLast()
        revision += 1
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((next.transaction, project))
        project = next.after
        history.append(next.transaction)
        revision += 1
    }

    /// "Revert to before this run" in the History popover: undoes everything back to and
    /// including the given transaction.
    public func revert(to id: Transaction.ID) {
        guard history.contains(where: { $0.id == id }) else { return }
        while canUndo, let last = history.last {
            undo()
            if last.id == id { break }
        }
    }

    /// Adds the result of background analysis (e.g. a finished transcript) to the project.
    ///
    /// This isn't an edit: it isn't on the undo stack and isn't in History. It's also written
    /// into every undo/redo snapshot, so undoing an earlier edit never takes the transcript
    /// away again.
    public func addAnalysis(_ change: (inout Project) -> Void) {
        change(&project)
        for i in undoStack.indices { change(&undoStack[i].before) }
        for i in redoStack.indices { change(&redoStack[i].after) }
        revision += 1
    }

    /// Replaces the whole project, e.g. after opening a file. Clears undo.
    public func load(_ project: Project) {
        self.project = project
        history.removeAll(); undoStack.removeAll(); redoStack.removeAll()
        revision += 1
    }
}
