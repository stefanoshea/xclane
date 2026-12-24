import Darwin
import Foundation
import Testing

@testable import XCLaneCore
@testable import XCLaneMCP

@Suite("v0.9 Improvements", .serialized)
struct V09ImprovementsTests {
  private func makeTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("xclane-v09-\(label)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeGitRepo(at dir: URL, configJSON: String? = nil) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("public let x = 1\n".utf8).write(to: dir.appendingPathComponent("App.swift"))
    if let configJSON {
      try Data(configJSON.utf8).write(to: dir.appendingPathComponent(".xclane.json"))
    }
    _ = try ProcessRunner.runSync(
      executable: "git", arguments: ["init", "-b", "main"], cwd: dir.path)
    _ = try ProcessRunner.runSync(
      executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: dir.path)
    _ = try ProcessRunner.runSync(
      executable: "git", arguments: ["config", "user.name", "Test"], cwd: dir.path)
    _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: dir.path)
    _ = try ProcessRunner.runSync(
      executable: "git", arguments: ["commit", "-m", "init"], cwd: dir.path)
  }

  private func writeMinimalXcodeProject(
    at repoDir: URL,
    projectName: String = "Demo",
    schemeName: String,
    sdkRoot: String,
    includeUnitAndUITests: Bool = false
  ) throws {
    let fm = FileManager.default
    let projURL = repoDir.appendingPathComponent("\(projectName).xcodeproj")
    let schemesURL = projURL.appendingPathComponent("xcshareddata/xcschemes")
    try fm.createDirectory(at: schemesURL, withIntermediateDirectories: true)

    var pbx = """
      // !$*UTF8*$!
      {
          archiveVersion = 1;
          objectVersion = 56;
          objects = {
      /* Begin PBXNativeTarget section */
              APP_TARGET /* \(schemeName) */ = {
                  isa = PBXNativeTarget;
                  buildConfigurationList = APP_CL;
                  name = "\(schemeName)";
                  productType = "com.apple.product-type.application";
              };
      """

    if includeUnitAndUITests {
      pbx += """

              UNIT_TARGET /* AppTests */ = {
                  isa = PBXNativeTarget;
                  buildConfigurationList = UNIT_CL;
                  name = AppTests;
                  productType = "com.apple.product-type.bundle.unit-test";
              };
              UI_TARGET /* AppUITests */ = {
                  isa = PBXNativeTarget;
                  buildConfigurationList = UI_CL;
                  name = AppUITests;
                  productType = "com.apple.product-type.bundle.ui-testing";
              };
        """
    }

    pbx += """

      /* End PBXNativeTarget section */
      /* Begin XCBuildConfiguration section */
              APP_CFG = {
                  isa = XCBuildConfiguration;
                  buildSettings = {
                      SDKROOT = \(sdkRoot);
                  };
                  name = Debug;
              };
      """

    if includeUnitAndUITests {
      pbx += """

              UNIT_CFG = {
                  isa = XCBuildConfiguration;
                  buildSettings = {
                      SDKROOT = \(sdkRoot);
                  };
                  name = Debug;
              };
              UI_CFG = {
                  isa = XCBuildConfiguration;
                  buildSettings = {
                      SDKROOT = \(sdkRoot);
                  };
                  name = Debug;
              };
        """
    }

    pbx += """

      /* End XCBuildConfiguration section */
      /* Begin XCConfigurationList section */
              APP_CL = {
                  isa = XCConfigurationList;
                  buildConfigurations = (
                      APP_CFG,
                  );
                  defaultConfigurationName = Debug;
              };
      """

    if includeUnitAndUITests {
      pbx += """

              UNIT_CL = {
                  isa = XCConfigurationList;
                  buildConfigurations = (
                      UNIT_CFG,
                  );
                  defaultConfigurationName = Debug;
              };
              UI_CL = {
                  isa = XCConfigurationList;
                  buildConfigurations = (
                      UI_CFG,
                  );
                  defaultConfigurationName = Debug;
              };
        """
    }

    pbx += """

      /* End XCConfigurationList section */
          };
          rootObject = ROOT;
      }
      """
    try Data(pbx.utf8).write(to: projURL.appendingPathComponent("project.pbxproj"))

    let testablesXML: String
    if includeUnitAndUITests {
      testablesXML = """
            <TestableReference skipped = "NO">
                <BuildableReference
                    BuildableIdentifier = "primary"
                    BlueprintIdentifier = "UNIT_TARGET"
                    BuildableName = "AppTests.xctest"
                    BlueprintName = "AppTests"
                    ReferencedContainer = "container:\(projectName).xcodeproj">
                </BuildableReference>
            </TestableReference>
            <TestableReference skipped = "NO">
                <BuildableReference
                    BuildableIdentifier = "primary"
                    BlueprintIdentifier = "UI_TARGET"
                    BuildableName = "AppUITests.xctest"
                    BlueprintName = "AppUITests"
                    ReferencedContainer = "container:\(projectName).xcodeproj">
                </BuildableReference>
            </TestableReference>
        """
    } else {
      testablesXML = ""
    }

    let schemeXML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <Scheme version = "1.7">
          <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
              <BuildActionEntries>
                  <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
                      <BuildableReference
                          BuildableIdentifier = "primary"
                          BlueprintIdentifier = "APP_TARGET"
                          BuildableName = "\(schemeName).app"
                          BlueprintName = "\(schemeName)"
                          ReferencedContainer = "container:\(projectName).xcodeproj">
                      </BuildableReference>
                  </BuildActionEntry>
              </BuildActionEntries>
          </BuildAction>
          <TestAction buildConfiguration = "Debug">
              <Testables>
      \(testablesXML)
              </Testables>
          </TestAction>
          <LaunchAction buildConfiguration = "Debug">
              <BuildableProductRunnable>
                  <BuildableReference
                      BuildableIdentifier = "primary"
                      BlueprintIdentifier = "APP_TARGET"
                      BuildableName = "\(schemeName).app"
                      BlueprintName = "\(schemeName)"
                      ReferencedContainer = "container:\(projectName).xcodeproj">
                  </BuildableReference>
              </BuildableProductRunnable>
          </LaunchAction>
          <ArchiveAction buildConfiguration = "Release" />
      </Scheme>
      """
    try Data(schemeXML.utf8).write(to: schemesURL.appendingPathComponent("\(schemeName).xcscheme"))
  }

  private func locateBuiltCLIBinary() throws -> String {
    let fm = FileManager.default
    var candidates: [String] = []
    if let testBundle = Bundle.allBundles.first(where: { $0.bundlePath.hasSuffix(".xctest") }) {
      candidates.append(
        testBundle.bundleURL
          .deletingLastPathComponent()
          .appendingPathComponent("xclane")
          .path
      )
    }
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    candidates.append(repoRoot.appendingPathComponent(".build/out/Products/Debug/xclane").path)
    candidates.append(repoRoot.appendingPathComponent(".build/debug/xclane").path)
    for path in candidates where fm.isExecutableFile(atPath: path) {
      return path
    }
    throw XCLaneError(
      .toolMissing,
      "Could not locate built xclane binary in candidates: \(candidates.joined(separator: ", "))"
    )
  }

  // MARK: - P0 #1: Permit metadata, FIFO wait queue, crash pruning & progress

  @Test(
    "P0 #1: LockOwner tracks jobId/childPid, PermitPool enforces FIFO order, prunes dead tickets, and reports waiters"
  )
  func permitMetadataFIFOQueueAndWaiters() async throws {
    let tempDir = try makeTempDir("p0-1-fifo")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let rootDir = tempDir.appendingPathComponent("xclane-root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)

    // Hold permit 1 and record jobId + childPid
    let held = try await PermitPool.acquire(
      root: rootDir.path,
      maxConcurrent: 1,
      waitSeconds: 2,
      label: "xcodebuild",
      worktree: repoDir.path,
      jobId: "job-holder"
    )
    held.updateOwner(childPid: 42424)

    let holders = PermitPool.activeHolders(root: rootDir.path, maxConcurrent: 1)
    #expect(holders.count == 1)
    #expect(holders[0].owner.jobId == "job-holder")
    #expect(holders[0].owner.childPid == 42424)

    // Plant a dead/crashed ticket (unlocked .waiter.lock + stale .waiter.json)
    let qDir = PermitPool.queueDir(root: rootDir.path)
    try FileManager.default.createDirectory(atPath: qDir, withIntermediateDirectories: true)
    let deadLock = URL(fileURLWithPath: qDir).appendingPathComponent(
      "0000000000000001-00000999-deadbeef.waiter.lock"
    ).path
    let deadInfo = URL(fileURLWithPath: qDir).appendingPathComponent(
      "0000000000000001-00000999-deadbeef.waiter.json"
    ).path
    try Data().write(to: URL(fileURLWithPath: deadLock))
    let deadJSON =
      #"{"id":"0000000000000001-00000999-deadbeef","kind":"permit","pid":999,"label":"dead","enqueuedAtEpochMs":1}"#
    try Data(deadJSON.utf8).write(to: URL(fileURLWithPath: deadInfo))

    let order = V09OrderBox()
    let messagesA = V09Messages()

    let taskA = Task {
      let p = try await PermitPool.acquire(
        root: rootDir.path,
        maxConcurrent: 1,
        waitSeconds: 10,
        label: "waiter-a",
        worktree: repoDir.path,
        jobId: "job-a",
        onWaitMessage: { messagesA.append($0) }
      )
      order.append("job-a")
      try? await Task.sleep(for: .milliseconds(120))
      p.release()
    }

    // Wait until waiter A is visibly enqueued (and dead ticket pruned)
    var sawA = false
    for _ in 0..<40 {
      let active = PermitPool.activeWaiters(root: rootDir.path)
      if active.contains(where: { $0.jobId == "job-a" }) {
        sawA = true
        #expect(!active.contains(where: { $0.pid == 999 }))
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(sawA)

    // StatusReport exposes waiters
    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path
    )
    let statusReport = await coordinator.status(from: repoDir.path)
    #expect(statusReport.waiters.contains(where: { $0.jobId == "job-a" }))

    // Start waiter B after A
    let taskB = Task {
      let p = try await PermitPool.acquire(
        root: rootDir.path,
        maxConcurrent: 1,
        waitSeconds: 10,
        label: "waiter-b",
        worktree: repoDir.path,
        jobId: "job-b"
      )
      order.append("job-b")
      p.release()
    }

    for _ in 0..<40 {
      if PermitPool.activeWaiters(root: rootDir.path).contains(where: { $0.jobId == "job-b" }) {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    let waitMsgs = messagesA.snapshot()
    #expect(waitMsgs.contains { $0.contains("job-holder") && $0.contains("42424") })

    held.release()
    try await taskA.value
    try await taskB.value
    #expect(order.snapshot() == ["job-a", "job-b"])
    #expect(!FileManager.default.fileExists(atPath: deadLock))
    #expect(!FileManager.default.fileExists(atPath: deadInfo))
  }

  // MARK: - P0 #2: Orphaned grandchild pipe FD drain & cancellation cleanup

  @Test(
    "P0 #2: ProcessRunner returns promptly despite orphaned grandchild holding pipe FDs, and cancellation releases locks"
  )
  func orphanedPipeDrainAndCancelCleanup() async throws {
    let tempDir = try makeTempDir("p0-2-pipe")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let pidFile = tempDir.appendingPathComponent("sleeper.pid")
    let cmd = "(sleep 15) & echo $! > \"\(pidFile.path)\"; echo DONE; exit 0"
    let start = MonotonicClock.uptimeSeconds()
    let out = try await ProcessRunner.runStreaming(
      argv: ["/bin/sh", "-c", cmd],
      cwd: tempDir.path,
      env: ProcessInfo.processInfo.environment,
      pipeDrainTimeoutSeconds: 0.4,
      onStdout: { _ in },
      onStderr: { _ in }
    )
    let elapsed = MonotonicClock.uptimeSeconds() - start

    defer {
      if let text = try? String(contentsOf: pidFile, encoding: .utf8),
        let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
        pid > 1
      {
        _ = Darwin.kill(pid, SIGKILL)
      }
    }

    #expect(out.exitCode == 0)
    #expect(out.stdout.contains("DONE"))
    #expect(elapsed < 3.0)

    // Cancellation unwinds permit and slot lock immediately
    let rootDir = tempDir.appendingPathComponent("cancel-root")
    let slotLockPath = tempDir.appendingPathComponent("slot.lock").path
    let slotOwnerPath = tempDir.appendingPathComponent("slot.owner.json").path
    let spawned = V09BoolBox()

    let task = Task {
      let permit = try await PermitPool.acquire(
        root: rootDir.path,
        maxConcurrent: 1,
        waitSeconds: 2,
        label: "cancel-test"
      )
      defer { permit.release() }
      let slotLock = try #require(
        KernelLock.tryAcquire(
          lockPath: slotLockPath, ownerPath: slotOwnerPath, label: "cancel-test")
      )
      defer { slotLock.release() }

      _ = try await ProcessRunner.runStreaming(
        argv: ["/bin/sh", "-c", "sleep 20"],
        cwd: tempDir.path,
        env: ProcessInfo.processInfo.environment,
        onSpawn: { _ in spawned.set(true) },
        onStdout: { _ in },
        onStderr: { _ in }
      )
    }

    for _ in 0..<50 where !spawned.get() {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(spawned.get())
    task.cancel()
    _ = await task.result

    // Both locks must be free right after cancellation unwinds
    #expect(PermitPool.activeHolders(root: rootDir.path, maxConcurrent: 1).isEmpty)
    let reacquired = KernelLock.tryAcquire(
      lockPath: slotLockPath, ownerPath: slotOwnerPath, label: "verify-free")
    #expect(reacquired != nil)
    reacquired?.release()
  }

  // MARK: - P0 #3: Sleep-safe monotonic stall detection & shard enumeration fallback

  @Test(
    "P0 #3: Injectable monotonic clock ignores paused uptime and triggers stall when uptime advances"
  )
  func monotonicStallDetectionAndShardEnumFallback() async throws {
    let tempDir = try makeTempDir("p0-3-stall")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // Frozen uptime simulates macOS sleep pausing CLOCK_UPTIME_RAW
    let fixedOut = try await ProcessRunner.runStreaming(
      argv: ["/bin/sh", "-c", "sleep 1.2; echo AWAKE"],
      cwd: tempDir.path,
      env: ProcessInfo.processInfo.environment,
      stallTimeoutSeconds: 1,
      nowUptime: { 100.0 },
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(fixedOut.exitCode == 0)
    #expect(fixedOut.stdout.contains("AWAKE"))

    // Advancing uptime past stall timeout with no output triggers buildStalled
    let clock = V09ClockBox(100.0)
    let spawned = V09BoolBox()
    let stallTask = Task {
      try await ProcessRunner.runStreaming(
        argv: ["/bin/sh", "-c", "sleep 15"],
        cwd: tempDir.path,
        env: ProcessInfo.processInfo.environment,
        stallTimeoutSeconds: 1,
        nowUptime: { clock.get() },
        onSpawn: { _ in spawned.set(true) },
        onStdout: { _ in },
        onStderr: { _ in }
      )
    }
    for _ in 0..<50 where !spawned.get() {
      try await Task.sleep(for: .milliseconds(20))
    }
    clock.set(105.0)
    // Simulate clock continuing to advance during the 500ms CPU sample window
    let tickTask = Task {
      for _ in 0..<10 {
        try? await Task.sleep(for: .milliseconds(150))
        clock.advance(by: 0.25)
      }
    }
    defer { tickTask.cancel() }
    do {
      _ = try await stallTask.value
      Issue.record("Expected buildStalled when monotonic uptime advanced past stallTimeoutSeconds")
    } catch let err as XCLaneError {
      #expect(err.code == .buildStalled)
    }

    // Shard phase 2 enumeration stall retries and falls back automatically to single-sim test-without-building
    let rootDir = tempDir.appendingPathComponent("shard-root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(
      at: repoDir,
      configJSON: #"{"sim":{"deviceName":"iPhone 18 Pro","osVersion":"27.2"}}"#
    )
    let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
    let slot1 = repo.slotPaths(1)
    let productsDir = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent(
      "Build/Products")

    let binDir = tempDir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let enumCountFile = tempDir.appendingPathComponent("enum-count.txt")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    let stubScript = """
      #!/bin/sh
      if echo "$*" | grep -q -- "build-for-testing"; then
          mkdir -p "\(productsDir.path)"
          printf '<plist version="1.0"><dict></dict></plist>' > "\(productsDir.path)/Demo_iphonesimulator.xctestrun"
          echo "** TEST BUILD SUCCEEDED **"
          exit 0
      fi
      if echo "$*" | grep -q -- "-enumerate-tests"; then
          echo x >> "\(enumCountFile.path)"
          sleep 10
          exit 1
      fi
      if echo "$*" | grep -q -- "test-without-building"; then
          echo "Test Case '-[AppTests.SmokeTests testOK]' passed (0.001 seconds)."
          echo "Executed 1 test, with 0 failures (0 unexpected) in 0.001 (0.002) seconds"
          echo "** TEST SUCCEEDED **"
          exit 0
      fi
      exit 0
      """
    try Data(stubScript.utf8).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)

    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(
        slots: 1,
        maxConcurrent: 1,
        yieldToXcodeGUI: false,
        simPool: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7)
      ),
      configPath: tempDir.appendingPathComponent("config.json").path,
      simctl: V09MockSimctl()
    )
    let summary = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "Demo", "test"],
        cwd: repoDir.path,
        noYield: true,
        shards: 2,
        enumerationStallTimeoutSeconds: 1,
        rawEnv: rawEnv
      ),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(summary.ok)
    #expect(summary.tests?.passed == 1)
    #expect(summary.tests?.failed == 0)
    #expect(summary.hints?.contains(where: { $0.contains("test-without-building") }) == true)
    let enumAttempts =
      (try? String(contentsOf: enumCountFile, encoding: .utf8))?.split(whereSeparator: \.isNewline)
      .count ?? 0
    #expect(enumAttempts == 2)
  }

  // MARK: - P1 #4: Flavor normalization, anti-thrashing, lane roles & watchOS detection

  @Test(
    "P1 #4: Normalizes omitted Debug configuration, protects Release/watchOS & lane roles, and detects watchOS scheme"
  )
  func flavorNormalizationRolesAndWatchOSPlatform() async throws {
    let tempDir = try makeTempDir("p1-4-flavor")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let omitted = XcodeBuildArgs.rewrite(
      args: ["-scheme", "App", "-destination", "generic/platform=iOS Simulator", "build"],
      cwd: tempDir.path,
      worktree: tempDir.path,
      slotSrc: tempDir.path,
      slotDerivedData: tempDir.appendingPathComponent("dd").path,
      defaultConfiguration: "Debug"
    )
    let explicit = XcodeBuildArgs.rewrite(
      args: [
        "-scheme", "App", "-configuration", "Debug", "-destination",
        "generic/platform=iOS Simulator", "build",
      ],
      cwd: tempDir.path,
      worktree: tempDir.path,
      slotSrc: tempDir.path,
      slotDerivedData: tempDir.appendingPathComponent("dd").path,
      defaultConfiguration: "Debug"
    )
    #expect(omitted.flavor.effectiveConfiguration == "Debug")
    #expect(omitted.flavor.isEquivalent(to: explicit.flavor))

    // Anti-thrashing & sticky lane roles
    let iosDebug = BuildFlavor(
      scheme: "App", configuration: "Debug", destinationFamily: "iOS Simulator",
      actionClass: "build", keySettingsHash: "h1")
    let iosRelease = BuildFlavor(
      scheme: "App", configuration: "Release", destinationFamily: "iOS Simulator",
      actionClass: "build", keySettingsHash: "h2")
    let watchDebug = BuildFlavor(
      scheme: "WatchApp", configuration: "Debug", destinationFamily: "watchOS Simulator",
      actionClass: "build", keySettingsHash: "h3")

    let candidates = [
      SlotCandidate(
        slotNumber: 1,
        state: SlotState(source: "/other", head: "h1", usedAtEpochMs: 100, buildFlavor: iosRelease)),
      SlotCandidate(
        slotNumber: 2,
        state: SlotState(source: "/other", head: "h2", usedAtEpochMs: 200, buildFlavor: watchDebug)),
      SlotCandidate(slotNumber: 3, state: SlotState()),
    ]
    let order = SlotSelector.orderSlots(
      candidates: candidates,
      worktree: "/wt",
      head: "h3",
      flavor: iosDebug,
      currentDirtyPaths: [],
      diffFilesBetween: { _, _ in [] }
    )
    #expect(order.first == 3)

    // Pinned role protects lane 3 from non-matching flavor
    let roleOrder = SlotSelector.orderSlots(
      candidates: [
        SlotCandidate(slotNumber: 1, state: SlotState()),
        SlotCandidate(slotNumber: 3, state: SlotState()),
      ],
      worktree: "/wt",
      head: "h",
      flavor: iosDebug,
      currentDirtyPaths: [],
      laneRoles: [LaneRoleConfig(lane: 3, configuration: "Release")],
      diffFilesBetween: { _, _ in [] }
    )
    #expect(roleOrder == [1, 3])

    // Dynamic role (lane == nil) protects MRU matching lane
    let dynamicOrder = SlotSelector.orderSlots(
      candidates: [
        SlotCandidate(
          slotNumber: 1,
          state: SlotState(
            source: "/other", head: "h1", usedAtEpochMs: 900, buildFlavor: iosRelease)),
        SlotCandidate(
          slotNumber: 2,
          state: SlotState(
            source: "/other", head: "h2", usedAtEpochMs: 100, buildFlavor: iosRelease)),
      ],
      worktree: "/wt",
      head: "h",
      flavor: iosDebug,
      currentDirtyPaths: [],
      laneRoles: [LaneRoleConfig(configuration: "Release")],
      diffFilesBetween: { _, _ in [] }
    )
    #expect(dynamicOrder == [2, 1])

    // SchemeInspector + per-platform sim config
    let repoDir = tempDir.appendingPathComponent("watch-repo")
    try makeGitRepo(
      at: repoDir,
      configJSON:
        #"{"sim":{"deviceName":"iPhone 18 Pro","watchos":{"deviceName":"Apple Watch Ultra"}}}"#
    )
    try writeMinimalXcodeProject(at: repoDir, schemeName: "WatchCompanion", sdkRoot: "watchos")

    let info = try #require(
      SchemeInspector.inspect(scheme: "WatchCompanion", repoRoot: repoDir.path))
    #expect(info.platform == "watchOS Simulator")

    let projectConfig = try ProjectConfig.load(repoRoot: repoDir.path)
    let watchDefaults = projectConfig.sim?.resolved(forPlatform: "watchOS Simulator")
    #expect(watchDefaults?.deviceName == "Apple Watch Ultra")

    let iOSOnlySim = ProjectSimConfig(deviceName: "iPhone 18 Pro")
    #expect(iOSOnlySim.resolved(forPlatform: "watchOS Simulator").deviceName == nil)

    // End-to-end watch scheme build injects watchOS Simulator, never iPhone 18 Pro
    let rootDir = tempDir.appendingPathComponent("watch-root")
    let binDir = tempDir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("watch-args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"** BUILD SUCCEEDED **\"\nexit 0\n"
        .utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path,
      simctl: V09MockSimctl()
    )
    let sum = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "WatchCompanion", "build"], cwd: repoDir.path, noYield: true,
        rawEnv: rawEnv),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(sum.ok)
    let logged = try String(contentsOf: argsLog, encoding: .utf8)
    #expect(logged.contains("generic/platform=watchOS Simulator"))
    #expect(!logged.contains("iPhone 18 Pro"))
    #expect(!logged.contains("iOS Simulator"))
  }

  // MARK: - P1 #5: Scoped --products-to, bundlesOnly & filterPatterns

  @Test("P1 #5: ProductHandout scopes to active subdir, bundlesOnly, and filterPatterns")
  func scopedProductHandout() throws {
    let tempDir = try makeTempDir("p1-5-products")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let dd = tempDir.appendingPathComponent("DerivedData")
    let products = dd.appendingPathComponent("Build/Products")
    for rel in [
      "Debug-iphonesimulator/App.app/App",
      "Debug-iphonesimulator/Extra.framework/Extra",
      "Debug-iphonesimulator/helper.o",
      "Debug-watchsimulator/Watch.app/Watch",
      "Release-iphonesimulator/Old.app/Old",
    ] {
      let fileURL = products.appendingPathComponent(rel)
      try fm.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("bin".utf8).write(to: fileURL)
    }

    let scopedDest = tempDir.appendingPathComponent("out-scoped")
    try ProductHandout.cloneProducts(
      derivedData: dd.path,
      destination: scopedDest.path,
      options: ProductHandoutOptions(activeSubdir: "Debug-iphonesimulator")
    )
    #expect(
      fm.fileExists(atPath: scopedDest.appendingPathComponent("Debug-iphonesimulator/App.app").path)
    )
    #expect(
      fm.fileExists(
        atPath: scopedDest.appendingPathComponent("Debug-iphonesimulator/helper.o").path))
    #expect(!fm.fileExists(atPath: scopedDest.appendingPathComponent("Debug-watchsimulator").path))
    #expect(
      !fm.fileExists(atPath: scopedDest.appendingPathComponent("Release-iphonesimulator").path))

    let bundlesDest = tempDir.appendingPathComponent("out-bundles")
    try ProductHandout.cloneProducts(
      derivedData: dd.path,
      destination: bundlesDest.path,
      options: ProductHandoutOptions(activeSubdir: "Debug-iphonesimulator", bundlesOnly: true)
    )
    #expect(
      fm.fileExists(
        atPath: bundlesDest.appendingPathComponent("Debug-iphonesimulator/App.app").path))
    #expect(
      fm.fileExists(
        atPath: bundlesDest.appendingPathComponent("Debug-iphonesimulator/Extra.framework").path))
    #expect(
      !fm.fileExists(
        atPath: bundlesDest.appendingPathComponent("Debug-iphonesimulator/helper.o").path))

    let filteredDest = tempDir.appendingPathComponent("out-filtered")
    try ProductHandout.cloneProducts(
      derivedData: dd.path,
      destination: filteredDest.path,
      options: ProductHandoutOptions(
        activeSubdir: "Debug-iphonesimulator", filterPatterns: ["App.app"])
    )
    #expect(
      fm.fileExists(
        atPath: filteredDest.appendingPathComponent("Debug-iphonesimulator/App.app").path))
    #expect(
      !fm.fileExists(
        atPath: filteredDest.appendingPathComponent("Debug-iphonesimulator/Extra.framework").path))
    #expect(
      !fm.fileExists(
        atPath: filteredDest.appendingPathComponent("Debug-iphonesimulator/helper.o").path))
  }

  // MARK: - P1 #6: Default build destination & physical device sim-lease skip

  @Test(
    "P1 #6: Default build destination adapts to platform and physical device disables sim leasing & sharding"
  )
  func defaultBuildDestinationAndPhysicalDeviceSkip() async throws {
    let tempDir = try makeTempDir("p1-6-dest")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(
      at: repoDir,
      configJSON: #"{"sim":{"deviceName":"iPhone 18 Pro","osVersion":"27.2"}}"#
    )
    try writeMinimalXcodeProject(at: repoDir, schemeName: "MacTool", sdkRoot: "macosx")

    let binDir = tempDir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"** BUILD SUCCEEDED **\"\nexit 0\n"
        .utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    let mockSim = V09MockSimctl()
    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(
        slots: 2,
        maxConcurrent: 2,
        yieldToXcodeGUI: false,
        simPool: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7)
      ),
      configPath: tempDir.appendingPathComponent("config.json").path,
      simctl: mockSim
    )

    // 1. iOS build without -destination defaults to generic/platform=iOS Simulator
    _ = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "App", "build"], cwd: repoDir.path, noYield: true, rawEnv: rawEnv),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    // 2. macOS scheme build does not get iOS Simulator destination injected
    _ = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "MacTool", "build"], cwd: repoDir.path, noYield: true, rawEnv: rawEnv),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    // 3. Physical device test with shards: 2 skips simulator clone leasing & sharding
    let deviceTest = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: [
          "-scheme", "App", "-destination", "platform=iOS,id=00008140-0011223344556677", "test",
        ],
        cwd: repoDir.path,
        noYield: true,
        shards: 2,
        rawEnv: rawEnv
      ),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(deviceTest.ok)
    #expect(deviceTest.simulator == nil)
    #expect(mockSim.cloneCount() == 0)

    let lines = try String(contentsOf: argsLog, encoding: .utf8)
      .split(whereSeparator: \.isNewline)
      .map(String.init)
    #expect(lines.count == 3)
    #expect(lines[0].contains("generic/platform=iOS Simulator"))
    #expect(!lines[1].contains("iOS Simulator"))
    #expect(lines[2].contains("platform=iOS,id=00008140-0011223344556677"))
    #expect(!lines[2].contains("build-for-testing"))
  }

  // MARK: - P1 #7: .xcbuilddata pruning, log caps, unused cache warnings, clean --stale-caches & project CAS config

  @Test(
    "P1 #7: Prunes .xcbuilddata, enforces log caps, warns on unused caches, cleans stale caches, and honors project CAS config"
  )
  func diskBloatAndProjectCASConfig() async throws {
    let tempDir = try makeTempDir("p1-7-disk")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(
      at: repoDir,
      configJSON: #"{"cache":{"compilationCache":true,"compilationCacheLimitMB":4096}}"#
    )
    let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
    let slot1 = repo.slotPaths(1)
    let fm = FileManager.default

    // Create 4 .xcbuilddata dirs in DerivedData
    let xcbdRoot = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent(
      "Build/Intermediates.noindex/XCBuildData")
    try fm.createDirectory(at: xcbdRoot, withIntermediateDirectories: true)
    let now = Date()
    for i in 1...4 {
      let d = xcbdRoot.appendingPathComponent("hash-\(i).xcbuilddata")
      try fm.createDirectory(at: d, withIntermediateDirectories: true)
      try Data(repeating: 0x11, count: 1024).write(to: d.appendingPathComponent("data.bin"))
      try fm.setAttributes(
        [.modificationDate: now.addingTimeInterval(TimeInterval(-400 + i * 60))],
        ofItemAtPath: d.path)
    }

    // Stub xcodebuild verifies project .xclane.json CAS config is injected automatically
    let binDir = tempDir.appendingPathComponent("bin")
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("cas-args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"** BUILD SUCCEEDED **\"\nexit 0\n"
        .utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    // Pre-stamp daily sweep so this test isolates post-build auto-pruning (keep: 2)
    // from daily sweep pruning (keep: 1).
    try fm.createDirectory(atPath: rootDir.path, withIntermediateDirectories: true)
    try Data("\(Int64(now.timeIntervalSince1970))\n".utf8).write(
      to: URL(fileURLWithPath: XCLaneLayout.sweptStampPath(root: rootDir.path))
    )

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(
        slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false, enableCompilationCache: false),
      configPath: tempDir.appendingPathComponent("config.json").path
    )
    let buildSum = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "App", "build"], cwd: repoDir.path, noYield: true, rawEnv: rawEnv),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(buildSum.ok)
    let casArgs = try String(contentsOf: argsLog, encoding: .utf8)
    #expect(casArgs.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
    #expect(casArgs.contains("COMPILATION_CACHE_LIMIT_SIZE=4G"))

    // Post-build auto-prune kept at most 2 .xcbuilddata dirs
    let afterBuildXCBD = try fm.contentsOfDirectory(atPath: xcbdRoot.path).filter {
      $0.hasSuffix(".xcbuilddata")
    }
    #expect(afterBuildXCBD.count == 2)

    // rotateLogs enforces maxBytes & maxAgeDays while protecting recent logs
    let logDir = tempDir.appendingPathComponent("logs")
    try fm.createDirectory(at: logDir, withIntermediateDirectories: true)
    let newestLog = logDir.appendingPathComponent("new.log")
    let recentBigLog = logDir.appendingPathComponent("recent-big.log")
    let oldLog = logDir.appendingPathComponent("old.log")
    try Data(repeating: 0x41, count: 2000).write(to: newestLog)
    try Data(repeating: 0x42, count: 2000).write(to: recentBigLog)
    try Data(repeating: 0x43, count: 2000).write(to: oldLog)
    try fm.setAttributes([.modificationDate: now], ofItemAtPath: newestLog.path)
    try fm.setAttributes(
      [.modificationDate: now.addingTimeInterval(-30)], ofItemAtPath: recentBigLog.path)
    try fm.setAttributes(
      [.modificationDate: now.addingTimeInterval(-10 * 86_400)], ofItemAtPath: oldLog.path)

    let rotated = Housekeeping.rotateLogs(
      in: logDir.path,
      keep: 20,
      maxBytes: 2500,
      maxAgeDays: 7,
      protectNewerThanSeconds: 600,
      now: now
    )
    #expect(rotated == 1)
    #expect(fm.fileExists(atPath: newestLog.path))
    #expect(fm.fileExists(atPath: recentBigLog.path))
    #expect(!fm.fileExists(atPath: oldLog.path))

    // unusedCacheWarnings flags oversized unused compilation & dSYM caches
    let warnings = Housekeeping.unusedCacheWarnings(
      repo: repo,
      slots: [
        SlotInfo(
          slot: 1,
          busy: false,
          status: "warm",
          holder: nil,
          source: repoDir.path,
          head: "h1",
          usedAtEpochMs: nil,
          lastCacheEnabled: false,
          buildFlavor: nil,
          dirtyCount: 0
        )
      ],
      config: UserConfig(enableCompilationCache: false, includeSimulatorDSYMs: false),
      projectConfig: nil,
      compilationCacheBytes: 300 * 1024 * 1024,
      dsymCacheBytes: 600 * 1024 * 1024
    )
    #expect(warnings.count == 2)

    // clean --stale-caches removes unused caches & prunes .xcbuilddata to 1 while keeping warm lane intact
    try fm.createDirectory(atPath: repo.compilationCacheDir, withIntermediateDirectories: true)
    try Data(repeating: 0x55, count: 4096).write(
      to: URL(fileURLWithPath: repo.compilationCacheDir).appendingPathComponent("cas.bin"))
    try fm.createDirectory(atPath: repo.dsymCacheDir, withIntermediateDirectories: true)
    try Data(repeating: 0x66, count: 4096).write(
      to: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App.dSYM"))

    let cleanReport = try Cleaner.clean(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 1, enableCompilationCache: false),
      cwd: repoDir.path,
      staleCaches: true,
      confirmed: true
    )
    #expect(cleanReport.removedLanes == 0)
    #expect(fm.fileExists(atPath: slot1.src))
    #expect(fm.fileExists(atPath: slot1.derivedData))
    let afterCleanXCBD = try fm.contentsOfDirectory(atPath: xcbdRoot.path).filter {
      $0.hasSuffix(".xcbuilddata")
    }
    #expect(afterCleanXCBD.count == 1)
  }

  // MARK: - P2 #8: CLI aliases & --cwd flag

  @Test(
    "P2 #8: Built CLI supports build/test aliases, --cwd on status/doctor, and clean --stale-caches"
  )
  func cliAliasesAndCwdFlag() throws {
    let tempDir = try makeTempDir("p2-8-cli")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cliPath = try locateBuiltCLIBinary()
    let rootDir = tempDir.appendingPathComponent("xclane-root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)

    var env = ProcessInfo.processInfo.environment
    env["XCLANE_HOME"] = rootDir.path
    env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path

    let statusOut = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["status", "--cwd", repoDir.path, "--json"],
      cwd: tempDir.path,
      env: env
    )
    #expect(statusOut.exitCode == 0)
    #expect(statusOut.stdout.contains("\"waiters\""))

    let doctorOut = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["doctor", "--cwd", repoDir.path, "--json"],
      cwd: tempDir.path,
      env: env
    )
    #expect(doctorOut.exitCode == 0)
    #expect(doctorOut.stdout.contains("\"checks\""))

    let buildHelp = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["build", "--help"],
      cwd: tempDir.path,
      env: env
    )
    #expect(buildHelp.exitCode == 0)
    #expect(buildHelp.stdout.contains("xclane build"))

    let testHelp = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["test", "--help"],
      cwd: tempDir.path,
      env: env
    )
    #expect(testHelp.exitCode == 0)
    #expect(testHelp.stdout.contains("xclane test"))

    let cleanOut = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["clean", "--stale-caches", "--cwd", repoDir.path, "--yes", "--json"],
      cwd: tempDir.path,
      env: env
    )
    #expect(cleanOut.exitCode == 0)
    let cleanJSON = try #require(
      JSONSerialization.jsonObject(with: Data(cleanOut.stdout.utf8)) as? [String: Any]
    )
    let cleanData = (cleanJSON["data"] as? [String: Any]) ?? cleanJSON
    #expect(cleanData["removedLanes"] as? Int == 0)

    // Stub xcodebuild to verify `build` / `test` forward default action while `build -- -version` does not
    let binDir = tempDir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("cli-args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"Xcode 27.2\"\nexit 0\n".utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var stubEnv = env
    stubEnv["PATH"] = "\(binDir.path):\(env["PATH"] ?? "/usr/bin:/bin")"

    let verOut = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["build", "--cwd", repoDir.path, "--no-yield", "--", "-version"],
      cwd: tempDir.path,
      env: stubEnv
    )
    #expect(verOut.exitCode == 0)
    let forwarded = try String(contentsOf: argsLog, encoding: .utf8)
    #expect(forwarded.contains("-version"))
    #expect(!forwarded.contains(" build"))
  }

  // MARK: - P2 #9: WarningBreakdown & Markdown formatting

  @Test(
    "P2 #9: DiagnosticParser classifies app/package/toolchain warnings including bare & ld warnings, and MCPMarkdownFormatter surfaces them"
  )
  func warningBreakdownAndMarkdownFormatting() {
    let repo = "/Users/dev/MyApp"
    let output = """
      \(repo)/Sources/Foo.swift:12:5: warning: unused variable 'tmp'
      \(repo)/SourcePackages/checkouts/Bar/Sources/Baz.swift:4:1: warning: deprecated API
      ld: warning: search path '/tmp/missing' not found
      warning: Run script build phase 'SwiftGen' will be run during every build
      """
    let parsed = DiagnosticParser.parse(output: output)
    let breakdown = DiagnosticParser.classifyWarnings(parsed.warnings, repoWorktree: repo)
    #expect(breakdown.appWarningCount == 1)
    #expect(breakdown.packageWarningCount == 1)
    #expect(breakdown.toolchainWarningCount == 2)

    let summary = BuildSummary(
      ok: true,
      exitCode: 0,
      slot: 1,
      durationSeconds: 3.2,
      syncedFiles: 1,
      compiledSwiftFiles: 1,
      warnings: parsed.warnings,
      warningBreakdown: breakdown,
      hints: ["Pass skipUITests: true to skip AppUITests."]
    )
    let md = MCPMarkdownFormatter.formatBuildSummary(summary, summary: "Build succeeded")
    #expect(md.contains("1 app · 1 package · 2 toolchain"))
    #expect(md.contains("[app]"))
    #expect(md.contains("unused variable 'tmp'"))
    #expect(md.contains("Pass skipUITests: true"))

    let status = StatusReport(
      root: "/tmp/xclane",
      maxConcurrent: 2,
      configuredSlots: 2,
      activePermits: [
        PermitHolder(
          permit: 1,
          owner: LockOwner(
            pid: 100, label: "xcodebuild", sinceEpochMs: 1_000, worktree: repo, childPid: 200,
            jobId: "job-abc")
        )
      ],
      waiters: [
        WaiterInfo(
          id: "w1", kind: "permit", pid: 101, jobId: "job-xyz", label: "xcodebuild", worktree: repo,
          target: "permit", enqueuedAtEpochMs: 2_000)
      ],
      gui: XcodeGUIStatus(busy: false, reasons: []),
      repoWorktree: repo,
      slots: [
        SlotInfo(
          slot: 1,
          busy: false,
          status: "warm",
          holder: nil,
          source: repo,
          sourceMissing: true,
          lastSourceExists: false,
          reusable: true,
          head: "h1",
          usedAtEpochMs: nil,
          buildFlavor: nil,
          dirtyCount: 0
        )
      ],
      simulators: []
    )
    let statusMD = MCPMarkdownFormatter.formatStatus(status, summary: "1/2 permits busy")
    #expect(statusMD.contains("job-abc"))
    #expect(statusMD.contains("child `200`"))
    #expect(statusMD.contains("Wait Queue (1)"))
    #expect(statusMD.contains("job-xyz"))
    #expect(statusMD.contains("reusable"))
  }

  // MARK: - P2 #10: Parallel APFSStorageAccounting, reusable fields & UI test awareness

  @Test(
    "P2 #10: Parallel APFSStorageAccounting deduplicates clones accurately, status clarifies reusable lanes, and UI test target hint/skip works"
  )
  func parallelAccountingReusableStatusAndUITestSkip() async throws {
    let tempDir = try makeTempDir("p2-10-polish")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let b1 = tempDir.appendingPathComponent("b1")
    let b2 = tempDir.appendingPathComponent("b2")
    let b3 = tempDir.appendingPathComponent("b3")
    let b4 = tempDir.appendingPathComponent("b4")
    for b in [b1, b2, b3, b4] {
      try fm.createDirectory(at: b, withIntermediateDirectories: true)
    }
    let payload = Data(repeating: 0x33, count: 2_097_152)
    let srcFile = b1.appendingPathComponent("shared.bin").path
    try payload.write(to: URL(fileURLWithPath: srcFile))
    for b in [b2, b3, b4] {
      #expect(Darwin.clonefile(srcFile, b.appendingPathComponent("shared.bin").path, 0) == 0)
    }

    let accounting = APFSStorageAccounting.measure(buckets: [
      .init(key: "b1", path: b1.path),
      .init(key: "b2", path: b2.path),
      .init(key: "b3", path: b3.path),
      .init(key: "b4", path: b4.path),
    ])
    #expect(accounting.totalApparentBytes >= 8_000_000)
    #expect(accounting.totalUniqueBytes >= 1_900_000 && accounting.totalUniqueBytes <= 2_300_000)

    // Reusable warm lane whose source worktree was deleted
    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)
    let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
    let slot1 = repo.slotPaths(1)
    try fm.createDirectory(atPath: slot1.src, withIntermediateDirectories: true)
    try SlotState(
      source: tempDir.appendingPathComponent("deleted-worktree").path,
      head: "abc123",
      usedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000),
      buildFlavor: BuildFlavor(
        scheme: "App", configuration: "Debug", destinationFamily: "iOS Simulator",
        actionClass: "build", keySettingsHash: "k")
    ).save(to: slot1.state)

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path,
      simctl: V09MockSimctl()
    )
    let st = await coordinator.status(from: repoDir.path)
    let info1 = try #require(st.slots.first)
    #expect(info1.lastSourceExists == false)
    #expect(info1.reusable == true)

    // UI test target hint & --skip-ui-tests
    try writeMinimalXcodeProject(
      at: repoDir, schemeName: "FullApp", sdkRoot: "iphoneos", includeUnitAndUITests: true)
    let binDir = tempDir.appendingPathComponent("bin")
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("ui-args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"** TEST SUCCEEDED **\"\nexit 0\n"
        .utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    let hintedRun = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "FullApp", "-only-testing:AppTests", "test"],
        cwd: repoDir.path,
        noYield: true,
        rawEnv: rawEnv
      ),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(hintedRun.ok)
    #expect(hintedRun.hints?.contains(where: { $0.contains("AppUITests") }) == true)

    let skippedRun = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "FullApp", "-only-testing:AppTests", "test"],
        cwd: repoDir.path,
        noYield: true,
        skipUITests: true,
        rawEnv: rawEnv
      ),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(skippedRun.ok)
    let uiLines = try String(contentsOf: argsLog, encoding: .utf8)
      .split(whereSeparator: \.isNewline)
      .map(String.init)
    #expect(uiLines.count == 2)
    #expect(uiLines[1].contains("-skip-testing:AppUITests"))
  }

  // MARK: - Round 1 Code Review Regression Tests

  @Test(
    "Review Fix 1: ProcessRunner.drainPipe stops promptly even when orphaned grandchild keeps writing"
  )
  func drainPipeStopsOnChattyOrphanedGrandchild() async throws {
    let tempDir = try makeTempDir("fix1-chatty-pipe")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let pidFile = tempDir.appendingPathComponent("spammer.pid")
    let cmd =
      "(while true; do echo SPAM; sleep 0.02; done) & echo $! > \"\(pidFile.path)\"; echo DONE; exit 0"
    let start = MonotonicClock.uptimeSeconds()
    let out = try await ProcessRunner.runStreaming(
      argv: ["/bin/sh", "-c", cmd],
      cwd: tempDir.path,
      env: ProcessInfo.processInfo.environment,
      pipeDrainTimeoutSeconds: 0.3,
      onStdout: { _ in },
      onStderr: { _ in }
    )
    let elapsed = MonotonicClock.uptimeSeconds() - start

    defer {
      if let text = try? String(contentsOf: pidFile, encoding: .utf8),
        let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
        pid > 1
      {
        _ = Darwin.kill(pid, SIGKILL)
      }
    }

    #expect(out.exitCode == 0)
    #expect(out.stdout.contains("DONE"))
    #expect(elapsed < 2.5)
  }

  @Test(
    "Review Fix 2: SchemeInspector blocks path traversal, outside absolute containers, and symlink escapes"
  )
  func schemeInspectorContainment() throws {
    let tempDir = try makeTempDir("fix2-containment")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let repoDir = tempDir.appendingPathComponent("repo")
    let outsideDir = tempDir.appendingPathComponent("outside")
    try makeGitRepo(at: repoDir)
    try writeMinimalXcodeProject(
      at: outsideDir, projectName: "Outside", schemeName: "SecretApp", sdkRoot: "watchos")

    // Traversal scheme name rejected
    #expect(
      SchemeInspector.inspect(scheme: "../../outside/SecretApp", repoRoot: repoDir.path) == nil)
    #expect(SchemeInspector.inspect(scheme: "foo/bar", repoRoot: repoDir.path) == nil)
    #expect(SchemeInspector.inspect(scheme: "..", repoRoot: repoDir.path) == nil)

    // Absolute container outside repoRoot rejected
    let absOutsideProj = outsideDir.appendingPathComponent("Outside.xcodeproj").path
    #expect(
      SchemeInspector.inspect(
        scheme: "SecretApp",
        repoRoot: repoDir.path,
        containerRelativePath: absOutsideProj
      ) == nil
    )

    // Symlinked .xcodeproj pointing outside repoRoot rejected
    let symProj = repoDir.appendingPathComponent("Linked.xcodeproj")
    try fm.createSymbolicLink(atPath: symProj.path, withDestinationPath: absOutsideProj)
    #expect(
      SchemeInspector.inspect(
        scheme: "SecretApp",
        repoRoot: repoDir.path,
        containerRelativePath: "Linked.xcodeproj"
      ) == nil
    )
    try fm.removeItem(at: symProj)

    // Symlinked .xcscheme inside valid .xcodeproj pointing outside repoRoot rejected
    try writeMinimalXcodeProject(
      at: repoDir, projectName: "Local", schemeName: "LocalApp", sdkRoot: "iphoneos")
    let symScheme = repoDir.appendingPathComponent(
      "Local.xcodeproj/xcshareddata/xcschemes/Escaped.xcscheme")
    let outsideScheme = outsideDir.appendingPathComponent(
      "Outside.xcodeproj/xcshareddata/xcschemes/SecretApp.xcscheme")
    try fm.createSymbolicLink(atPath: symScheme.path, withDestinationPath: outsideScheme.path)
    #expect(SchemeInspector.inspect(scheme: "Escaped", repoRoot: repoDir.path) == nil)

    // Valid in-repo relative container still works
    let validInfo = try #require(
      SchemeInspector.inspect(
        scheme: "LocalApp",
        repoRoot: repoDir.path,
        containerRelativePath: "Local.xcodeproj"
      )
    )
    #expect(validInfo.platform == "iOS Simulator")
  }

  @Test(
    "Review Fix 3: Cleaner.cleanStaleCaches --all only records repos where something was actually cleaned"
  )
  func cleanStaleCachesAllRemovedReposAccuracy() throws {
    let tempDir = try makeTempDir("fix3-clean-all")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let rootDir = tempDir.appendingPathComponent("root")
    let repo1Dir = tempDir.appendingPathComponent("repo1")
    let repo2Dir = tempDir.appendingPathComponent("repo2")
    try makeGitRepo(at: repo1Dir)
    try makeGitRepo(at: repo2Dir)
    let repo1 = try GitClient.resolveRepo(from: repo1Dir.path, root: rootDir.path)
    let repo2 = try GitClient.resolveRepo(from: repo2Dir.path, root: rootDir.path)
    Housekeeping.recordRepo(repo1)
    Housekeeping.recordRepo(repo2)

    // Populate stale compilation-cache only in repo1; leave repo2 completely empty
    try fm.createDirectory(atPath: repo1.compilationCacheDir, withIntermediateDirectories: true)
    try Data(repeating: 0xAA, count: 2048).write(
      to: URL(fileURLWithPath: repo1.compilationCacheDir).appendingPathComponent("cas.bin")
    )
    try fm.createDirectory(atPath: repo2.dir, withIntermediateDirectories: true)

    let report = try Cleaner.clean(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 1, enableCompilationCache: false),
      cwd: repo1Dir.path,
      all: true,
      staleCaches: true,
      confirmed: true
    )
    #expect(report.removedRepos.contains(repo1.main))
    #expect(!report.removedRepos.contains(repo2.main))
  }

  @Test("Review Fix 4: SlotCoordinator.acquireSlot enforces FIFO order for pinned lane waiters")
  func laneFIFOEnforcementPinnedWaiters() async throws {
    let tempDir = try makeTempDir("fix4-lane-fifo")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)
    let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
    let slot1 = repo.slotPaths(1)
    let laneQueueDir = URL(fileURLWithPath: repo.slotsDir).appendingPathComponent("queue").path

    let held = try #require(
      KernelLock.tryAcquire(lockPath: slot1.lock, ownerPath: slot1.owner, label: "holder")
    )

    let order = V09OrderBox()
    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 2, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path
    )

    let taskA = Task {
      _ = try await coordinator.runCommand(
        CommandRunRequest(
          command: ["/bin/sh", "-c", "sleep 0.15; echo A"],
          cwd: repoDir.path,
          requestedSlot: 1,
          waitSeconds: 10,
          noYield: true,
          jobId: "lane-a"
        ),
        onStdout: { _ in },
        onStderr: { _ in }
      )
      order.append("lane-a")
    }

    var sawA = false
    for _ in 0..<80 {
      if WaitQueue.activeWaiters(in: laneQueueDir).contains(where: { $0.jobId == "lane-a" }) {
        sawA = true
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(sawA)

    let taskB = Task {
      _ = try await coordinator.runCommand(
        CommandRunRequest(
          command: ["/bin/sh", "-c", "echo B"],
          cwd: repoDir.path,
          requestedSlot: 1,
          waitSeconds: 10,
          noYield: true,
          jobId: "lane-b"
        ),
        onStdout: { _ in },
        onStderr: { _ in }
      )
      order.append("lane-b")
    }

    for _ in 0..<80 {
      if WaitQueue.activeWaiters(in: laneQueueDir).contains(where: { $0.jobId == "lane-b" }) {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    held.release()
    try await taskA.value
    try await taskB.value
    #expect(order.snapshot() == ["lane-a", "lane-b"])
  }

  @Test(
    "Review Fix 5: PermitPool releases FIFO ticket while yielding to GUI so no-yield waiter proceeds"
  )
  func permitPoolDropsTicketWhileYielding() async throws {
    let tempDir = try makeTempDir("fix5-gui-yield")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let rootDir = tempDir.appendingPathComponent("root")
    let held = try await PermitPool.acquire(
      root: rootDir.path,
      maxConcurrent: 1,
      waitSeconds: 2,
      label: "holder"
    )

    let yieldFlag = V09BoolBox()
    let order = V09OrderBox()

    let taskA = Task {
      let p = try await PermitPool.acquire(
        root: rootDir.path,
        maxConcurrent: 1,
        waitSeconds: 10,
        label: "yielding-a",
        jobId: "yield-a",
        beforeAttempt: {
          while yieldFlag.get() {
            try await Task.sleep(for: .milliseconds(25))
          }
        },
        isYieldBlocked: { yieldFlag.get() }
      )
      order.append("yield-a")
      p.release()
    }

    var sawA = false
    for _ in 0..<80 {
      if PermitPool.activeWaiters(root: rootDir.path).contains(where: { $0.jobId == "yield-a" }) {
        sawA = true
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(sawA)

    yieldFlag.set(true)

    let taskB = Task {
      let p = try await PermitPool.acquire(
        root: rootDir.path,
        maxConcurrent: 1,
        waitSeconds: 10,
        label: "noyield-b",
        jobId: "noyield-b"
      )
      order.append("noyield-b")
      p.release()
    }

    for _ in 0..<80 {
      if PermitPool.activeWaiters(root: rootDir.path).contains(where: { $0.jobId == "noyield-b" }) {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    held.release()
    try await taskB.value
    #expect(order.snapshot() == ["noyield-b"])

    yieldFlag.set(false)
    try await taskA.value
    #expect(order.snapshot() == ["noyield-b", "yield-a"])
  }

  @Test(
    "Review Fix 9: listSlots(from:sizes:true) uses parallel APFS clone-aware sizing across lanes")
  func listSlotsParallelSizes() throws {
    let tempDir = try makeTempDir("fix9-list-sizes")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)
    let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)

    let slot1 = repo.slotPaths(1)
    let slot2 = repo.slotPaths(2)
    let cas1 = SharedCacheManager.laneCompilationCacheDir(for: slot1)
    let cas2 = SharedCacheManager.laneCompilationCacheDir(for: slot2)
    for d in [slot1.src, slot2.src, cas1, cas2] {
      try fm.createDirectory(atPath: d, withIntermediateDirectories: true)
    }

    let payload = Data(repeating: 0x5A, count: 1_048_576)
    let f1 = URL(fileURLWithPath: slot1.src).appendingPathComponent("a.bin").path
    let f2 = URL(fileURLWithPath: slot2.src).appendingPathComponent("a.bin").path
    try payload.write(to: URL(fileURLWithPath: f1))
    #expect(Darwin.clonefile(f1, f2, 0) == 0)

    let casPayload = Data(repeating: 0x6B, count: 524_288)
    try casPayload.write(to: URL(fileURLWithPath: cas1).appendingPathComponent("cas.bin"))

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 2, maxConcurrent: 2, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path
    )
    let infos = try coordinator.listSlots(from: repoDir.path, sizes: true)
    #expect(infos.count == 2)
    let lane1 = try #require(infos.first { $0.slot == 1 })
    let lane2 = try #require(infos.first { $0.slot == 2 })
    #expect((lane1.compilationCacheBytes ?? 0) >= 500_000)
    #expect((lane2.compilationCacheBytes ?? 0) == 0)
    // Shared 1 MB file counted once across lane 1 and lane 2 + 0.5 MB CAS on lane 1
    let combined = (lane1.sizeBytes ?? 0) + (lane2.sizeBytes ?? 0)
    #expect(combined >= 1_400_000 && combined <= 1_800_000)
  }

  // MARK: - Round 2 Code Review Regression Tests

  @Test(
    "Round 2 Fix 1: Pinned requestedSlot > config.slots does not deadlock behind unpinned waiter")
  func pinnedLaneOutsidePoolDoesNotDeadlockBehindAnyWaiter() async throws {
    let tempDir = try makeTempDir("r2-fix1-pool")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)
    let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
    let laneQueueDir = URL(fileURLWithPath: repo.slotsDir).appendingPathComponent("queue").path

    let slot1 = repo.slotPaths(1)
    let slot2 = repo.slotPaths(2)
    let hold1 = try #require(
      KernelLock.tryAcquire(lockPath: slot1.lock, ownerPath: slot1.owner, label: "hold1")
    )
    let hold2 = try #require(
      KernelLock.tryAcquire(lockPath: slot2.lock, ownerPath: slot2.owner, label: "hold2")
    )

    let order = V09OrderBox()
    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 2, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path
    )

    let taskAny = Task {
      _ = try await coordinator.runCommand(
        CommandRunRequest(
          command: ["/bin/sh", "-c", "echo ANY"],
          cwd: repoDir.path,
          waitSeconds: 10,
          noYield: true,
          jobId: "any-waiter"
        ),
        onStdout: { _ in },
        onStderr: { _ in }
      )
      order.append("any-waiter")
    }

    var sawAny = false
    for _ in 0..<80 {
      if WaitQueue.activeWaiters(in: laneQueueDir).contains(where: { $0.jobId == "any-waiter" }) {
        sawAny = true
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(sawAny)

    let taskLane2 = Task {
      _ = try await coordinator.runCommand(
        CommandRunRequest(
          command: ["/bin/sh", "-c", "echo LANE2"],
          cwd: repoDir.path,
          requestedSlot: 2,
          waitSeconds: 10,
          noYield: true,
          jobId: "lane2-waiter"
        ),
        onStdout: { _ in },
        onStderr: { _ in }
      )
      order.append("lane2-waiter")
    }

    for _ in 0..<80 {
      if WaitQueue.activeWaiters(in: laneQueueDir).contains(where: { $0.jobId == "lane2-waiter" }) {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    // Release ONLY lane 2 while lane 1 stays held: lane2-waiter must complete immediately
    hold2.release()
    try await taskLane2.value
    #expect(order.snapshot() == ["lane2-waiter"])

    hold1.release()
    try await taskAny.value
    #expect(order.snapshot() == ["lane2-waiter", "any-waiter"])
  }

  @Test("Round 2 Fix 2: rotateLogs protects concurrent fresh logs even past keep count")
  func rotateLogsProtectsFreshLogsPastKeepCount() throws {
    let tempDir = try makeTempDir("r2-fix2-logs")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let logsDir = tempDir.appendingPathComponent("logs")
    try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
    let now = Date()
    for i in 1...25 {
      let logFile = logsDir.appendingPathComponent("shard-\(i).log")
      try Data("ok\n".utf8).write(to: logFile)
      try fm.setAttributes(
        [.modificationDate: now.addingTimeInterval(TimeInterval(-i))], ofItemAtPath: logFile.path)
    }

    let rotated = Housekeeping.rotateLogs(
      in: logsDir.path,
      keep: 20,
      maxBytes: 50_000_000,
      maxAgeDays: 7,
      protectNewerThanSeconds: 600,
      now: now
    )
    #expect(rotated == 0)
    #expect((try fm.contentsOfDirectory(atPath: logsDir.path)).count == 25)
  }

  @Test(
    "Round 2 Fix 3: warmSlots matches custom LaunchAction configuration (Staging) as already_warm")
  func warmSlotsMatchesCustomLaunchActionConfiguration() async throws {
    let tempDir = try makeTempDir("r2-fix3-warm")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)
    try writeMinimalXcodeProject(
      at: repoDir, projectName: "Stage", schemeName: "StageApp", sdkRoot: "iphoneos")
    let schemeURL = repoDir.appendingPathComponent(
      "Stage.xcodeproj/xcshareddata/xcschemes/StageApp.xcscheme")
    let schemeText = try String(contentsOf: schemeURL, encoding: .utf8)
      .replacingOccurrences(
        of: #"<LaunchAction buildConfiguration = "Debug">"#,
        with: #"<LaunchAction buildConfiguration = "Staging">"#
      )
    try Data(schemeText.utf8).write(to: schemeURL)

    let binDir = tempDir.appendingPathComponent("bin")
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data("#!/bin/sh\necho \"** BUILD SUCCEEDED **\"\nexit 0\n".utf8).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false),
      configPath: tempDir.appendingPathComponent("config.json").path,
      simctl: V09MockSimctl()
    )

    let buildSum = try await coordinator.runXcodebuild(
      XcodeBuildRunRequest(
        args: ["-scheme", "StageApp", "build"],
        cwd: repoDir.path,
        noYield: true,
        rawEnv: rawEnv
      ),
      onStdout: { _ in },
      onStderr: { _ in }
    )
    #expect(buildSum.ok)

    let warmReport = try await coordinator.warmSlots(
      SlotWarmRequest(
        cwd: repoDir.path,
        slot: 1,
        noYield: true,
        rawEnv: rawEnv
      )
    )
    #expect(warmReport.ok)
    #expect(warmReport.entries.first?.status == "already_warm")
  }

  @Test("Round 2 Fix 4: ProductHandout fallback preserves .xctestrun under bundlesOnly")
  func productHandoutFallbackPreservesXCTestRun() throws {
    let tempDir = try makeTempDir("r2-fix4-xctestrun")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let dd = tempDir.appendingPathComponent("DerivedData")
    let products = dd.appendingPathComponent("Build/Products")
    try fm.createDirectory(
      at: products.appendingPathComponent("App.app"), withIntermediateDirectories: true)
    try Data("bin".utf8).write(to: products.appendingPathComponent("App.app/App"))
    try Data("obj".utf8).write(to: products.appendingPathComponent("helper.o"))
    try Data("<plist/>".utf8).write(to: products.appendingPathComponent("Demo.xctestrun"))

    let dest = tempDir.appendingPathComponent("out")
    try ProductHandout.cloneProducts(
      derivedData: dd.path,
      destination: dest.path,
      options: ProductHandoutOptions(activeSubdir: "Debug-iphonesimulator", bundlesOnly: true)
    )
    #expect(fm.fileExists(atPath: dest.appendingPathComponent("App.app").path))
    #expect(fm.fileExists(atPath: dest.appendingPathComponent("Demo.xctestrun").path))
    #expect(!fm.fileExists(atPath: dest.appendingPathComponent("helper.o").path))
  }

  @Test("Round 2 Fix 5: CLI build -scheme clean still appends default build action")
  func cliBuildSchemeNamedCleanAppendsBuildAction() throws {
    let tempDir = try makeTempDir("r2-fix5-cli-scheme")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cliPath = try locateBuiltCLIBinary()
    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)

    let binDir = tempDir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"** BUILD SUCCEEDED **\"\nexit 0\n"
        .utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)

    var env = ProcessInfo.processInfo.environment
    env["XCLANE_HOME"] = rootDir.path
    env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path
    env["PATH"] = "\(binDir.path):\(env["PATH"] ?? "/usr/bin:/bin")"

    let out = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: ["build", "--cwd", repoDir.path, "--no-yield", "-scheme", "clean"],
      cwd: tempDir.path,
      env: env
    )
    #expect(out.exitCode == 0)
    let forwarded = try String(contentsOf: argsLog, encoding: .utf8)
    #expect(forwarded.contains("-scheme clean"))
    #expect(forwarded.contains(" build"))
  }

  // MARK: - Round 3 Final Gate Regression Tests

  @Test("Round 3 Fix 1: warmSlots explicit test args keep preview/execution simSlot in parity")
  func warmSlotsExplicitTestArgsParity() async throws {
    let tempDir = try makeTempDir("r3-fix1-warm-test")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fm = FileManager.default
    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(
      at: repoDir,
      configJSON: #"{"sim":{"deviceName":"iPhone 18 Pro","osVersion":"27.2"}}"#
    )
    let binDir = tempDir.appendingPathComponent("bin")
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data("#!/bin/sh\necho \"** BUILD SUCCEEDED **\"\nexit 0\n".utf8).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)
    var rawEnv = ProcessInfo.processInfo.environment
    rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

    let coordinator = SlotCoordinator(
      root: rootDir.path,
      config: UserConfig(
        slots: 1,
        maxConcurrent: 1,
        yieldToXcodeGUI: false,
        simPool: SimPoolConfig(autoLease: true, maxClones: 1, idleDays: 7)
      ),
      configPath: tempDir.appendingPathComponent("config.json").path,
      simctl: V09MockSimctl()
    )

    let first = try await coordinator.warmSlots(
      SlotWarmRequest(
        cwd: repoDir.path,
        slot: 1,
        noYield: true,
        explicitArgs: ["-scheme", "App", "test"],
        rawEnv: rawEnv
      )
    )
    #expect(first.ok)
    #expect(first.entries.first?.status == "warmed")

    let second = try await coordinator.warmSlots(
      SlotWarmRequest(
        cwd: repoDir.path,
        slot: 1,
        noYield: true,
        explicitArgs: ["-scheme", "App", "test"],
        rawEnv: rawEnv
      )
    )
    #expect(second.ok)
    #expect(second.entries.first?.status == "already_warm")
  }

  @Test(
    "Round 3 Fix 2: extractActions skips values of parallel/coverage/locale flags and CLI test forwards test action"
  )
  func extractActionsSkipsNewValueTakingFlags() throws {
    let args = [
      "-scheme", "App",
      "-parallel-testing-enabled", "NO",
      "-maximum-parallel-testing-workers", "4",
      "-enableCodeCoverage", "YES",
      "-testLanguage", "en",
      "-testRegion", "US",
    ]
    #expect(XcodeBuildArgs.extractActions(from: args).isEmpty)

    let tempDir = try makeTempDir("r3-fix2-cli-test")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cliPath = try locateBuiltCLIBinary()
    let rootDir = tempDir.appendingPathComponent("root")
    let repoDir = tempDir.appendingPathComponent("repo")
    try makeGitRepo(at: repoDir)

    let binDir = tempDir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let argsLog = tempDir.appendingPathComponent("args.log")
    let stubPath = binDir.appendingPathComponent("xcodebuild")
    try Data(
      "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"\(argsLog.path)\"\necho \"** TEST SUCCEEDED **\"\nexit 0\n"
        .utf8
    ).write(to: stubPath)
    _ = Darwin.chmod(stubPath.path, 0o755)

    var env = ProcessInfo.processInfo.environment
    env["XCLANE_HOME"] = rootDir.path
    env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path
    env["PATH"] = "\(binDir.path):\(env["PATH"] ?? "/usr/bin:/bin")"

    let out = try ProcessRunner.runSync(
      executable: cliPath,
      arguments: [
        "test", "--cwd", repoDir.path, "--no-yield", "--no-sim-lane",
        "-scheme", "App", "-parallel-testing-enabled", "NO",
      ],
      cwd: tempDir.path,
      env: env
    )
    #expect(out.exitCode == 0)
    let forwarded = try String(contentsOf: argsLog, encoding: .utf8)
    #expect(forwarded.contains("-parallel-testing-enabled NO"))
    #expect(forwarded.contains(" test"))
  }
}

private final class V09OrderBox: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String] = []
  func append(_ v: String) {
    lock.lock()
    values.append(v)
    lock.unlock()
  }
  func snapshot() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

private final class V09Messages: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String] = []
  func append(_ v: String) {
    lock.lock()
    values.append(v)
    lock.unlock()
  }
  func snapshot() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

private final class V09BoolBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  func set(_ v: Bool) {
    lock.lock()
    value = v
    lock.unlock()
  }
  func get() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private final class V09ClockBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Double
  init(_ initial: Double) { value = initial }
  func set(_ v: Double) {
    lock.lock()
    value = v
    lock.unlock()
  }
  func advance(by delta: Double) {
    lock.lock()
    value += delta
    lock.unlock()
  }
  func get() -> Double {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private final class V09MockSimctl: SimctlRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var devices: [SimctlDevice] = [
    SimctlDevice(
      udid: "BASELINE-PRO",
      name: "iPhone 18 Pro",
      state: "Shutdown",
      isAvailable: true,
      runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
      deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
    )
  ]
  private var cloneSeq = 0

  func cloneCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return cloneSeq
  }

  func listDevices() throws(XCLaneError) -> [SimctlDevice] {
    lock.lock()
    defer { lock.unlock() }
    return devices
  }

  func listRuntimes() throws(XCLaneError) -> [SimctlRuntime] {
    [
      SimctlRuntime(
        identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
        name: "iOS 27.2",
        version: "27.2",
        platform: "iOS",
        isAvailable: true
      )
    ]
  }

  func clone(udid: String, newName: String) throws(XCLaneError) -> String {
    lock.lock()
    defer { lock.unlock() }
    cloneSeq += 1
    let clonedUDID = "CLONE-UDID-\(cloneSeq)"
    devices.append(
      SimctlDevice(
        udid: clonedUDID,
        name: newName,
        state: "Shutdown",
        isAvailable: true,
        runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
        deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
      )
    )
    return clonedUDID
  }

  func create(name: String, deviceTypeIdentifier: String, runtimeIdentifier: String)
    throws(XCLaneError) -> String
  {
    try clone(udid: "BASELINE-PRO", newName: name)
  }

  func boot(udid: String) throws(XCLaneError) {}
  func shutdown(udid: String) throws(XCLaneError) {}
  func delete(udid: String) throws(XCLaneError) {}
}
