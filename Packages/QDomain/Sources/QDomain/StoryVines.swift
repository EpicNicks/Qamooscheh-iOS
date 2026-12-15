// The vines that take the road to its stories and listening lessons (the parsley road, Qamooscheh-Android 8df2aec).
// Display only.

public enum StoryVineKind: Equatable, Sendable {
    /// Sideways from the road to a story.
    case spur
    /// Down to the first lesson, past the stories that come before it.
    case head
    /// Down from the last lesson to the stories that come after it.
    case tail
}

/// Grown once what it leads to is reached. `storyKeys` are the stories it serves, for animating the ones just opened.
public struct StoryVine: Equatable, Sendable {
    public var kind: StoryVineKind
    public var storyKeys: [String]
    public var grown: Bool
    /// In logical units.
    public var fromX: Double
    public var fromY: Double
    public var toX: Double
    public var toY: Double

    public init(kind: StoryVineKind, storyKeys: [String], grown: Bool, fromX: Double, fromY: Double, toX: Double, toY: Double) {
        self.kind = kind
        self.storyKeys = storyKeys
        self.grown = grown
        self.fromX = fromX
        self.fromY = fromY
        self.toX = toX
        self.toY = toY
    }
}

/// A spur per story, plus the stretch of road past either end of the lessons that `roadVines` (lesson to lesson) does
/// not cover. `rows` are `buildRoadRows(unit)`, `positions` the unit's standard positions, and `layout` is laid out from
/// the rows. A story counts as reached when its `roadStatus` is not locked.
public func storyVines(_ rows: [RoadRow], positions: [PathPosition], layout: RowsLayout) -> [StoryVine] {
    var junctions: [Int: RowNode] = [:]
    var ends: [Int: RowNode] = [:]
    for node in layout.nodes {
        if node.kind == .junction { junctions[node.rowIndex] = node }
        if node.kind == .side { ends[node.rowIndex] = node }
    }
    func reached(_ skill: PathSkill) -> Bool { skill.roadStatus != .locked }
    func story(_ row: RoadRow) -> PathSkill? {
        if case let .side(skill, _) = row { return skill }
        return nil
    }

    var result: [StoryVine] = []
    for (index, row) in rows.enumerated() {
        guard let skill = story(row), let from = junctions[index], let to = ends[index] else { continue }
        result.append(StoryVine(
            kind: .spur, storyKeys: [skill.skillKey], grown: reached(skill),
            fromX: from.x, fromY: from.y, toX: to.x, toY: to.y))
    }

    guard let first = rows.firstIndex(where: { !$0.isSide }),
          let last = rows.lastIndex(where: { !$0.isSide })
    else { return result }
    let lessons = layout.nodes.filter { $0.kind == .skill }
    guard let firstLesson = lessons.first, let lastLesson = lessons.last else { return result }

    if first > 0, let from = junctions[0] {
        let stories = rows[0..<first].compactMap(story)
        let grown = (positions.first?.status ?? .locked) != .locked
        result.append(StoryVine(
            kind: .head, storyKeys: stories.map { $0.skillKey }, grown: grown,
            fromX: from.x, fromY: from.y, toX: from.x, toY: firstLesson.y))
    }
    if last < rows.count - 1, let to = junctions[rows.count - 1] {
        let stories = rows[(last + 1)...].compactMap(story)
        result.append(StoryVine(
            kind: .tail, storyKeys: stories.map { $0.skillKey }, grown: stories.contains(where: reached),
            fromX: to.x, fromY: lastLesson.y, toX: to.x, toY: to.y))
    }
    return result
}
