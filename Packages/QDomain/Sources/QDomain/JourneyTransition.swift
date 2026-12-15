// What the Journey plays once, after a graded lesson completes and the learner returns to the path:
// the newly walked edges and the branches to newly opened stories grow, then the newly unlocked position plays its unlock.
// Pure: computed from a before/after snapshot of `computePathProgress`. Shared model with Android/web
// (Qamooscheh-Android #133). Nothing here is persisted; the caller plays it once and drops it.

public struct JourneyEdge: Equatable, Hashable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct JourneyTransition: Equatable, Sendable {
    public var completedSkillKey: String
    /// The connectors that just became walked, in path order, within one unit (never across a unit boundary).
    /// From a fork, only the completed branches' connectors.
    public var edges: [JourneyEdge]
    /// The skills of the newly current position (several when it is a fork).
    public var unlockedSkillKeys: [String]
    /// The stories and listening lessons the road just reached: their branches grow along with `edges`.
    public var openedStoryKeys: [String]

    public init(completedSkillKey: String, edges: [JourneyEdge], unlockedSkillKeys: [String], openedStoryKeys: [String] = []) {
        self.completedSkillKey = completedSkillKey
        self.edges = edges
        self.unlockedSkillKeys = unlockedSkillKeys
        self.openedStoryKeys = openedStoryKeys
    }
}

/// The renderer behind the transition, so a richer one (Rive) can replace the default later.
@MainActor
public protocol JourneyAnimator {
    /// Grows `edges` and the branches to the stories in `storyKeys` together.
    func drawEdges(_ edges: [JourneyEdge], storyKeys: [String]) async
    func playUnlock(_ skillKeys: [String]) async
}

/// Plays `transition` in order, or applies the end state at once (no animation) under reduce-motion.
@MainActor
public func playJourneyTransition(_ transition: JourneyTransition, animator: JourneyAnimator, reduceMotion: Bool) async {
    if reduceMotion { return }
    if !transition.edges.isEmpty || !transition.openedStoryKeys.isEmpty {
        await animator.drawEdges(transition.edges, storyKeys: transition.openedStoryKeys)
    }
    if !transition.unlockedSkillKeys.isEmpty { await animator.playUnlock(transition.unlockedSkillKeys) }
}

private func allSkills(_ path: [PathUnit]) -> [String: PathSkill] {
    var result: [String: PathSkill] = [:]
    for unit in path {
        for skill in unit.standardPositions.flatMap({ $0.skills }) + unit.otherSkills where result[skill.skillKey] == nil {
            result[skill.skillKey] = skill
        }
    }
    return result
}

/// (unit, position index) of the current position.
private func currentPosition(_ path: [PathUnit]) -> (unitKey: String, index: Int)? {
    for unit in path {
        if let index = unit.standardPositions.firstIndex(where: { $0.status == .current }) {
            return (unit.unitKey, index)
        }
    }
    return nil
}

/// An edge runs between consecutive standard positions of a unit. It counts as walked once its source position is
/// behind the cursor and its target is open; from a fork only the completed branches' edges count.
private func walkedEdges(_ path: [PathUnit]) -> [JourneyEdge] {
    var result: [JourneyEdge] = []
    for unit in path {
        let positions = unit.standardPositions
        if positions.count < 2 { continue }
        for i in 0..<(positions.count - 1) {
            let from = positions[i]
            let to = positions[i + 1]
            if from.status != .unlocked || to.status == .locked { continue }
            for a in from.skills where from.skills.count == 1 || a.completed {
                for b in to.skills { result.append(JourneyEdge(from: a.skillKey, to: b.skillKey)) }
            }
        }
    }
    return result
}

/// The side lessons (stories, listening) on the road that are not locked there, by key.
private func roadLockedSides(_ path: [PathUnit]) -> [String: Bool] {
    var result: [String: Bool] = [:]
    for unit in path {
        for skill in unit.otherSkills where skill.category.branchesOffRoad {
            result[skill.skillKey] = sidePathLocked(skill, in: unit)
        }
    }
    return result
}

/// The transition between two snapshots of the path, or nil when there is nothing to animate: the lesson was not newly
/// completed (a replay, practice, or one already done), or the cursor did not move (a passed-over fork alternate, the
/// last lesson of the course). `unlockedSkillKeys` are the lessons at the new current position, the next unit's first
/// position when a unit boundary is crossed. Edges never cross a unit boundary: each unit is its own road.
public func diffPathProgress(before: [PathUnit], after: [PathUnit], completedSkillKey: String) -> JourneyTransition? {
    let skillsBefore = allSkills(before)
    let skillsAfter = allSkills(after)
    guard let was = skillsBefore[completedSkillKey], !was.completed,
          let now = skillsAfter[completedSkillKey], now.completed
    else { return nil }

    let currentBefore = currentPosition(before)
    guard let currentAfter = currentPosition(after) else { return nil }
    if let cb = currentBefore, cb.unitKey == currentAfter.unitKey, cb.index == currentAfter.index {
        return nil
    }

    let walkedBefore = Set(walkedEdges(before))
    let edges = walkedEdges(after).filter { !walkedBefore.contains($0) }
    let unlocked = after.first(where: { $0.unitKey == currentAfter.unitKey })?
        .standardPositions[currentAfter.index].skills.map { $0.skillKey } ?? []
    let lockedBefore = roadLockedSides(before)
    var opened: [String] = []
    for unit in after {
        for skill in unit.otherSkills where skill.category.branchesOffRoad {
            if !sidePathLocked(skill, in: unit) && lockedBefore[skill.skillKey] == true { opened.append(skill.skillKey) }
        }
    }
    return JourneyTransition(completedSkillKey: completedSkillKey, edges: edges, unlockedSkillKeys: unlocked, openedStoryKeys: opened)
}
