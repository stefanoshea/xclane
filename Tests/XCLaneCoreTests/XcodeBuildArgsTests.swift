import Foundation
import Testing
@testable import XCLaneCore

@Suite("XcodeBuildArgs")
struct XcodeBuildArgsTests {
    @Test("needsNoProject detects projectless flags")
    func needsNoProject() {
        #expect(XcodeBuildArgs.needsNoProject(["-version"]))
        #expect(XcodeBuildArgs.needsNoProject(["-showsdks"]))
        #expect(XcodeBuildArgs.needsNoProject(["-help"]))
        #expect(XcodeBuildArgs.needsNoProject(["--help"]))
        #expect(XcodeBuildArgs.needsNoProject(["-exportArchive", "-archivePath", "a.xcarchive"]))
        #expect(!XcodeBuildArgs.needsNoProject(["-scheme", "App", "build"]))
        #expect(!XcodeBuildArgs.needsNoProject(["-project", "App.xcodeproj", "test"]))
    }

    @Test("rewrites TREE_INPUTS inside worktree to slotSrc, keeps -testPlan verbatim, and resolves cache dirs against cwd")
    func treeInputsAndEscapingPaths() {
        let result = XcodeBuildArgs.rewrite(
            args: [
                "-project", "Sub/App.xcodeproj",
                "-xcconfig", "../shared.xcconfig",
                "-testPlan", "UnitSmoke",
                "-clonedSourcePackagesDirPath", "cache/sp",
                "-packageCachePath", "../shared-pkg-cache",
                "-exportOptionsPlist", "/etc/export.plist",
                "build",
            ],
            cwd: "/repo/wt/SubDir",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )

        #expect(result.cwd == "/slots/1/src/SubDir")
        #expect(result.args.contains("/slots/1/src/SubDir/Sub/App.xcodeproj"))
        #expect(result.args.contains("/slots/1/src/shared.xcconfig"))
        #expect(result.args.contains("-testPlan"))
        #expect(result.args.contains("UnitSmoke"))
        #expect(!result.args.contains("/slots/1/src/SubDir/UnitSmoke"))
        #expect(result.args.contains("/repo/wt/SubDir/cache/sp"))
        #expect(result.args.contains("/repo/wt/shared-pkg-cache"))
        #expect(result.args.contains("/etc/export.plist"))

        // Escaping completely outside worktree (../../outside.xcconfig from /repo/wt/SubDir -> /repo/outside.xcconfig)
        let escaping = XcodeBuildArgs.rewrite(
            args: ["-xcconfig", "../../outside.xcconfig", "build"],
            cwd: "/repo/wt/SubDir",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )
        #expect(escaping.args.contains("/repo/outside.xcconfig"))
    }

    @Test("tracks workspace vs project container identity stably across worktrees")
    func workspaceAndProjectContainerFlavor() {
        let wt1Workspace = XcodeBuildArgs.rewrite(
            args: ["-workspace", "WorkApp.xcworkspace", "-scheme", "WorkApp", "build"],
            cwd: "/repos/wt-1",
            worktree: "/repos/wt-1",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )
        let wt2Workspace = XcodeBuildArgs.rewrite(
            args: ["-workspace", "WorkApp.xcworkspace", "-scheme", "WorkApp", "build"],
            cwd: "/repos/wt-2",
            worktree: "/repos/wt-2",
            slotSrc: "/slots/2/src",
            slotDerivedData: "/slots/2/DerivedData"
        )
        let standaloneProject = XcodeBuildArgs.rewrite(
            args: ["-project", "SubPkg.xcodeproj", "-scheme", "WorkApp", "build"],
            cwd: "/repos/wt-1",
            worktree: "/repos/wt-1",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )

        #expect(wt1Workspace.flavor.keySettingsHash == wt2Workspace.flavor.keySettingsHash)
        #expect(wt1Workspace.flavor.keySettingsHash != standaloneProject.flavor.keySettingsHash)
        #expect(!wt1Workspace.flavor.keySettingsHash.isEmpty)
    }

    @Test("rewrites OUTSIDE_PATHS relative to caller cwd and replaces -derivedDataPath")
    func outsidePathsAndDerivedData() {
        let result = XcodeBuildArgs.rewrite(
            args: [
                "-scheme", "MyApp",
                "-resultBundlePath", "out/Test.xcresult",
                "-archivePath", "../archives/MyApp.xcarchive",
                "-derivedDataPath", "build/dd",
                "test",
            ],
            cwd: "/repo/wt/App",
            worktree: "/repo/wt",
            slotSrc: "/slots/2/src",
            slotDerivedData: "/slots/2/DerivedData"
        )

        #expect(result.derivedDataAsked == "/repo/wt/App/build/dd")
        #expect(result.args.contains("/repo/wt/App/out/Test.xcresult"))
        #expect(result.args.contains("/repo/wt/archives/MyApp.xcarchive"))
        #expect(result.args.contains("-derivedDataPath"))
        #expect(result.args.contains("/slots/2/DerivedData"))
        #expect(!result.args.contains("build/dd"))
        #expect(result.isTestAction)
        #expect(result.flavor.actionClass == "test")
        #expect(result.flavor.scheme == "MyApp")
    }

