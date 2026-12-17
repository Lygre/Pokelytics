import Foundation

/// Sort by the final team's evidence. Extra progress past the target earns no credit.
struct EditRank: Comparable {
    let gap, members, lost, fields, points: Int
    let key: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        if (lhs.gap == 0) != (rhs.gap == 0) { return lhs.gap == 0 }
        if lhs.gap != rhs.gap { return lhs.gap < rhs.gap }
        if lhs.members != rhs.members { return lhs.members < rhs.members }
        if lhs.lost != rhs.lost { return lhs.lost < rhs.lost }
        if lhs.fields != rhs.fields { return lhs.fields < rhs.fields }
        if lhs.points != rhs.points { return lhs.points > rhs.points }
        return lhs.key < rhs.key
    }
}

struct EditOption {
    let edit: MemberEdit
    let features: MemberFeatures
    let counts: [Int]
    let roles: Set<TeamRole>
    let speed: Int?
    let rank: EditRank
}

struct RankedEdits {
    let edits: [MemberEdit]
    let rank: EditRank
}
