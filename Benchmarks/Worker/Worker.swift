import Darwin
import FluidAudio
import Foundation
import VoiceAppCore

private struct Term: Decodable {
    let text: String
    let aliases: [String]
}

private struct Clip: Decodable {
    let id: String
    let audio: String
    let transcript: String?
}

private struct Job: Decodable {
    let engine: String
    let modelDirectory: String?
    let ctcDirectory: String?
    let warmup: Bool
    let terms: [Term]
    let clips: [Clip]
}

private struct Row: Encodable {
    let id: String
    let raw: String
    let corrected: String
    let recognitionMS: Double?
    let dictionaryMS: Double
    let pipelineMS: Double
    let timedOut: Bool
    let converged: Bool
    let residentBytes: UInt64
    let boosting: [Boosted]
}

private struct Boosted: Encodable {
    let name: String
    let text: String
    let milliseconds: Double
    let ctcFrames: Int
}

private struct Output: Encodable {
    let buildMode: String
    let modelLoadMS: Double?
    let warmupMS: Double?
    let matcherBuildMS: Double
    let residentBeforeLoad: UInt64
    let residentAfterLoad: UInt64
    let ctcLoadMS: Double?
    let residentAfterCTCLoad: UInt64?
    let rows: [Row]
}

private enum WorkerError: Error { case invalidJob, invalidAudio }

private func milliseconds(since start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

private func residentBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}

private func samples(at path: String) throws -> [Float] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard !data.isEmpty, data.count.isMultiple(of: 4) else { throw WorkerError.invalidAudio }
    return data.withUnsafeBytes { bytes in
        stride(from: 0, to: data.count, by: 4).map {
            Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
        }
    }
}

