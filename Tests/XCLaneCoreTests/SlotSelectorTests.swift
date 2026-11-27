import Foundation
import Testing
@testable import XCLaneCore

@Suite("SlotSelector & SlotState")
struct SlotSelectorTests {
    private let flavorA = BuildFlavor(
        scheme: "App",
        configuration: "Debug",
        destinationFamily: "iphonesimulator",
        actionClass: "build",
        keySettingsHash: "aaa"
    )

    private let flavorB = BuildFlavor(
        scheme: "App",
        configuration: "Release",
        destinationFamily: "iphonesimulator",
        actionClass: "build",
        keySettingsHash: "bbb"
    )

    @Test("Orders slots strictly across Tiers 0 through 4")
    func tierOrdering() {
        let candidates: [SlotCandidate] = [
            // Tier 4: cold slot
            SlotCandidate(slotNumber: 1, state: SlotState()),
            // Tier 3: warm slot, different worktree & different flavor
            SlotCandidate(
                slotNumber: 2,
                state: SlotState(
                    source: "/repo/other",
                    head: "commit-old",
                    usedAtEpochMs: 200,
                    dirtyPaths: ["a.swift"],
                    buildFlavor: flavorB
                )
            ),
            // Tier 2: same worktree, different flavor
            SlotCandidate(
                slotNumber: 3,
                state: SlotState(
                    source: "/repo/wt1",
                    head: "commit-now",
                    usedAtEpochMs: 300,
                    buildFlavor: flavorB
                )
            ),
            // Tier 1: different worktree, same flavor
            SlotCandidate(
                slotNumber: 4,
                state: SlotState(
                    source: "/repo/other2",
                    head: "commit-now",
                    usedAtEpochMs: 400,
                    buildFlavor: flavorA
                )
            ),
            // Tier 0: same worktree, same flavor
            SlotCandidate(
                slotNumber: 5,
                state: SlotState(
                    source: "/repo/wt1",
                    head: "commit-now",
                    usedAtEpochMs: 500,
                    buildFlavor: flavorA
                )
            ),
        ]

        let order = SlotSelector.orderSlots(
            candidates: candidates,
            worktree: "/repo/wt1",
            head: "commit-now",
            flavor: flavorA,
            currentDirtyPaths: [],
            diffFilesBetween: { _, _ in ["x.swift"] }
        )

        // Tier 0 (5) -> Tier 1 same-worktree diff flavor (3) -> Tier 2 cold (1)
        // -> Tier 3 cross-worktree same flavor (4) -> Tier 4 cross-worktree warm (2)
        #expect(order == [5, 3, 1, 4, 2])
    }

    @Test("Tier 3 sorts by true diff count (git diff U slot dirty U current dirty), then LRU")
    func tier1TrueDiffAndLRU() {
        let candidates: [SlotCandidate] = [
            // Diff = {"a.swift", "b.swift", "c.swift"} -> 3
            SlotCandidate(
                slotNumber: 1,
                state: SlotState(
                    source: "/repo/wt-x",
                    head: "h1",
                    usedAtEpochMs: 100,
                    dirtyPaths: ["b.swift"],
                    buildFlavor: flavorA
                )
            ),
            // Diff = {"a.swift", "d.swift"} -> 2, newer
            SlotCandidate(
                slotNumber: 2,
                state: SlotState(
                    source: "/repo/wt-y",
                    head: "h2",
                    usedAtEpochMs: 900,
                    dirtyPaths: ["d.swift"],
                    buildFlavor: flavorA
                )
            ),
            // Diff = {"a.swift", "d.swift"} -> 2, older (LRU should win over slot 2)
            SlotCandidate(
                slotNumber: 3,
                state: SlotState(
                    source: "/repo/wt-z",
                    head: "h2",
                    usedAtEpochMs: 500,
                    dirtyPaths: ["a.swift", "d.swift"],
                    buildFlavor: flavorA
                )
            ),
        ]

        let order = SlotSelector.orderSlots(
            candidates: candidates,
            worktree: "/repo/current",
            head: "h-cur",
            flavor: flavorA,
            currentDirtyPaths: ["a.swift"],
            diffFilesBetween: { from, _ in
                from == "h1" ? ["c.swift"] : []
            }
        )

        #expect(order == [3, 2, 1])
    }

