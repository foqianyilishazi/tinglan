// Run on macOS: swift tool/audio_continuity.swift
// Native offline reference only: this does not measure just_audio or speaker latency.
import AVFoundation
import Foundation

let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PI_SCRATCH_DIR"]
  ?? NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
let frames = 48013 // boundary is deliberately not a render quantum or zero crossing
let reference = (0..<(frames * 2)).map { i in
  Float(0.45 * sin(Double(i) * 2 * Double.pi * 437 / 48000))
}
func makeFiles() throws -> [URL] {
  try (0..<2).map { index in
    let url = root.appendingPathComponent("part-\(index).caf")
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = buffer.frameCapacity
    for j in 0..<frames { buffer.floatChannelData![0][j] = reference[index * frames + j] }
    try file.write(from: buffer)
    if #available(macOS 15, *) { file.close() }
    return url
  }
}
func decode(_ urls: [URL], label: String) throws -> [AVAudioPCMBuffer] {
  try urls.enumerated().map { index, url in
    let start = DispatchTime.now().uptimeNanoseconds
    let file = try AVAudioFile(forReading: url)
    let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
    while audio.frameLength < audio.frameCapacity {
      let remaining = audio.frameCapacity - audio.frameLength
      try file.read(into: chunk, frameCount: min(remaining, chunk.frameCapacity))
      guard chunk.frameLength > 0 else { break }
      audio.floatChannelData![0].advanced(by: Int(audio.frameLength))
        .update(from: chunk.floatChannelData![0], count: Int(chunk.frameLength))
      audio.frameLength += chunk.frameLength
    }
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    guard audio.frameLength == frames else {
      print("Short read: \(audio.frameLength) / \(frames), file length: \(file.length)")
      throw CocoaError(.fileReadCorruptFile)
    }
    print("\(label) part \(index+1) open+decode ms: \(elapsed)")
    return audio
  }
}
func check(_ buffers: [AVAudioPCMBuffer]) throws {
  let engine = AVAudioEngine()
  let player = AVAudioPlayerNode()
  engine.attach(player)
  engine.connect(player, to: engine.mainMixerNode, format: format)
  try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
  try engine.start()
  defer { player.stop(); engine.stop() }
  for buffer in buffers { player.scheduleBuffer(buffer) }
  player.play()
  let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
  var offset = 0
  var retries = 0
  var mismatch = 0
  while offset < reference.count {
    let count = AVAudioFrameCount(min(1024, reference.count - offset))
    let result = try engine.renderOffline(count, to: output)
    if result == .cannotDoInCurrentContext && retries < 8 { retries += 1; continue }
    guard result == .success && output.frameLength == count else { fatalError("incomplete render") }
    for j in 0..<Int(count) {
      if abs(output.floatChannelData![0][j] - reference[offset + j]) > 0.00001 { mismatch += 1 }
    }
    offset += Int(count)
  }
  print("pre-scheduled PCM frames \(offset), mismatches \(mismatch)")
  precondition(mismatch == 0)
}
let local = try makeFiles()
let cached = try local.map { url in
  let copy = root.appendingPathComponent("cache-" + url.lastPathComponent)
  try FileManager.default.copyItem(at: url, to: copy)
  return copy
}
try check(decode(local, label: "local"))
try check(decode(cached, label: "copy"))
