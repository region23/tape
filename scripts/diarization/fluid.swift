// Test-only bridge to FluidAudio's Swift API for the split Core ML graph.
// processComplete resets speaker state on every call, retaining the loaded model.
import Bench
import CoreML
import FluidAudio
import Foundation

private func benchmark() async throws {
    let args = CommandLine.arguments
    let modelsURL = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
        .appendingPathComponent("fluid-model")
    let config = Nemotron3Config.preset(named: "c128-split-w8a8")!
    let units = MLComputeUnits.cpuAndNeuralEngine
    if args.count == 2 && args[1] == "--plan" {
        // Check placement outside timed runs. This is the compiler plan, not a live trace.
        let ml = MLModelConfiguration()
        ml.computeUnits = units
        let plan = try await MLComputePlan.load(
            contentsOf: modelsURL.appendingPathComponent(config.modelFileName), configuration: ml)
        guard case let .program(program) = plan.modelStructure else { throw Failure.unexpectedGraph }
        let operations = program.functions.values.flatMap { $0.block.operations }
        let placement = Dictionary(grouping: operations) {
            plan.deviceUsage(for: $0)?.preferred.description ?? "unassigned"
        }
        for (device, ops) in placement { print("\(device): \(ops.count)") }
        return
    }

    var count: Int32 = 0
    guard args.count == 3, let samples = bench_wav(args[1], &count) else {
        throw Failure.expectedWavAndOutputPrefix
    }
    let audio = Array(UnsafeBufferPointer(start: samples, count: Int(count)))
    free(samples)
    var start = bench_seconds()
    let model = try await Nemotron3Models.load(config: config, directory: modelsURL, computeUnits: units)
    let engine = Nemotron3Diarizer(config: config, models: model)
    var times = [Double]()
    for warm: Int32 in 0...1 {
        if warm == 1 { start = bench_seconds() }
        let (scores, frames) = try engine.processComplete(audio)
        let turns = Nemotron3Diarizer.segments(probabilities: scores, frameCount: frames)
        times.append(bench_seconds() - start)
        guard !turns.isEmpty, let file = bench_output(args[2], warm) else { throw Failure.noTurnsOrOutput }
        let ok = turns.allSatisfy {
            bench_segment(file, Double($0.startSeconds), Double($0.endSeconds), Int32($0.speakerIndex)) != 0
        }
        guard fclose(file) == 0 && ok else { throw Failure.write }
    }
    exit(bench_report(times[0], times[1]))
}

private enum Failure: Error {
    case unexpectedGraph, expectedWavAndOutputPrefix, noTurnsOrOutput, write
}

do {
    try await benchmark()
} catch {
    FileHandle.standardError.write(Data("FluidAudio: \(error)\n".utf8))
    exit(1)
}
