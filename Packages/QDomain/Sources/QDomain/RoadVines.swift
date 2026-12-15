// Which vines a unit's road grows (the parsley road, Qamooscheh-Android 8df2aec, bc737b8). Display only.

/// One leaf's vine, from its node towards a node of the next position. Ungrown, it is a seed bud under the leaf.
public struct RoadVine: Equatable, Sendable {
    /// The lessons the leaf stands for: one, or all of a fork collapsed into one node.
    public var skillKeys: [String]
    public var toSkillKeys: [String]
    public var grown: Bool
    /// In logical units.
    public var fromX: Double
    public var fromY: Double
    public var toX: Double
    public var toY: Double
    /// The first vine of its leaf: the only one that shows a seed while ungrown.
    public var showsSeed: Bool

    public init(
        skillKeys: [String], toSkillKeys: [String], grown: Bool,
        fromX: Double, fromY: Double, toX: Double, toY: Double, showsSeed: Bool
    ) {
        self.skillKeys = skillKeys
        self.toSkillKeys = toSkillKeys
        self.grown = grown
        self.fromX = fromX
        self.fromY = fromY
        self.toX = toX
        self.toY = toY
        self.showsSeed = showsSeed
    }
}

/// Every reached leaf with a next position gets a vine, grown once the leaf is done: one of its lessons completed, or the
/// only lesson of a position already passed (not one left stowed). A fork collapsed into one node grows a single vine,
/// however many of its lessons are finished. Unreached positions get none, and vines never leave the unit.
public func roadVines(_ positions: [PathPosition], layout: RowsLayout) -> [RoadVine] {
    var nodes: [Int: [RowNode]] = [:]
    for node in layout.nodes where node.kind == .skill {
        guard let index = node.positionIndex else { continue }
        nodes[index, default: []].append(node)
    }

    var result: [RoadVine] = []
    if positions.count < 2 { return result }
    for index in 0..<(positions.count - 1) {
        let position = positions[index]
        let next = positions[index + 1]
        if position.status == .locked { continue }
        let sources = nodes[index] ?? []
        let targets = nodes[index + 1] ?? []
        // One node standing for several lessons: a collapsed fork.
        let collapsed = sources.count == 1 && position.skills.count > 1
        for source in sources {
            let skills: [PathSkill]
            if collapsed {
                skills = position.skills
            } else {
                let skillIndex = source.skillIndex ?? 0
                guard position.skills.indices.contains(skillIndex) else { continue }
                skills = [position.skills[skillIndex]]
            }
            let passedAlone = position.skills.count == 1 && position.status == .unlocked && !position.skills[0].stowed
            let grown = skills.contains(where: { $0.completed }) || passedAlone
            for (targetIndex, target) in targets.enumerated() {
                let into: [PathSkill]
                if targets.count == 1 {
                    into = next.skills
                } else {
                    let skillIndex = target.skillIndex ?? 0
                    into = next.skills.indices.contains(skillIndex) ? [next.skills[skillIndex]] : []
                }
                result.append(RoadVine(
                    skillKeys: skills.map { $0.skillKey },
                    toSkillKeys: into.map { $0.skillKey },
                    grown: grown,
                    fromX: source.x, fromY: source.y, toX: target.x, toY: target.y,
                    showsSeed: targetIndex == 0))
            }
        }
    }
    return result
}
