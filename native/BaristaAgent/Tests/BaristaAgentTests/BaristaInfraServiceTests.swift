import BaristaCore
@testable import barista_agent
import XCTest

final class BaristaInfraServiceTests: XCTestCase {
  func testParseTrainingRunsDownsamplingFailureDetectionAndTailLog() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("barista-infra-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let runDir = root.appendingPathComponent("zelda-v2p2-wave3-20261125", isDirectory: true)
    try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)

    var jsonl = #"{"type":"train_start","total_steps":200,"gpu_name":"NVIDIA GeForce RTX 5090","timestamp":"2026-11-26T03:21:39Z"}"# + "\n"
    for i in 1...120 {
      let step = i
      let loss = max(0.1, 0.8 - Double(i) * 0.005)
      jsonl += #"{"type":"metrics","step":\#(step),"epoch":\#(Double(i) * 0.005),"loss":\#(loss),"max_mem_allocated_mib":22724,"max_mem_reserved_mib":31852,"timestamp":"2026-11-26T03:30:00Z"}"# + "\n"
    }
    try jsonl.write(to: runDir.appendingPathComponent("metrics.jsonl"), atomically: true, encoding: .utf8)

    let gpuCSV = "\u{feff}2026/11/25 22:20:04.008, 1348, 30840, 12, 52.95, 32\n2026/11/25 22:25:04.008, 31900, 707, 98, 417.30, 56\n"
    try gpuCSV.write(to: runDir.appendingPathComponent("gpu_samples.csv"), atomically: true, encoding: .utf8)

    let doneTxt = "\u{feff}rcSeed=0 rcSftTrain=1 rcSftLora=-1 secs=1070 peak_vram_mib=31977 peak_power_w=417.3 peak_temp_c=56\n"
    try doneTxt.write(to: runDir.appendingPathComponent("WAVE3_DONE.txt"), atomically: true, encoding: .utf8)

    let logText = (1...20).map { "line \($0): training progress" }.joined(separator: "\n") + "\n"
    try logText.write(to: runDir.appendingPathComponent("wave3.log"), atomically: true, encoding: .utf8)

    let runs = BaristaInfraService.parseTrainingRuns(root: root)
    XCTAssertEqual(runs.count, 1)
    let run = try XCTUnwrap(runs.first)
    XCTAssertEqual(run.id, "zelda-v2p2-wave3-20261125")
    XCTAssertEqual(run.host, "medical-mechanica")
    XCTAssertEqual(run.status, "failed")
    XCTAssertEqual(run.step, 120)
    XCTAssertEqual(run.maxSteps, 200)
    XCTAssertEqual(run.peakVramMiB, 31977)
    XCTAssertEqual(run.peakPowerW ?? 0, 417.3, accuracy: 0.1)
    XCTAssertEqual(run.peakTempC, 56)
    XCTAssertEqual(run.elapsedSec, 1070)
    XCTAssertLessThanOrEqual(run.lossHistory.count, 80)
    XCTAssertEqual(run.lossHistory.first?.step, 1)
    XCTAssertEqual(run.lossHistory.last?.step, 120)

    let service = BaristaInfraService(runsRoot: root)
    let tail = try service.tailLog(runID: "zelda-v2p2-wave3-20261125", lines: 5)
    XCTAssertEqual(tail.lines.count, 5)
    XCTAssertEqual(tail.lines.last, "line 20: training progress")

