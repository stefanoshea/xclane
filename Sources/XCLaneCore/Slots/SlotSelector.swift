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
    laneRoles: [LaneRoleConfig] = [],
    diffFilesBetween: (String, String) -> Set<String>
  ) -> [Int] {
    rankSlots(
      candidates: candidates,
      worktree: worktree,
      head: head,
      flavor: flavor,
      currentDirtyPaths: currentDirtyPaths,
      laneRoles: laneRoles,
      diffFilesBetween: diffFilesBetween
    ).map(\.slotNumber)
  }

  /// Ranks candidate slots from best to worst with tier numbers for warm-slot wait decisions.
  ///
  /// When `flavor != nil` (`xcodebuild`):
  /// - Tier 0: `sameWorktree && sameFlavor` (pinned-role match first, then MRU)
  /// - Tier 1: `!sameWorktree && state.head != nil && sameFlavor` (pinned-role match first, diffCount asc, unowned first, LRU)
  /// - Tier 2: `sameWorktree && !sameFlavor && samePlatform && sameConfiguration && sameScheme` (MRU)
  /// - Tier 3: Cold slot (`state.head == nil`) or unowned synced-only slot (pinned-role match first, then slotNumber asc)
  /// - Tier 4: Owned synced-only slot (`!isUnowned && state.head != nil && state.buildFlavor == nil`)
  /// - Tier 5: `sameWorktree && !sameFlavor && samePlatform` (different configuration/scheme; yields to cold lanes)
  /// - Tier 6: `sameWorktree && !sameFlavor && !samePlatform` (cross-platform; yields to cold lanes)
  /// - Tier 7: Cross-worktree warm different flavor, `samePlatform && sameConfiguration`
  /// - Tier 8: Cross-worktree warm different flavor, `samePlatform && !sameConfiguration` (avoids evicting Release for Debug)
  /// - Tier 9: Cross-worktree warm different flavor, `!samePlatform` (avoids evicting watchOS for iOS)
  /// - Tier 10: Reserved/sticky lane role mismatch (last resort)
  public static func rankSlots(
    candidates: [SlotCandidate],
    worktree: String,
    head: String? = nil,
    flavor: BuildFlavor?,
    currentDirtyPaths: Set<String>,
    laneRoles: [LaneRoleConfig] = [],
    diffFilesBetween: (String, String) -> Set<String>
  ) -> [RankedSlot] {
    struct RankedCandidate {
      let slotNumber: Int
      let tier: Int
      let state: SlotState
      let sourceMissing: Bool
      let isUnowned: Bool
      let matchesPinnedRole: Bool
      let sameScheme: Bool
      let sameCoreFlavor: Bool
      let diffCount: Int
      let usedAtEpochMs: Int64
    }

    // For unpinned dynamic roles (lane == nil), protect the MRU warm lane matching each role.
    var protectedDynamicSlots = [Int: [LaneRoleConfig]]()
    if flavor != nil {
      for role in laneRoles where role.lane == nil {
        if let mru =
          candidates
          .filter({ $0.state.buildFlavor.map { role.matches($0) } == true })
          .sorted(by: { ($0.state.usedAtEpochMs ?? 0) > ($1.state.usedAtEpochMs ?? 0) })
          .first
        {
          protectedDynamicSlots[mru.slotNumber, default: []].append(role)
        }
      }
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
      let sameScheme = flavor != nil && state.buildFlavor?.scheme == flavor?.scheme
      let sameConfiguration: Bool = {
        guard let slotFlavor = state.buildFlavor, let requestedFlavor = flavor else {
          return true
        }
        return slotFlavor.effectiveConfiguration.caseInsensitiveCompare(
          requestedFlavor.effectiveConfiguration) == .orderedSame
      }()
      let samePlatform: Bool = {
        guard
          let slotFamily = BuildFlavor.normalizedSDKFamily(state.buildFlavor?.destinationFamily),
          let reqFamily = BuildFlavor.normalizedSDKFamily(flavor?.destinationFamily)
        else {
          return true
        }
        return slotFamily == reqFamily
      }()
      let sameCoreFlavor = sameScheme && sameConfiguration && samePlatform
      let usedAt = state.usedAtEpochMs ?? 0

      var matchesPinnedRole = false
      var violatesReservedRole = false
      if let requestedFlavor = flavor {
        let pinnedRoles = laneRoles.filter { $0.lane == candidate.slotNumber }
        if !pinnedRoles.isEmpty {
          if pinnedRoles.contains(where: { $0.matches(requestedFlavor) }) {
            matchesPinnedRole = true
          } else {
            violatesReservedRole = true
          }
        }
        if !violatesReservedRole, let dynamicRoles = protectedDynamicSlots[candidate.slotNumber] {
          if !dynamicRoles.contains(where: { $0.matches(requestedFlavor) }) {
            violatesReservedRole = true
          }
        }
      }

      let tier: Int
      let diffCount: Int
      if flavor != nil {
        if violatesReservedRole {
          tier = 10
          diffCount = sameWorktree ? 0 : trueDiffCount(for: state)
        } else if sameWorktree && sameFlavor {
          tier = 0
          diffCount = 0
        } else if !sameWorktree && state.head != nil && sameFlavor {
          tier = 1
          diffCount = trueDiffCount(for: state)
        } else if sameWorktree && state.buildFlavor != nil && sameCoreFlavor {
          tier = 2
          diffCount = 0
        } else if state.head == nil || (isUnowned && state.buildFlavor == nil) {
          tier = 3
          diffCount = 0
        } else if state.buildFlavor == nil {
          tier = sameWorktree ? 2 : 4
          diffCount = sameWorktree ? 0 : trueDiffCount(for: state)
        } else if sameWorktree && samePlatform {
          // Different configuration/scheme on same worktree yields to cold lanes
          // so Release and Debug (or distinct schemes) avoid thrashing a single DerivedData.
          tier = 5
          diffCount = 0
        } else if sameWorktree {
          tier = 6
          diffCount = 0
        } else if samePlatform && sameConfiguration {
          tier = 7
          diffCount = trueDiffCount(for: state)
        } else if samePlatform {
          tier = 8
          diffCount = trueDiffCount(for: state)
        } else {
          tier = 9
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
        matchesPinnedRole: matchesPinnedRole,
        sameScheme: sameScheme,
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
        if lhs.matchesPinnedRole != rhs.matchesPinnedRole {
          return lhs.matchesPinnedRole
        }
        return compareByMRU(lhs, rhs)
      case 1:
        if flavor != nil {
          if lhs.matchesPinnedRole != rhs.matchesPinnedRole {
            return lhs.matchesPinnedRole
          }
          return compareByDiffAndLRU(lhs, rhs)
        }
        return compareByMRU(lhs, rhs)
      case 2:
        if flavor != nil {
          if lhs.sameCoreFlavor != rhs.sameCoreFlavor {
            return lhs.sameCoreFlavor
          }
          return compareByMRU(lhs, rhs)
        }
        return compareByDiffAndLRU(lhs, rhs)
      case 3:
        if flavor != nil, lhs.matchesPinnedRole != rhs.matchesPinnedRole {
          return lhs.matchesPinnedRole
        }
        return lhs.slotNumber < rhs.slotNumber
      case 4, 8, 9, 10:
        return compareByDiffAndLRU(lhs, rhs)
      case 7:
        if lhs.sameScheme != rhs.sameScheme {
          return lhs.sameScheme
        }
        return compareByDiffAndLRU(lhs, rhs)
      case 5, 6:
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
