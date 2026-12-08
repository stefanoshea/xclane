import Foundation

public struct SlotCandidate: Sendable, Equatable {
    public let slotNumber: Int
    public let state: SlotState
    public let sourceMissing: Bool

    public init(slotNumber: Int, state: SlotState, sourceMissing: Bool = false) {
        self.slotNumber = slotNumber
        self.state = state
        self.sourceMissing = sourceMissing
    }
}

public struct RankedSlot: Sendable, Equatable {
    public let slotNumber: Int
    public let tier: Int
    public let state: SlotState
    public let sourceMissing: Bool

    public init(slotNumber: Int, tier: Int, state: SlotState, sourceMissing: Bool = false) {
        self.slotNumber = slotNumber
        self.tier = tier
        self.state = state
        self.sourceMissing = sourceMissing
    }
}

public enum SlotSelector {
    /// Orders candidate slot numbers from best to worst for the given worktree and build flavor.
    public static func orderSlots(
        candidates: [SlotCandidate],
        worktree: String,
        head: String? = nil,
        flavor: BuildFlavor?,
        currentDirtyPaths: Set<String>,
        diffFilesBetween: (String, String) -> Set<String>
    ) -> [Int] {
        rankSlots(
            candidates: candidates,
            worktree: worktree,
            head: head,
            flavor: flavor,
            currentDirtyPaths: currentDirtyPaths,
            diffFilesBetween: diffFilesBetween
        ).map(\.slotNumber)
    }