    let parsedGPU = try XCTUnwrap(BaristaInfraService.parseNvidiaSMILine("NVIDIA GeForce RTX 5090, 1330, 32607, 11, 31, 53.20"))
    XCTAssertEqual(parsedGPU.name, "NVIDIA GeForce RTX 5090")
    XCTAssertEqual(parsedGPU.vramTotalMiB, 32607)
    XCTAssertEqual(parsedGPU.tempC, 31)
    XCTAssertEqual(parsedGPU.powerW ?? 0, 53.2, accuracy: 0.01)
  }

  func testRemoteTrainingsParserRegistryPlanAndDatasets() throws {
    let fakeHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("barista-infra-home-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fakeHome) }

    // 1. Remote trainings JSON parser + merge ordering
    let remotePayload = #"""
    [{
      "id": "somaria-27b-v2p2-20261125:somaria-27b-v2p2-sft",
      "name": "somaria-27b-v2p2-sft",
      "campaign": "somaria-27b-v2p2-20261125",
      "stage": "somaria-27b-v2p2-sft",
      "path": "D:\\src\\training-campaigns\\somaria-27b-v2p2-20261125\\output\\somaria-27b-v2p2-sft",
      "log_path": "D:\\src\\training-campaigns\\somaria-27b-v2p2-20261125\\output\\somaria-27b-v2p2-sft\\wave3.log",
      "updated_at": "2026-11-26T06:20:00Z",
      "active": true,
      "done_text": null,
      "metrics_lines": [
        {"value": "{\"type\":\"train_start\",\"total_steps\":177,\"gpu_name\":\"NVIDIA GeForce RTX 5090\",\"timestamp\":\"2026-11-26T05:16:45Z\"}", "ReadCount": 1},
        "{\"type\":\"metrics\",\"step\":90,\"epoch\":0.5092,\"loss\":0.3125,\"max_mem_allocated_mib\":25724,\"max_mem_reserved_mib\":31970,\"timestamp\":\"2026-11-26T06:19:45Z\"}"
      ],
      "gpu_peak_vram": 31990,
      "gpu_peak_power": 285.0,
      "gpu_peak_temp": 48
    }]
    """#
    let remoteRuns = BaristaInfraService.parseRemoteTrainingsJSON(Data(remotePayload.utf8))
    XCTAssertEqual(remoteRuns.count, 1)
    let activeRun = try XCTUnwrap(remoteRuns.first)
    XCTAssertTrue(activeRun.isRemote)
    XCTAssertEqual(activeRun.status, "running")
    XCTAssertEqual(activeRun.step, 90)
    XCTAssertEqual(activeRun.maxSteps, 177)
    XCTAssertEqual(activeRun.lossHistory.count, 1)
    XCTAssertEqual(activeRun.latestLoss ?? 0, 0.3125, accuracy: 0.0001)
    XCTAssertEqual(activeRun.peakVramMiB, 31990)

    let stoppedLocal = TrainingRunEntry(id: "old-local", status: "completed", updatedAt: "2026-11-26T06:25:00Z")
    let merged = BaristaInfraService.mergeTrainingRuns(local: [stoppedLocal], remote: remoteRuns)
    XCTAssertEqual(merged.first?.id, activeRun.id)

    // 2. Registry + TOML retention loader
    let modelsRoot = fakeHome.appendingPathComponent("models", isDirectory: true)
    let ggufFile = modelsRoot.appendingPathComponent("gguf/embeddings/nomic-embed-text-v1.5.Q8_0.gguf")
    let mlxDir = modelsRoot.appendingPathComponent("mlx/embeddings/Qwen3-Embedding-0.6B-4bit-DWQ", isDirectory: true)
    try FileManager.default.createDirectory(at: ggufFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: mlxDir, withIntermediateDirectories: true)
    try Data(repeating: 1, count: 2048).write(to: ggufFile)
    try Data(repeating: 2, count: 4096).write(to: mlxDir.appendingPathComponent("model.safetensors"))

    let registryJSON = """
    {
      "schema_version": 1,
      "models": [
        {
          "name": "nomic-embed-text-v1.5.Q8_0",
          "lane": "embeddings",
          "status": "active",
          "gguf_path": "\(ggufFile.path)",
          "mlx_path": null
        },
        {
          "name": "Qwen3-Embedding-0.6B-4bit-DWQ",
          "lane": "embeddings",
          "status": "active",
          "gguf_path": null,
          "mlx_path": "\(mlxDir.path)"
        }
      ]
    }
    """
    try registryJSON.write(to: modelsRoot.appendingPathComponent("registry.json"), atomically: true, encoding: .utf8)

    let retentionTOML = """
    schema = "afs.model-retention.v1"

    [[artifacts]]
    path = "~/models/gguf/embeddings/nomic-embed-text-v1.5.Q8_0.gguf"
    decision = "keep"
    because = "Live GGUF runtime"

    [[artifacts]]
    path = "~/models/mlx/embeddings/Qwen3-Embedding-0.6B-4bit-DWQ"
    decision = "keep"
    because = "Live MLX runtime"
    """
    try retentionTOML.write(to: modelsRoot.appendingPathComponent("model-retention.toml"), atomically: true, encoding: .utf8)

    let regResult = BaristaInfraService.loadModelRegistry(
      modelsRoot: modelsRoot,
      homeRoot: fakeHome,
      localModels: [
        LocalModelEntry(id: "text-embedding-nomic-embed-text-v1.5", displayName: "nomic-embed-text-v1.5", backend: "lmstudio", loaded: true),
      ],
      mlxEmbeddingsAvailable: true
    )
    XCTAssertEqual(regResult.entries.count, 2)
    XCTAssertTrue(regResult.entries.allSatisfy(\.existsOnDisk))
    XCTAssertTrue(regResult.entries.allSatisfy { $0.retentionDecision == "keep" })
    XCTAssertEqual(regResult.entries.first(where: { $0.format == "MLX" })?.loaded, true)

    // 3. Datasets loader
    let datasetsRoot = fakeHome.appendingPathComponent("src/training/datasets", isDirectory: true)
    let orchDir = datasetsRoot.appendingPathComponent("oracle_orchestrator_v0", isDirectory: true)
    let visDir = datasetsRoot.appendingPathComponent("zelda_vision_eval_v1", isDirectory: true)
    try FileManager.default.createDirectory(at: orchDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: visDir, withIntermediateDirectories: true)
    try """
    {
      "sessions_by_role": {"oracle_coordinator": 35, "oracle_worker": 5},
      "buckets": {
        "planning_sft": {"total": 422},
        "coordination_sft": {"total": 817},
        "correction_dpo_candidates": {"total": 22}
      }
    }
    """.write(to: orchDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try """
    {"selected": 20, "unique_sessions": 15, "total_images": 34}
    """.write(to: visDir.appendingPathComponent("summary.json"), atomically: true, encoding: .utf8)

    let datasets = BaristaInfraService.loadTrainingDatasets(datasetsRoot: datasetsRoot)
    XCTAssertEqual(datasets.first(where: { $0.id == "oracle_orchestrator_v0" })?.rowCount, 1261)
    XCTAssertEqual(datasets.first(where: { $0.id == "zelda_vision_eval_v1" })?.rowCount, 20)

    // 4. Portfolio plan loader + live enrichment
    let planURL = fakeHome.appendingPathComponent("MODEL_PORTFOLIO_PLAN.md")
    try """
    # Model Portfolio Plan
    ## Pillar 1: Oracle Family
    | Public Slot | Named Candidate(s) / Base | Role & Scope | Host | Current Status |
    |---|---|---|---|---|
    | **`oracle-orchestrator`** | Planner | Router | MECHANICA / Mac M5 | **Seed Corpus Harvested** (`#5`) |
    | **`oracle-mythic`** | `somaria-27b` | Flagship 65816 | MECHANICA | **Wave 3 training live** |
    ## Pillar 2: `scawfulbot` Persona Family
    ## Pillar 3: Shared Mac M5 Infrastructure Sidecars
    ### 1. Local Voice Engine
    ### 2. Upgraded Embedding Model
    """.write(to: planURL, atomically: true, encoding: .utf8)

    let planSlots = BaristaInfraService.loadModelPortfolioPlan(
      planURL: planURL,
      catalogURL: nil,
      trainings: merged,
      registry: regResult.entries,
      datasets: datasets
    )
    let mythic = try XCTUnwrap(planSlots.first(where: { $0.slot == "oracle-mythic" }))
    XCTAssertTrue(mythic.status.hasPrefix("running · step 90/177"))
    XCTAssertEqual(mythic.activeRunID, activeRun.id)
    let embSlot = try XCTUnwrap(planSlots.first(where: { $0.slot == "embeddings" }))
    XCTAssertEqual(embSlot.status, "active · LM Studio + MLX live")
    let orchSlot = try XCTUnwrap(planSlots.first(where: { $0.slot == "oracle-orchestrator" }))
    XCTAssertTrue(orchSlot.status.contains("1261 rows"))
  }
}
