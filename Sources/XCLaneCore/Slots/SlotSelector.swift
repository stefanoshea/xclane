import Foundation

public struct SlotCandidate: Sendable, Equatable {
    public let slotNumber: Int
    public let state: SlotState

    public init(slotNumber: Int, state: SlotState) {
        self.slotNumber = slotNumber
        self.state = state
    }
}

public enum SlotSelector {
    /// Orders candidate slot numbers from best to worst for the given worktree and build flavor.
    ///
    /// Tiers:
    /// - Tier 0: `state.source == worktree && state.buildFlavor == flavor` (MRU first)
    /// - Tier 1: `state.source == worktree` (different flavor — prefers matching `(scheme, configuration, destinationFamily)`, then MRU first)
    /// - Tier 2: different worktree with `state.head != nil && state.buildFlavor == flavor`, sorted by true diff count asc, then LRU asc
    /// - Tier 3: cold slot (`state.head == nil`), sorted by slot number asc
    /// - Tier 4: different worktree warm slot (`state.head != nil`) with a different flavor, sorted by true diff count asc, then LRU asc
    public static func orderSlots(
        candidates: [SlotCandidate],
        worktree: String,
        head: String? = nil,
        flavor: BuildFlavor?,
        currentDirtyPaths: Set<String>,
        diffFilesBetween: (String, String) -> Set<String>
    ) -> [Int] {
        struct RankedCandidate {
            let slotNumber: Int
            let tier: Int
            let sameCoreFlavor: Bool
            let diffCount: Int
            let usedAtEpochMs: Int64
        }

        var diffCache: [String: Set<String>] = [:]
        func gitDiff(from slotHead: String) -> Set<String> {
            guard let targetHead = head, !targetHead.isEmpty, slotHead != targetHead else {
                return []
            }
            if let cached = diffCache[slotHead] {
                return cached
            }
            let computed = diffFilesBetween(slotHead, targetHead)
            diffCache[slotHead] = computed
            return computed
        }

        func trueDiffCount(for state: SlotState) -> Int {
            var changed = currentDirtyPaths
            changed.formUnion(state.dirtyPaths)
            if let slotHead = state.head {
                changed.formUnion(gitDiff(from: slotHead))
            }
            return changed.count
        }

        let ranked: [RankedCandidate] = candidates.map { candidate in
            let state = candidate.state
            let sameWorktree = state.source == worktree
            let sameFlavor: Bool
            if let buildFlavor = state.buildFlavor, let flavor {
                sameFlavor = buildFlavor.isEquivalent(to: flavor)
            } else {
                sameFlavor = state.buildFlavor == flavor
            }
            let sameCoreFlavor = flavor != nil
                && state.buildFlavor?.scheme == flavor?.scheme
                && state.buildFlavor?.configuration == flavor?.configuration
                && state.buildFlavor?.destinationFamily == flavor?.destinationFamily
            let usedAt = state.usedAtEpochMs ?? 0

            let tier: Int
            let diffCount: Int
            if sameWorktree && sameFlavor {
                tier = 0
                diffCount = 0
            } else if sameWorktree {
                tier = 1
                diffCount = 0
            } else if state.head != nil && sameFlavor {
                tier = 2
                diffCount = trueDiffCount(for: state)
            } else if state.head == nil {
                tier = 3
                diffCount = 0
            } else {
                tier = 4
                diffCount = trueDiffCount(for: state)
            }

            return RankedCandidate(
                slotNumber: candidate.slotNumber,
                tier: tier,
                sameCoreFlavor: sameCoreFlavor,
                diffCount: diffCount,
                usedAtEpochMs: usedAt
            )
        }

        return ranked.sorted { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            switch lhs.tier {
            case 0:
                if lhs.usedAtEpochMs != rhs.usedAtEpochMs {
                    return lhs.usedAtEpochMs > rhs.usedAtEpochMs
                }
                return lhs.slotNumber < rhs.slotNumber
            case 1:
                if lhs.sameCoreFlavor != rhs.sameCoreFlavor {
                    return lhs.sameCoreFlavor
                }
                if lhs.usedAtEpochMs != rhs.usedAtEpochMs {
                    return lhs.usedAtEpochMs > rhs.usedAtEpochMs
                }
                return lhs.slotNumber < rhs.slotNumber
            case 2, 4:
                if lhs.diffCount != rhs.diffCount {
                    return lhs.diffCount < rhs.diffCount
                }
                if lhs.usedAtEpochMs != rhs.usedAtEpochMs {
                    return lhs.usedAtEpochMs < rhs.usedAtEpochMs
                }
                return lhs.slotNumber < rhs.slotNumber
            case 3:
                return lhs.slotNumber < rhs.slotNumber
            default:
                return lhs.slotNumber < rhs.slotNumber
            }
        }.map(\.slotNumber)
    }
}