    /// Ranks candidate slots from best to worst with tier numbers for warm-slot wait decisions.
    ///
    /// When `flavor != nil` (`xcodebuild`):
    /// - Tier 0: `sameWorktree && sameFlavor` (MRU first)
    /// - Tier 1: `!sameWorktree && state.head != nil && sameFlavor` (diffCount asc, unowned first, LRU asc)
    /// - Tier 2: `sameWorktree && !sameFlavor && samePlatform` (`sameCoreFlavor` first, then MRU)
    /// - Tier 3: Cold slot (`state.head == nil`) or unowned synced-only slot (`isUnowned && state.buildFlavor == nil`)
    /// - Tier 4: Owned synced-only slot (`!isUnowned && state.head != nil && state.buildFlavor == nil`)
    /// - Tier 5: `sameWorktree && !sameFlavor && !samePlatform` (avoids mixing device/sim/watch products in one lane when a cold/matching lane exists)
    /// - Tier 6: Cross-worktree warm different flavor, `samePlatform` (unowned/LRU)
    /// - Tier 7: Cross-worktree warm different flavor, `!samePlatform` (unowned/LRU)
    ///
    /// When `flavor == nil` (`xclane run`):
    /// - Tier 0: `sameWorktree && state.buildFlavor == nil` (MRU)
    /// - Tier 1: `sameWorktree && state.buildFlavor != nil` (MRU)
    /// - Tier 2: `!sameWorktree && state.head != nil && state.buildFlavor == nil` (diffCount asc, unowned first, LRU asc)
    /// - Tier 3: Cold slot (`state.head == nil`)
    /// - Tier 4: Unowned warm slot (`isUnowned && state.head != nil && state.buildFlavor != nil`)
    /// - Tier 5: Active other-worktree warm slot (`!isUnowned && !sameWorktree && state.head != nil && state.buildFlavor != nil`)
    public static func rankSlots(
        candidates: [SlotCandidate],
        worktree: String,
        head: String? = nil,
        flavor: BuildFlavor?,
        currentDirtyPaths: Set<String>,
        diffFilesBetween: (String, String) -> Set<String>
    ) -> [RankedSlot] {
        struct RankedCandidate {
            let slotNumber: Int
            let tier: Int
            let state: SlotState
            let sourceMissing: Bool
            let isUnowned: Bool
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
            let isUnowned = (state.source == nil || candidate.sourceMissing)
            let sameWorktree = (!isUnowned && state.source == worktree)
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
            if let requestedFlavor = flavor {
                let samePlatform: Bool = {
                    guard let slotFamily = BuildFlavor.normalizedSDKFamily(state.buildFlavor?.destinationFamily),
                          let reqFamily = BuildFlavor.normalizedSDKFamily(requestedFlavor.destinationFamily)
                    else {
                        return true
                    }
                    return slotFamily == reqFamily
                }()
                if sameWorktree && sameFlavor {
                    tier = 0
                    diffCount = 0
                } else if !sameWorktree && state.head != nil && sameFlavor {
                    tier = 1
                    diffCount = trueDiffCount(for: state)
                } else if sameWorktree && state.buildFlavor != nil && samePlatform {
                    tier = 2
                    diffCount = 0
                } else if state.head == nil || (isUnowned && state.buildFlavor == nil) {
                    tier = 3
                    diffCount = 0
                } else if state.buildFlavor == nil {
                    tier = sameWorktree ? 2 : 4
                    diffCount = sameWorktree ? 0 : trueDiffCount(for: state)
                } else if sameWorktree {
                    // Cross-platform mismatch on same worktree (e.g. iphoneos vs iphonesimulator)
                    // yields to cold lanes (tier 3) so Build/Products does not accumulate mixed platforms.
                    tier = 5
                    diffCount = 0
                } else if samePlatform {
                    tier = 6
                    diffCount = trueDiffCount(for: state)
                } else {
                    tier = 7
                    diffCount = trueDiffCount(for: state)
                }
            } else {
                if sameWorktree && state.buildFlavor == nil {
                    tier = 0
                    diffCount = 0
                } else if sameWorktree {
                    tier = 1
                    diffCount = 0
                } else if state.head != nil && state.buildFlavor == nil {
                    tier = 2
                    diffCount = trueDiffCount(for: state)
                } else if state.head == nil {
                    tier = 3
                    diffCount = 0
                } else if isUnowned {
                    tier = 4
                    diffCount = trueDiffCount(for: state)
                } else {
                    tier = 5
                    diffCount = trueDiffCount(for: state)
                }
            }

            return RankedCandidate(
                slotNumber: candidate.slotNumber,
                tier: tier,
                state: state,
                sourceMissing: candidate.sourceMissing,
                isUnowned: isUnowned,
                sameCoreFlavor: sameCoreFlavor,
                diffCount: diffCount,
                usedAtEpochMs: usedAt
            )
        }

        func compareByMRU(_ lhs: RankedCandidate, _ rhs: RankedCandidate) -> Bool {
            if lhs.usedAtEpochMs != rhs.usedAtEpochMs {
                return lhs.usedAtEpochMs > rhs.usedAtEpochMs
            }
            return lhs.slotNumber < rhs.slotNumber
        }

        func compareByDiffAndLRU(_ lhs: RankedCandidate, _ rhs: RankedCandidate) -> Bool {
            if lhs.diffCount != rhs.diffCount {
                return lhs.diffCount < rhs.diffCount
            }
            if lhs.isUnowned != rhs.isUnowned {
                return lhs.isUnowned
            }
            if lhs.usedAtEpochMs != rhs.usedAtEpochMs {
                return lhs.usedAtEpochMs < rhs.usedAtEpochMs
            }
            return lhs.slotNumber < rhs.slotNumber
        }

        return ranked.sorted { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            switch lhs.tier {
            case 0:
                return compareByMRU(lhs, rhs)
            case 1:
                return (flavor != nil) ? compareByDiffAndLRU(lhs, rhs) : compareByMRU(lhs, rhs)
            case 2:
                if flavor != nil {
                    if lhs.sameCoreFlavor != rhs.sameCoreFlavor {
                        return lhs.sameCoreFlavor
                    }
                    return compareByMRU(lhs, rhs)
                }
                return compareByDiffAndLRU(lhs, rhs)
            case 3:
                return lhs.slotNumber < rhs.slotNumber
            case 4, 6, 7:
                return compareByDiffAndLRU(lhs, rhs)
            case 5:
                if flavor != nil {
                    return compareByMRU(lhs, rhs)
                }
                return compareByDiffAndLRU(lhs, rhs)
            default:
                return lhs.slotNumber < rhs.slotNumber
            }
        }.map {
            RankedSlot(
                slotNumber: $0.slotNumber,
                tier: $0.tier,
                state: $0.state,
                sourceMissing: $0.sourceMissing
            )
        }
    }
}
