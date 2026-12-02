import Foundation

/// One reversible change to the shapes. Applying a step gives back the step that
/// reverses it, so one type serves both undo and redo.
enum MarkupStep {
    case insert(Int, Annotation)
    case remove(Int)
    /// Swaps the shape at the index for this one.
    case swap(Int, Annotation)
}

/// The committed annotations, with the history that undo and redo walk.
struct Markup {
    private(set) var shapes: [Annotation] = []
    /// What undo reverses, newest last.
    private(set) var done: [MarkupStep] = []
    /// What redo reverses, newest last. Any new change clears it.
    private var undone: [MarkupStep] = []
    /// Counts every change, so a cache can tell its picture is stale.
    private(set) var revision: UInt64 = 0

    var isEmpty: Bool { shapes.isEmpty }
    var count: Int { shapes.count }

    /// Applies `step` and returns the step that reverses it.
    private mutating func apply(_ step: MarkupStep) -> MarkupStep {
        revision += 1
        switch step {
        case let .insert(at, shape):
            shapes.insert(shape, at: at)
            return .remove(at)
        case let .remove(at):
            return .insert(at, shapes.remove(at: at))
        case let .swap(at, shape):
            let old = shapes[at]
            shapes[at] = shape
            return .swap(at, old)
        }
    }

    /// Applies a new change, which can no longer be redone over.
    private mutating func record(_ step: MarkupStep) {
        done.append(apply(step))
        undone.removeAll()
    }

    mutating func push(_ shape: Annotation) { record(.insert(shapes.count, shape)) }

    /// Reverses the newest change; false when there is none.
    mutating func undo() -> Bool {
        guard let step = done.popLast() else { return false }
        undone.append(apply(step))
        return true
    }

    /// Reverses the change undo reversed last; false when there is none.
    mutating func redo() -> Bool {
        guard let step = undone.popLast() else { return false }
        done.append(apply(step))
        return true
    }

    mutating func clear() {
        shapes.removeAll()
        done.removeAll()
        undone.removeAll()
        revision += 1
    }

    /// Takes the shape at `at` out to edit it. Not a history step: it ends in
    /// `putBack` or `amend`.
    mutating func lift(_ at: Int) -> Annotation {
        revision += 1
        return shapes.remove(at: at)
    }

    /// Returns a lifted shape, unchanged and unrecorded.
    mutating func putBack(_ at: Int, _ shape: Annotation) {
        revision += 1
        shapes.insert(shape, at: at)
    }

    /// Ends an edit of the lifted shape `was`: `edited` takes its place, or nil
    /// deletes it. Either is one step, which undo reverses to `was`.
    mutating func amend(_ at: Int, edited: Annotation?, was: Annotation) {
        revision += 1
        if let edited {
            shapes.insert(edited, at: at)
            done.append(.swap(at, was))
        } else {
            done.append(.insert(at, was))
        }
        undone.removeAll()
    }
}

extension Markup: RandomAccessCollection {
    var startIndex: Int { shapes.startIndex }
    var endIndex: Int { shapes.endIndex }
    subscript(i: Int) -> Annotation { shapes[i] }
}