    @Test("maps PRODUCT_SETTINGS without $(...) to handout and skips $(...) expansions")
    func productSettingsHandout() {
        let result = XcodeBuildArgs.rewrite(
            args: [
                "SYMROOT=build/sym",
                "CONFIGURATION_BUILD_DIR=$(BUILD_DIR)/Debug",
                "DSTROOT=/tmp/install-out",
                "SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG",
                "build",
            ],
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )

        #expect(result.handOut.count == 2)
        #expect(result.handOut[0] == ProductHandoutMapping(
            from: "/slots/1/DerivedData/xclane-handout/SYMROOT",
            to: "/repo/wt/build/sym"
        ))
        #expect(result.handOut[1] == ProductHandoutMapping(
            from: "/slots/1/DerivedData/xclane-handout/DSTROOT",
            to: "/tmp/install-out"
        ))
        #expect(result.args.contains("SYMROOT=/slots/1/DerivedData/xclane-handout/SYMROOT"))
        #expect(result.args.contains("CONFIGURATION_BUILD_DIR=$(BUILD_DIR)/Debug"))
        #expect(!result.flavor.keySettingsHash.isEmpty)
    }

    @Test("rewrites -only-testing:@ and -skip-testing:@ paths")
    func testingFilterPaths() {
        let result = XcodeBuildArgs.rewrite(
            args: [
                "-only-testing:@Tests/smoke.txt",
                "-skip-testing:@../global-skip.txt",
                "test",
            ],
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )

        #expect(result.args.contains("-only-testing:@/slots/1/src/Tests/smoke.txt"))
        #expect(result.args.contains("-skip-testing:@/repo/global-skip.txt"))
    }

    @Test("detects simulator destination request and replaces with UDID")
    func simulatorDestinationDetection() throws {
        let result = XcodeBuildArgs.rewrite(
            args: [
                "-scheme", "MyApp",
                "-configuration", "Debug",
                "-destination", "platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0",
                "test",
            ],
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )

        let req = try #require(result.simulatorRequest)
        #expect(req.platform == "iOS Simulator")
        #expect(req.deviceName == "iPhone 18 Pro")
        #expect(req.osVersion == "27.0")
        #expect(result.flavor.destinationFamily == "iOS Simulator")

        let replaced = XcodeBuildArgs.replacingDestination(
            in: result.args,
            at: req.argIndex,
            platform: req.platform,
            udid: "11111111-2222-3333-4444-555555555555"
        )
        #expect(replaced[req.argIndex] == "platform=iOS Simulator,id=11111111-2222-3333-4444-555555555555")

        // Destination with explicit id should NOT produce a simulatorRequest, but captures explicitSimulatorUDID
        let explicitID = XcodeBuildArgs.rewrite(
            args: [
                "-destination", "platform=iOS Simulator,id=AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                "test",
            ],
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )
        #expect(explicitID.simulatorRequest == nil)
        #expect(explicitID.explicitSimulatorUDID == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
    }

    @Test("does not misclassify -scheme test as a test action")
    func schemeNamedTestIsNotTestAction() {
        let result = XcodeBuildArgs.rewrite(
            args: ["-scheme", "test", "build"],
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )
        #expect(!result.isTestAction)
        #expect(result.flavor.scheme == "test")
        #expect(result.flavor.actionClass == "build")
    }

    @Test("SharedCacheManager injects cache args and respects disableCache")
    func sharedCacheInjection() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-cache-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let repo = RepoIdentity(worktree: "/repo/wt", main: "/repo/main", dir: tmp.path)
        let defaultInjected = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: UserConfig(),
            disableCache: false
        )
        #expect(defaultInjected.contains("-packageCachePath"))
        #expect(defaultInjected.contains(SharedCacheManager.defaultPackageCachePath()))
        #expect(!defaultInjected.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(!defaultInjected.contains("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)"))

        let forceCacheInjected = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: UserConfig(),
            disableCache: false,
            forceCache: true
        )
        #expect(forceCacheInjected.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(forceCacheInjected.contains("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)"))

        let config = UserConfig(enableCompilationCache: true, sharePackageCache: true)

        let injected = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: config,
            disableCache: false
        )
        #expect(injected.contains("-packageCachePath"))
        #expect(injected.contains(SharedCacheManager.defaultPackageCachePath()))
        #expect(injected.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(injected.contains("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)"))
        #expect(injected.contains("COMPILATION_CACHE_LIMIT_SIZE=10G"))
        #expect(injected.contains("SWIFT_ENABLE_PREFIX_MAPPING=YES"))
        #expect(injected.contains("SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES"))
        #expect(injected.contains("CLANG_ENABLE_PREFIX_MAPPING=YES"))
        #expect(injected.contains("CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES"))

        let megabyteConfig = UserConfig(enableCompilationCache: true, compilationCacheLimitMB: 500, sharePackageCache: true)
        let mbInjected = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: megabyteConfig,
            disableCache: false
        )
        #expect(mbInjected.contains("COMPILATION_CACHE_LIMIT_SIZE=500M"))

        let unlimConfig = UserConfig(enableCompilationCache: true, compilationCacheLimitMB: 0, sharePackageCache: true)
        let unlimInjected = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: unlimConfig,
            disableCache: false
        )
        #expect(!unlimInjected.contains(where: { $0.hasPrefix("COMPILATION_CACHE_LIMIT_SIZE=") }))

        let customLimit = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "COMPILATION_CACHE_LIMIT_PERCENT=5", "build"],
            repo: repo,
            config: config,
            disableCache: false
        )
        #expect(!customLimit.contains(where: { $0.hasPrefix("COMPILATION_CACHE_LIMIT_SIZE=") }))

        let disabled = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: config,
            disableCache: true
        )
        #expect(disabled.contains("-packageCachePath"))
        #expect(disabled.contains("COMPILATION_CACHE_ENABLE_CACHING=NO"))
        #expect(!disabled.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(!disabled.contains("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)"))
        #expect(!disabled.contains(where: { $0.hasPrefix("COMPILATION_CACHE_LIMIT_SIZE=") }))
        #expect(!disabled.contains("SWIFT_ENABLE_PREFIX_MAPPING=YES"))
        #expect(!disabled.contains("CLANG_ENABLE_PREFIX_MAPPING=YES"))
        #expect(!disabled.contains(where: { $0.hasPrefix("SWIFT_OTHER_PREFIX_MAPPINGS=") }))
        #expect(!disabled.contains(where: { $0.hasPrefix("CLANG_OTHER_PREFIX_MAPPINGS=") }))

        let slotInjected = SharedCacheManager.injectCacheArgs(
            into: ["-scheme", "App", "build"],
            repo: repo,
            config: config,
            disableCache: false,
            slotDir: "/tmp/xclane slot root/slots/1"
        )
        let swiftOther = try #require(slotInjected.first(where: { $0.hasPrefix("SWIFT_OTHER_PREFIX_MAPPINGS=") }))
        let clangOther = try #require(slotInjected.first(where: { $0.hasPrefix("CLANG_OTHER_PREFIX_MAPPINGS=") }))
        #expect(swiftOther.contains("$(inherited)"))
        #expect(swiftOther.contains("\"/tmp/xclane slot root/slots/1=/^slot\""))
        #expect(swiftOther.contains("\"/private/tmp/xclane slot root/slots/1=/^slot\""))
        #expect(clangOther.contains("$(inherited)"))
        #expect(clangOther.contains("\"/private/tmp/xclane slot root/slots/1=/^slot\""))

        // Caller overrides are respected
        let callerOther = SharedCacheManager.injectSlotPrefixMappings(
            into: [
                "-scheme", "App",
                "COMPILATION_CACHE_ENABLE_CACHING=YES",
                "SWIFT_OTHER_PREFIX_MAPPINGS=$(inherited) /custom=/^c",
                "build",
            ],
            slotDir: "/slots/2"
        )
        #expect(callerOther.filter { $0.hasPrefix("SWIFT_OTHER_PREFIX_MAPPINGS=") } == ["SWIFT_OTHER_PREFIX_MAPPINGS=$(inherited) /custom=/^c"])
        #expect(callerOther.contains("CLANG_OTHER_PREFIX_MAPPINGS=$(inherited) /slots/2=/^slot"))
    }

    @Test("cache mode and injected cache settings change BuildFlavor keySettingsHash and trigger flavorSwitched")
    func cacheModeChangesFlavorHash() {
        let repo = RepoIdentity(worktree: "/repo/wt", main: "/repo/main", dir: "/tmp/xclane-flavor-cache")
        let config = UserConfig(enableCompilationCache: true, sharePackageCache: true)
        let baseArgs = ["-workspace", "App.xcworkspace", "-scheme", "App", "build"]

        let noCacheArgs = SharedCacheManager.injectCacheArgs(
            into: baseArgs,
            repo: repo,
            config: config,
            disableCache: true,
            createDirectories: false
        )
        let normalArgs = SharedCacheManager.injectCacheArgs(
            into: baseArgs,
            repo: repo,
            config: config,
            disableCache: false,
            createDirectories: false
        )

        let noCacheFlavor = XcodeBuildArgs.rewrite(
            args: noCacheArgs,
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        ).flavor
        let normalFlavor = XcodeBuildArgs.rewrite(
            args: normalArgs,
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        ).flavor

        #expect(noCacheFlavor.scheme == normalFlavor.scheme)
        #expect(noCacheFlavor.keySettingsHash != normalFlavor.keySettingsHash)
        #expect(noCacheFlavor != normalFlavor)

        let meta = SlotCoordinator.evaluateBuildMetadata(
            isWarmSlot: true,
            actionClass: normalFlavor.actionClass,
            previousFlavor: noCacheFlavor,
            currentFlavor: normalFlavor,
            previousFlavorCompiledCount: 100,
            compiledSwiftFiles: 100
        )
        #expect(meta.flavorSwitched)
        #expect(meta.previousFlavor == noCacheFlavor)
    }

    @Test("ProductHandout validates destination directory safety")
    func productHandoutDestinationCheck() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-handout-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Non-existent dir is allowed
        let newDir = tmp.appendingPathComponent("new-dir").path
        try ProductHandout.checkProductsDestination(newDir)

        // Empty dir is allowed
        let emptyDir = tmp.appendingPathComponent("empty-dir").path
        try FileManager.default.createDirectory(atPath: emptyDir, withIntermediateDirectories: true)
        try ProductHandout.checkProductsDestination(emptyDir)

        // Non-empty dir without marker throws confirmationRequired
        let dirtyDir = tmp.appendingPathComponent("dirty-dir").path
        try FileManager.default.createDirectory(atPath: dirtyDir, withIntermediateDirectories: true)
        try Data("user file".utf8).write(to: URL(fileURLWithPath: dirtyDir).appendingPathComponent("notes.txt"))
        #expect(throws: XCLaneError.self) {
            try ProductHandout.checkProductsDestination(dirtyDir)
        }

        // Dir with marker is allowed
        try Data("xclane".utf8).write(
            to: URL(fileURLWithPath: dirtyDir).appendingPathComponent(WorktreeMirror.productsMarker)
        )
        try ProductHandout.checkProductsDestination(dirtyDir)
    }

    @Test("SlotCoordinator only auto-leases simulators for test actions unless overridden")
    func slotCoordinatorShouldLeaseSimulator() {
        // build action with simulator destination -> no automatic simulator lease
        #expect(!SlotCoordinator.shouldLeaseSimulator(
            simSlot: nil,
            simDevice: nil,
            hasSimulatorRequest: true,
            isTestAction: false,
            hasAnyDestination: true,
            autoLease: true
        ))

        // test action with simulator destination -> leases isolated clone
        #expect(SlotCoordinator.shouldLeaseSimulator(
            simSlot: nil,
            simDevice: nil,
            hasSimulatorRequest: true,
            isTestAction: true,
            hasAnyDestination: true,
            autoLease: true
        ))

        // test action without destination -> leases default simulator clone
        #expect(SlotCoordinator.shouldLeaseSimulator(
            simSlot: nil,
            simDevice: nil,
            hasSimulatorRequest: false,
            isTestAction: true,
            hasAnyDestination: false,
            autoLease: true
        ))

        // Explicit overrides win
        #expect(SlotCoordinator.shouldLeaseSimulator(
            simSlot: true,
            simDevice: nil,
            hasSimulatorRequest: false,
            isTestAction: false,
            hasAnyDestination: false,
            autoLease: false
        ))
        #expect(!SlotCoordinator.shouldLeaseSimulator(
            simSlot: false,
            simDevice: "iPhone 18 Pro",
            hasSimulatorRequest: true,
            isTestAction: true,
            hasAnyDestination: true,
            autoLease: true
        ))
        #expect(SlotCoordinator.shouldLeaseSimulator(
            simSlot: nil,
            simDevice: "iPhone 18 Pro",
            hasSimulatorRequest: false,
            isTestAction: false,
            hasAnyDestination: false,
            autoLease: true
        ))
    }

    @Test("SlotCoordinator injects -jobs cap only when multiple concurrent permits are active and caller did not specify one")
    func slotCoordinatorInjectsConcurrencyJobCap() {
        let single = SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "build"],
            activePermitCount: 1,
            processorCount: 12
        )
        #expect(single.cappedJobs == nil)
        #expect(single.args == ["-scheme", "MyApp", "build"])

        let dual = SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "build"],
            activePermitCount: 2,
            processorCount: 12
        )
        #expect(dual.cappedJobs == 6)
        #expect(dual.args == ["-scheme", "MyApp", "build", "-jobs", "6"])

        let floorClamp = SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "build"],
            activePermitCount: 8,
            processorCount: 10
        )
        #expect(floorClamp.cappedJobs == 2)
        #expect(floorClamp.args.suffix(2) == ["-jobs", "2"])

        let callerJobs = SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "-jobs", "4", "build"],
            activePermitCount: 2,
            processorCount: 12
        )
        #expect(callerJobs.cappedJobs == nil)
        #expect(callerJobs.args == ["-scheme", "MyApp", "-jobs", "4", "build"])

        let callerSetting = SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "IDEBuildOperationMaxNumberOfConcurrentCompileTasks=4", "build"],
            activePermitCount: 2,
            processorCount: 12
        )
        #expect(callerSetting.cappedJobs == nil)
    }

    @Test("bootstrapSourcePackagesIfNeeded clones repos/checkouts/artifacts, rewrites workspace-state.json, and skips busy donor")
    func sourcePackagesFullBootstrapAndLockedSkip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-sp-bootstrap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let repo = RepoIdentity(worktree: "/repo/wt", main: "/repo/main", dir: tmp.path)
        let slot1 = repo.slotPaths(1)
        let slot2 = repo.slotPaths(2)
        let slot3 = repo.slotPaths(3)

        let sp1 = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("SourcePackages")
        let fm = FileManager.default
        for sub in ["repositories", "checkouts", "artifacts"] {
            try fm.createDirectory(at: sp1.appendingPathComponent(sub), withIntermediateDirectories: true)
            try Data("\(sub)-data\n".utf8).write(to: sp1.appendingPathComponent("\(sub)/marker.txt"))
        }

        let stateObj: [String: Any] = [
            "object": [
                "dependencies": [
                    [
                        "packageRef": [
                            "location": "\(slot1.src)/Packages/CoreKit",
                            "name": "CoreKit",
                        ],
                        "state": [
                            "name": "fileSystem",
                            "path": "\(slot1.src)/Packages/CoreKit",
                        ],
                    ],
                ],
                "artifacts": [
                    ["path": "\(slot1.derivedData)/SourcePackages/artifacts/Foo.xcframework"],
                ],
            ],
        ]
        let stateData = try JSONSerialization.data(withJSONObject: stateObj, options: [.prettyPrinted])
        try stateData.write(to: sp1.appendingPathComponent("workspace-state.json"))

        // While slot1 is locked, bootstrapping into slot2 MUST skip locked donor slot1
        try fm.createDirectory(atPath: slot1.dir, withIntermediateDirectories: true)
        let donorLock = try #require(KernelLock.tryAcquire(lockPath: slot1.lock, ownerPath: slot1.owner, label: "busy-donor"))
        let skippedWhileLocked = SharedCacheManager.bootstrapSourcePackagesIfNeeded(
            repo: repo,
            targetSlot: slot2,
            slotCount: 3
        )
        #expect(!skippedWhileLocked.bootstrapped)
        donorLock.release()

        // Once unlocked, bootstrapping clones checkouts, artifacts, repositories, and rewrites workspace-state.json for slot2
        let didBootstrap = SharedCacheManager.bootstrapSourcePackagesIfNeeded(
            repo: repo,
            targetSlot: slot2,
            slotCount: 3
        )
        #expect(didBootstrap.bootstrapped)

        let sp2 = URL(fileURLWithPath: slot2.derivedData).appendingPathComponent("SourcePackages")
        for sub in ["repositories", "checkouts", "artifacts"] {
            #expect(fm.fileExists(atPath: sp2.appendingPathComponent("\(sub)/marker.txt").path))
        }
        let rewrittenText = try String(contentsOf: sp2.appendingPathComponent("workspace-state.json"), encoding: .utf8)
        #expect(rewrittenText.contains("\(slot2.src)/Packages/CoreKit"))
        #expect(rewrittenText.contains("\(slot2.derivedData)/SourcePackages/artifacts/Foo.xcframework"))
        #expect(!rewrittenText.contains(slot1.src))
        #expect(!rewrittenText.contains(slot1.derivedData))
        let reparsed = try JSONSerialization.jsonObject(with: Data(rewrittenText.utf8)) as? [String: Any]
        #expect(reparsed?["object"] != nil)

        // Second call into already-populated slot2 returns false
        #expect(!SharedCacheManager.bootstrapSourcePackagesIfNeeded(repo: repo, targetSlot: slot2, slotCount: 3).bootstrapped)
        _ = slot3
    }

    @Test("bootstrapSourcePackagesIfNeeded seeds Slot 1 read-only from Xcode DerivedData")
    func bootstrapSlot1FromXcodeDerivedData() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-xcode-dd-bootstrap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        let mainWT = tmp.appendingPathComponent("main-wt").path
        let currentWT = tmp.appendingPathComponent("feature-wt").path
        try fm.createDirectory(atPath: mainWT, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: currentWT, withIntermediateDirectories: true)

        let repo = RepoIdentity(
            worktree: currentWT,
            main: mainWT,
            dir: tmp.appendingPathComponent("xclane-repo").path
        )
        let slot1 = repo.slotPaths(1)

        // Mock Xcode DerivedData with two folders: an unrelated app and a matching workspace
        let xcodeDD = tmp.appendingPathComponent("XcodeDerivedData")
        let donorDD = xcodeDD.appendingPathComponent("MyApp-abcdef1234")
        let donorSP = donorDD.appendingPathComponent("SourcePackages")
        try fm.createDirectory(at: donorSP.appendingPathComponent("checkouts"), withIntermediateDirectories: true)
        try fm.createDirectory(at: donorSP.appendingPathComponent("repositories"), withIntermediateDirectories: true)
        try Data("remote-pkg\n".utf8).write(to: donorSP.appendingPathComponent("checkouts/pkg.txt"))

        let infoPlist: [String: Any] = [
            "WorkspacePath": "\(mainWT)/apple/MyApp.xcworkspace",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try plistData.write(to: donorDD.appendingPathComponent("info.plist"))

        let donorStateObj: [String: Any] = [
            "object": [
                "dependencies": [
                    [
                        "packageRef": [
                            "location": "\(mainWT)/Packages/LocalKit",
                            "name": "LocalKit",
                        ],
                        "state": [
                            "name": "fileSystem",
                            "path": "\(mainWT)/Packages/LocalKit",
                        ],
                    ],
                    [
                        "packageRef": [
                            "location": "https://example.com/RemoteKit.git",
                            "name": "RemoteKit",
                        ],
                        "state": [
                            "checkoutState": [
                                "revision": "deadbeef1234567890",
                            ],
                            "name": "revision",
                        ],
                    ],
                ],
                "artifacts": [
                    ["path": "\(donorDD.path)/SourcePackages/artifacts/Bin.xcframework"],
                ],
            ],
        ]
        let donorStateData = try JSONSerialization.data(withJSONObject: donorStateObj, options: [.prettyPrinted, .withoutEscapingSlashes])
        try donorStateData.write(to: donorSP.appendingPathComponent("workspace-state.json"))

        let res = SharedCacheManager.bootstrapSourcePackagesIfNeeded(
            repo: repo,
            targetSlot: slot1,
            slotCount: 3,
            containerRelPath: "apple/MyApp.xcworkspace",
            xcodeDerivedDataRoot: xcodeDD.path
        )
        #expect(res.bootstrapped)
        #expect(res.fromXcodeDerivedData)

        let slot1SP = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("SourcePackages")
        #expect(fm.fileExists(atPath: slot1SP.appendingPathComponent("checkouts/pkg.txt").path))

        let slot1StateText = try String(contentsOf: slot1SP.appendingPathComponent("workspace-state.json"), encoding: .utf8)
        #expect(slot1StateText.contains("\(slot1.src)/Packages/LocalKit"))
        #expect(slot1StateText.contains("\(slot1.derivedData)/SourcePackages/artifacts/Bin.xcframework"))
        #expect(!slot1StateText.contains(mainWT))
        #expect(!slot1StateText.contains(donorDD.path))

        // Xcode's own DerivedData workspace-state.json MUST stay completely untouched
        let originalDonorText = try String(contentsOf: donorSP.appendingPathComponent("workspace-state.json"), encoding: .utf8)
        #expect(originalDonorText.contains(mainWT))
        #expect(!originalDonorText.contains(slot1.src))
    }

    @Test("Package.resolved hashing and workspace-state revision coverage gate offline resolution")
    func packageResolvedOfflineGating() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-pkg-resolved-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        let slotSrc = tmp.appendingPathComponent("slot/src")
        let slotDD = tmp.appendingPathComponent("slot/DerivedData")
        let swiftpmDir = slotSrc.appendingPathComponent("App.xcworkspace/xcshareddata/swiftpm")
        try fm.createDirectory(at: swiftpmDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: slotDD.appendingPathComponent("SourcePackages"), withIntermediateDirectories: true)

        let resolvedV2: [String: Any] = [
            "pins": [
                [
                    "identity": "remotekit",
                    "state": ["revision": "abc123def456", "version": "1.2.3"],
                ],
            ],
            "version": 2,
        ]
        try JSONSerialization.data(withJSONObject: resolvedV2, options: [.prettyPrinted])
            .write(to: swiftpmDir.appendingPathComponent("Package.resolved"))

        let stateObj: [String: Any] = [
            "object": [
                "dependencies": [
                    [
                        "state": [
                            "checkoutState": ["revision": "abc123def456"],
                        ],
                    ],
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: stateObj, options: [.prettyPrinted])
            .write(to: slotDD.appendingPathComponent("SourcePackages/workspace-state.json"))

        let (hash1, revs1) = SharedCacheManager.computePackageResolvedHash(
            in: slotSrc.path,
            containerRelPath: "App.xcworkspace"
        )
        let resolvedHash1 = try #require(hash1)
        #expect(resolvedHash1.hasPrefix(SharedCacheManager.packageResolvedHashVersionPrefix))
        #expect(revs1 == ["abc123def456"])
        #expect(SharedCacheManager.workspaceStateCoversRevisions(revs1, in: slotDD.path))

        // Legacy unversioned hash triggers formatChanged once; matching v2 hash skips offline; different v2 hash resolvesChanged
        #expect(SharedCacheManager.evaluatePackageResolution(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: resolvedHash1,
            currentRevisions: revs1,
            recordedResolvedHash: "legacyunversionedhash1234",
            bootstrappedFromXcode: false
        ) == .formatChanged)
        #expect(SharedCacheManager.evaluatePackageResolution(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: resolvedHash1,
            currentRevisions: revs1,
            recordedResolvedHash: resolvedHash1,
            bootstrappedFromXcode: false
        ) == .skipOffline)
        #expect(SharedCacheManager.evaluatePackageResolution(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: resolvedHash1,
            currentRevisions: revs1,
            recordedResolvedHash: "v2:differenthash",
            bootstrappedFromXcode: false
        ) == .resolvedChanged)
        #expect(SharedCacheManager.evaluatePackageResolution(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: resolvedHash1,
            currentRevisions: revs1,
            recordedResolvedHash: nil,
            bootstrappedFromXcode: false
        ) == .coldSlot)
        #expect(SharedCacheManager.evaluatePackageResolution(
            args: ["-resolvePackageDependencies", "-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: resolvedHash1,
            currentRevisions: revs1,
            recordedResolvedHash: resolvedHash1,
            bootstrappedFromXcode: false
        ) == .callerOverride)
        #expect(SharedCacheManager.evaluatePackageResolution(
            args: ["-skipPackageUpdates", "-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: resolvedHash1,
            currentRevisions: revs1,
            recordedResolvedHash: nil,
            bootstrappedFromXcode: false
        ) == .callerOverride)

        // Nested local package with its own extra Package.resolved must NOT affect workspace hash or cover check
        let subPkgDir = slotSrc.appendingPathComponent("Packages/LocalPkg")
        try fm.createDirectory(at: subPkgDir, withIntermediateDirectories: true)
        let nestedResolved: [String: Any] = [
            "pins": [
                ["identity": "extra", "state": ["revision": "999999extra", "version": "0.1.0"]],
            ],
            "version": 2,
        ]
        let nestedResolvedURL = subPkgDir.appendingPathComponent("Package.resolved")
        try JSONSerialization.data(withJSONObject: nestedResolved, options: [.prettyPrinted])
            .write(to: nestedResolvedURL)

        let (hashWithNested, revsWithNested) = SharedCacheManager.computePackageResolvedHash(
            in: slotSrc.path,
            containerRelPath: "App.xcworkspace"
        )
        #expect(hashWithNested == hash1)
        #expect(revsWithNested == revs1)

        // Mutating the unrelated nested Package.resolved does NOT invalidate the workspace hash
        try Data("{\"pins\":[{\"identity\":\"extra\",\"state\":{\"revision\":\"changed-nested\"}}],\"version\":2}\n".utf8)
            .write(to: nestedResolvedURL)
        let (hashAfterNestedEdit, _) = SharedCacheManager.computePackageResolvedHash(
            in: slotSrc.path,
            containerRelPath: "App.xcworkspace"
        )
        #expect(hashAfterNestedEdit == hash1)

        // Unchanged hash -> skip updates
        #expect(SharedCacheManager.shouldSkipPackageUpdates(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: hash1,
            currentRevisions: revs1,
            recordedResolvedHash: hash1,
            bootstrappedFromXcode: false
        ))

        // Explicit -resolvePackageDependencies -> never skip
        #expect(!SharedCacheManager.shouldSkipPackageUpdates(
            args: ["-resolvePackageDependencies", "-scheme", "App"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: hash1,
            currentRevisions: revs1,
            recordedResolvedHash: hash1,
            bootstrappedFromXcode: false
        ))

        // Bootstrapped from Xcode DerivedData covering all pinned revisions -> skip updates even on cold Slot 1
        #expect(SharedCacheManager.shouldSkipPackageUpdates(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: hash1,
            currentRevisions: revs1,
            recordedResolvedHash: nil,
            bootstrappedFromXcode: true
        ))

        // Hash changed (Package.resolved updated) -> resolve from network unless covered from fresh Xcode bootstrap
        #expect(!SharedCacheManager.shouldSkipPackageUpdates(
            args: ["-scheme", "App", "build"],
            slotDerivedData: slotDD.path,
            currentResolvedHash: hash1,
            currentRevisions: revs1,
            recordedResolvedHash: "different-old-hash",
            bootstrappedFromXcode: false
        ))
        #expect(!SharedCacheManager.workspaceStateCoversRevisions(["other-rev"], in: slotDD.path))
    }

    @Test("sourcePackagesSnapshotBootstrapsWhenDonorSlotIsBusy")
    func sourcePackagesSnapshotBootstrapsWhenDonorSlotIsBusy() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-sp-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let repo = RepoIdentity(worktree: "/repo/wt", main: "/repo/main", dir: tmp.path)
        let slot1 = repo.slotPaths(1)
        let slot2 = repo.slotPaths(2)
        let sp1 = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("SourcePackages")
        let fm = FileManager.default
        for sub in ["repositories", "checkouts", "artifacts"] {
            try fm.createDirectory(at: sp1.appendingPathComponent(sub), withIntermediateDirectories: true)
            try Data("\(sub)-snap\n".utf8).write(to: sp1.appendingPathComponent("\(sub)/marker.txt"))
        }
        let stateObj: [String: Any] = [
            "object": [
                "dependencies": [
                    [
                        "packageRef": [
                            "location": "\(slot1.src)/Packages/CoreKit",
                            "name": "CoreKit",
                        ],
                        "state": [
                            "name": "fileSystem",
                            "path": "\(slot1.src)/Packages/CoreKit",
                        ],
                    ],
                ],
                "artifacts": [
                    ["path": "\(slot1.derivedData)/SourcePackages/artifacts/Foo.xcframework"],
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: stateObj, options: [.prettyPrinted])
            .write(to: sp1.appendingPathComponent("workspace-state.json"))

        SharedCacheManager.refreshSourcePackagesSnapshotIfNeeded(
            repo: repo,
            sourceSlot: slot1,
            packageResolvedHash: "v2:hash-abc"
        )

        try fm.createDirectory(atPath: slot1.dir, withIntermediateDirectories: true)
        let donorLock = try #require(
            KernelLock.tryAcquire(lockPath: slot1.lock, ownerPath: slot1.owner, label: "busy-donor")
        )
        defer { donorLock.release() }

        let bootstrapped = SharedCacheManager.bootstrapSourcePackagesIfNeeded(
            repo: repo,
            targetSlot: slot2,
            slotCount: 3
        )
        #expect(bootstrapped.bootstrapped)
        #expect(bootstrapped.donorPackageResolvedHash == "v2:hash-abc")

        let sp2 = URL(fileURLWithPath: slot2.derivedData).appendingPathComponent("SourcePackages")
        for sub in ["repositories", "checkouts", "artifacts"] {
            #expect(fm.fileExists(atPath: sp2.appendingPathComponent("\(sub)/marker.txt").path))
        }
        let rewrittenText = try String(contentsOf: sp2.appendingPathComponent("workspace-state.json"), encoding: .utf8)
        #expect(rewrittenText.contains("\(slot2.src)/Packages/CoreKit"))
        #expect(rewrittenText.contains("\(slot2.derivedData)/SourcePackages/artifacts/Foo.xcframework"))
        #expect(!rewrittenText.contains(slot1.src))
        #expect(!rewrittenText.contains(slot1.derivedData))
    }

    @Test("activeXcodeBuildPermitCount ignores non-xcodebuild run permits for -jobs cap")
    func activeXcodeBuildPermitCountIgnoresNonXcodeBuildPermits() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-permit-filter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pBuild = try await PermitPool.acquire(
            root: tmp.path,
            maxConcurrent: 3,
            waitSeconds: 0,
            label: "xcodebuild"
        )
        defer { pBuild.release() }
        let pRun = try await PermitPool.acquire(
            root: tmp.path,
            maxConcurrent: 3,
            waitSeconds: 0,
            label: "sleep"
        )
        defer { pRun.release() }

        let countWithRun = SlotCoordinator.activeXcodeBuildPermitCount(root: tmp.path, maxConcurrent: 3)
        #expect(countWithRun == 1)
        #expect(SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "build"],
            activePermitCount: countWithRun,
            processorCount: 10
        ).cappedJobs == nil)

        let pBuild2 = try await PermitPool.acquire(
            root: tmp.path,
            maxConcurrent: 3,
            waitSeconds: 0,
            label: "xcodebuild"
        )
        defer { pBuild2.release() }

        let countWithTwoBuilds = SlotCoordinator.activeXcodeBuildPermitCount(root: tmp.path, maxConcurrent: 3)
        #expect(countWithTwoBuilds == 2)
        #expect(SlotCoordinator.injectConcurrencyJobCapIfNeeded(
            into: ["-scheme", "MyApp", "build"],
            activePermitCount: countWithTwoBuilds,
            processorCount: 10
        ).cappedJobs == 5)
    }

    @Test("evaluatePackageResolution returns callerOverride when -clonedSourcePackagesDirPath is passed")
    func evaluatePackageResolutionCallerOverrideForClonedSourcePackages() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-pkg-override-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let sp = tmp.appendingPathComponent("SourcePackages")
        try FileManager.default.createDirectory(at: sp, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sp.appendingPathComponent("workspace-state.json"))

        let reason = SharedCacheManager.evaluatePackageResolution(
            args: ["-scheme", "App", "-clonedSourcePackagesDirPath", "/tmp/shared-sp", "build"],
            slotDerivedData: tmp.path,
            currentResolvedHash: "v2:abc",
            currentRevisions: ["rev1"],
            recordedResolvedHash: "v2:abc",
            bootstrappedFromXcode: false
        )
        #expect(reason == .callerOverride)
    }
}