private func clean(_ text: String) -> String {
    text.replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

@main
private struct Worker {
    static func main() async {
        AppLogger.minimumLevel = .fault
        AppLogger.mirrorsToConsole = false
        do {
            guard CommandLine.arguments.count == 3 else { throw WorkerError.invalidJob }
            let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf:
                URL(fileURLWithPath: CommandLine.arguments[1])))
            guard ["replay", "parakeet"].contains(job.engine), !job.clips.isEmpty else {
                throw WorkerError.invalidJob
            }
            let before = residentBytes()
            var manager: AsrManager?
            var loadMS: Double?
            var warmupMS: Double?
            if job.engine == "parakeet" {
                guard let path = job.modelDirectory else { throw WorkerError.invalidJob }
                let start = DispatchTime.now().uptimeNanoseconds
                let models = try AsrModels.loadLocal(from: URL(fileURLWithPath: path), version: .v3)
                let asr = AsrManager()
                try await asr.loadModels(models)
                manager = asr
                loadMS = milliseconds(since: start)
                if job.warmup {
                    let start = DispatchTime.now().uptimeNanoseconds
                    var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
                    _ = try await asr.transcribe([Float](repeating: 0, count: 16_000), decoderState: &state)
                    warmupMS = milliseconds(since: start)
                }
            }
            let after = residentBytes()
            var spotter: CtcKeywordSpotter?
            var rescorers: [(String, VocabularyRescorer, Float)] = []
            var vocabulary: CustomVocabularyContext?
            var ctcLoadMS: Double?
            var afterCTC: UInt64?
            if let path = job.ctcDirectory {
                guard manager != nil, !job.terms.isEmpty else { throw WorkerError.invalidJob }
                let start = DispatchTime.now().uptimeNanoseconds
                let directory = URL(fileURLWithPath: path)
                let models = try await CtcModels.loadDirect(from: directory)
                let tokenizer = try await CtcTokenizer.load(from: directory)
                let terms = job.terms.map {
                    CustomVocabularyTerm(text: $0.text, aliases: $0.aliases, ctcTokenIds: tokenizer.encode($0.text))
                }
                guard terms.allSatisfy({ !($0.ctcTokenIds ?? []).isEmpty }) else { throw WorkerError.invalidJob }
                let context = CustomVocabularyContext(terms: terms)
                let ctc = CtcKeywordSpotter(models: models, blankId: models.vocabulary.count)
                let sizeConfig = ContextBiasingConstants.rescorerConfig(forVocabSize: terms.count)
                for (name, config, similarity) in [
                    ("boost_default", VocabularyRescorer.Config.default, max(sizeConfig.minSimilarity, context.minSimilarity)),
                    ("boost_conservative", VocabularyRescorer.Config(spotterRescueEnabled: false), Float(0.85)),
                ] {
                    let rescorer = try await VocabularyRescorer.create(
                        spotter: ctc, vocabulary: context, config: config, ctcModelDirectory: directory)
                    rescorers.append((name, rescorer, similarity))
                }
                spotter = ctc
                vocabulary = context
                ctcLoadMS = milliseconds(since: start)
                afterCTC = residentBytes()
            }
            let deviceID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            let terms = job.terms.enumerated().map { index, term in
                let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012llX", UInt64(index + 1)))!
                return DictionaryTerm(id: id, text: term.text, aliases: term.aliases, deviceID: deviceID)
            }
            let matcherStart = DispatchTime.now().uptimeNanoseconds
            let matcher = CorrectionMatcher(terms: terms)
            let matcherMS = milliseconds(since: matcherStart)
            var rows: [Row] = []
            for clip in job.clips {
                // Disk decoding is outside the release-to-recognition proxy.
                var audio = try samples(at: clip.audio)
                if audio.count < 16_000 { audio += [Float](repeating: 0, count: 16_000 - audio.count) }
                let start = DispatchTime.now().uptimeNanoseconds
                let raw: String
                let recognitionMS: Double?
                var tokenTimings: [TokenTiming] = []
                if let manager {
                    var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
                    let result = try await manager.transcribe(audio, decoderState: &state)
                    raw = clean(result.text)
                    tokenTimings = result.tokenTimings ?? []
                    recognitionMS = milliseconds(since: start)
                } else {
                    guard let transcript = clip.transcript else { throw WorkerError.invalidJob }
                    raw = transcript
                    recognitionMS = nil
                }
                let dictionaryStart = DispatchTime.now().uptimeNanoseconds
                let result = matcher.correct(raw)
                let dictionaryMS = milliseconds(since: dictionaryStart)
                let pipelineMS = milliseconds(since: start)
                var boosted: [Boosted] = []
                if let spotter, let vocabulary {
                    guard !tokenTimings.isEmpty else { throw WorkerError.invalidJob }
                    let ctcStart = DispatchTime.now().uptimeNanoseconds
                    let acoustic = try await spotter.spotKeywordsWithLogProbs(audioSamples: audio, customVocabulary: vocabulary)
                    let ctcMS = milliseconds(since: ctcStart)
                    guard !acoustic.logProbs.isEmpty, acoustic.totalFrames > 0 else { throw WorkerError.invalidJob }
                    let cbw = ContextBiasingConstants.rescorerConfig(forVocabSize: vocabulary.terms.count).cbw
                    let ordered = rows.count.isMultiple(of: 2) ? rescorers : rescorers.reversed().map { $0 }
                    for (name, rescorer, similarity) in ordered {
                        let rescoreStart = DispatchTime.now().uptimeNanoseconds
                        let rescored = rescorer.ctcTokenRescore(transcript: raw, tokenTimings: tokenTimings,
                            logProbs: acoustic.logProbs, frameDuration: acoustic.frameDuration,
                            cbw: cbw, marginSeconds: 0.5, minSimilarity: similarity)
                        boosted.append(Boosted(name: name, text: rescored.wasModified ? rescored.text : raw,
                            milliseconds: ctcMS + milliseconds(since: rescoreStart), ctcFrames: acoustic.totalFrames))
                    }
                }
                rows.append(Row(id: clip.id, raw: raw, corrected: result.text,
                    recognitionMS: recognitionMS, dictionaryMS: dictionaryMS, pipelineMS: pipelineMS,
                    timedOut: result.timedOut, converged: result.converged, residentBytes: residentBytes(), boosting: boosted))
            }
            #if DEBUG
            let buildMode = "debug"
            #else
            let buildMode = "release"
            #endif
            let output = Output(buildMode: buildMode, modelLoadMS: loadMS, warmupMS: warmupMS, matcherBuildMS: matcherMS,
                residentBeforeLoad: before, residentAfterLoad: after, ctcLoadMS: ctcLoadMS,
                residentAfterCTCLoad: afterCTC, rows: rows)
            let destination = URL(fileURLWithPath: CommandLine.arguments[2])
            try JSONEncoder().encode(output).write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        } catch {
            // Library errors may contain audio paths or text. The parent records only this status.
            FileHandle.standardError.write(Data("Benchmark worker failed.\n".utf8))
            exit(1)
        }
    }
}