    @Test("Prefers same worktree and cold slots over evicting another worktree's warm slot")
    func prefersSameWorktreeAndColdSlotOverEvictingWarmOtherWorktree() {
        let buildFlavor = BuildFlavor(
            scheme: "MyApp",
            configuration: "Debug",
            destinationFamily: "iphonesimulator",
            actionClass: "build",
            keySettingsHash: "aaa"
        )
        let testFlavor = BuildFlavor(
            scheme: "MyApp",
            configuration: "Debug",
            destinationFamily: "iphonesimulator",
            actionClass: "test",
            keySettingsHash: "aaa"
        )
        let candidates: [SlotCandidate] = [
            SlotCandidate(
                slotNumber: 1,
                state: SlotState(
                    source: "/repo/wt-loading",
                    head: "h-loading",
                    usedAtEpochMs: 200,
                    buildFlavor: buildFlavor
                )
            ),
            SlotCandidate(
                slotNumber: 2,
                state: SlotState(
                    source: "/repo/wt-main",
                    head: "h-main",
                    usedAtEpochMs: 500,
                    buildFlavor: testFlavor
                )
            ),
            SlotCandidate(slotNumber: 3, state: SlotState()),
        ]

        let order = SlotSelector.orderSlots(
            candidates: candidates,
            worktree: "/repo/wt-loading",
            head: "h-loading",
            flavor: testFlavor,
            currentDirtyPaths: [],
            diffFilesBetween: { _, _ in [] }
        )

        // Slot 1 (same worktree, same scheme/config/dest) beats cold Slot 3, and both avoid evicting wt-main's Slot 2.
        #expect(order == [1, 3, 2])
    }

    @Test("Nil flavor skips Tier 3 and matches Tier 0 only when slot flavor is also nil")
    func nilFlavorBehavior() {
        let candidates: [SlotCandidate] = [
            SlotCandidate(
                slotNumber: 1,
                state: SlotState(source: "/repo/other", head: "h1", usedAtEpochMs: 100, buildFlavor: nil)
            ),
            SlotCandidate(
                slotNumber: 2,
                state: SlotState(source: "/repo/wt1", head: "h1", usedAtEpochMs: 200, buildFlavor: flavorA)
            ),
            SlotCandidate(
                slotNumber: 3,
                state: SlotState(source: "/repo/wt1", head: "h1", usedAtEpochMs: 300, buildFlavor: nil)
            ),
        ]

        let order = SlotSelector.orderSlots(
            candidates: candidates,
            worktree: "/repo/wt1",
            head: "h1",
            flavor: nil,
            currentDirtyPaths: [],
            diffFilesBetween: { _, _ in [] }
        )

        // Slot 3 is Tier 0 (same worktree + nil flavor), Slot 2 is Tier 1 (same worktree + different flavor),
        // Slot 1 is Tier 4 (warm, different worktree — NOT Tier 3 because flavor == nil).
        #expect(order == [3, 2, 1])
    }

    @Test("SlotState atomic save and forgiving load")
    func slotStateRoundTripAndForgivingLoad() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-slot-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let statePath = tempDir.appendingPathComponent("state.json").path

        // Missing file -> empty state
        #expect(SlotState.load(from: statePath) == SlotState())

        // Round-trip save & load
        let record = FileStatRecord(size: 42, mtimeNs: 1_700_000_000, mode: 0o644)
        let original = SlotState(
            source: "/tmp/repo",
            head: "abc123",
            usedAtEpochMs: 1_700_000_000_000,
            dirtyPaths: ["Sources/Foo.swift"],
            buildFlavor: flavorA,
            prepared: ["tuist": ["hash1"]],
            files: ["Sources/Foo.swift": MirroredFileState(src: record, dst: record, gitOID: "deadbeef")]
        )
        try original.save(to: statePath)
        #expect(SlotState.load(from: statePath) == original)

        // Corrupt JSON -> forgiving empty state
        try Data("{not valid json".utf8).write(to: URL(fileURLWithPath: statePath))
        #expect(SlotState.load(from: statePath) == SlotState())
    }
}
