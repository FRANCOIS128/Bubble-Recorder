import AVFoundation

// Copy a file while it is being written. The source can finish normally, while the
// snapshot is missing exactly the same finalization as an interrupted recording.
let directory = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let executable = URL(fileURLWithPath:CommandLine.arguments[2])
try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
let generator = Process()
generator.executableURL = executable
generator.arguments = ["21",directory.path]
try generator.run()
try await Task.sleep(nanoseconds:16_000_000_000)
let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
guard let url = files.first(where:{ $0.lastPathComponent.hasSuffix(".partial.mp4") }) else {
    fatalError("Expected partial file")
}
let snapshot = directory.appendingPathComponent("Interrupted.mp4")
try FileManager.default.copyItem(at:url,to:snapshot)
generator.waitUntilExit()
precondition(generator.terminationStatus == 0)
let recording = AVURLAsset(url:snapshot)
let sourceSeconds = try await recording.load(.duration).seconds
print("Interrupted file duration",sourceSeconds)
guard let export = AVAssetExportSession(asset:recording,presetName:AVAssetExportPresetPassthrough) else {
    fatalError("Failed to read fragments")
}
let restored = directory.appendingPathComponent("Restored.mp4")
export.outputFileType = .mp4
export.outputURL = restored
await export.export()
guard export.status == .completed else { fatalError(export.error?.localizedDescription ?? "Export failed") }
let result = AVURLAsset(url:restored)
let duration = try await result.load(.duration).seconds
let video = try await result.loadTracks(withMediaType:.video)
let audio = try await result.loadTracks(withMediaType:.audio)
let playable = try await result.load(.isPlayable)
print("Recovered",duration,"seconds; playable",playable,"tracks",video.count,audio.count)
precondition(duration > 0 && video.count == 1 && audio.count == 1 && playable)
