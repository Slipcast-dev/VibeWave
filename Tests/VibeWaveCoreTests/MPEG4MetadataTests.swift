import AVFoundation
import XCTest
@testable import VibeWaveCore

/// Проверяет запись тегов с moov до и после mdat, включая неизменность сжатых и декодированных данных.
final class MPEG4MetadataTests: XCTestCase {
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Checks/FormatFixtures")

    func testTagsArtworkAndReplayGainRoundTripPreservesAudio() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("VibeWaveM4A-\(UUID())")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let artwork = try XCTUnwrap(AudioMetadataFile.read(fixtures.appendingPathComponent("aac.m4a")).artwork)
        let gain = ReplayGainValues(trackGain: -6.25, albumGain: 2.5, trackPeak: 0.75, albumPeak: 0.9)
        for name in ["aac.m4a", "alac.m4a", "tone.m4r", "tone.m4b"] {
            let source = fixtures.appendingPathComponent(name)
            let target = temp.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: target)
            let initial = try AudioMetadataFile.read(target)
            let sourceMedia = try mediaRange(source)
            let sourcePCM = try samples(source)

            var edit = AudioTagEdit()
            edit.fields = [.title: "Новая 🎵", .genre: "Electronica", .year: "2026", .albumArtist: "Алёна",
                           .track: "2/11", .disc: "3/4", .comment: "комментарий"]
            edit.artwork = .replace(artwork)
            edit.replayGain = gain
            let saved = try AudioMetadataFile.write(edit, to: target)
            for (key, value) in edit.fields { XCTAssertEqual(saved.fields[key], value, "\(name) \(key)") }
            XCTAssertEqual(saved.fields[.artist], initial.fields[.artist])
            XCTAssertEqual(saved.fields[.album], initial.fields[.album])
            XCTAssertEqual(saved.replayGain, gain)
            XCTAssertEqual(try AudioMetadataFile.read(target).artwork, artwork)
            let updatedMedia = try mediaRange(target)
            XCTAssertEqual(updatedMedia.offset, sourceMedia.offset, name)
            XCTAssertEqual(updatedMedia.data, sourceMedia.data, name)
            XCTAssertEqual(try samples(target), sourcePCM, name)
            // Незнакомый freeform сохраняется байт-в-байт.
            let original = try Data(contentsOf: source)
            let custom = try XCTUnwrap(original.range(of: Data("iTunSMPB".utf8)))
            let originalFreeform = original.subdata(in: custom.lowerBound - 45..<custom.upperBound + 100)
            XCTAssertNotNil(try Data(contentsOf: target).range(of: originalFreeform), name)

            var remove = AudioTagEdit()
            remove.fields = [.title: "", .disc: "", .track: ""]
            remove.artwork = .remove
            remove.replayGain = ReplayGainValues()
            _ = try AudioMetadataFile.write(remove, to: target)
            let tags = try AudioMetadataFile.read(target)
            XCTAssertNil(tags.fields[.title], name)
            XCTAssertNil(tags.fields[.disc], name)
            XCTAssertNil(tags.fields[.track], name)
            XCTAssertNil(tags.artwork, name)
            XCTAssertTrue(tags.replayGain.isEmpty, name)
            XCTAssertEqual(try mediaRange(target).data, sourceMedia.data, name)
            XCTAssertEqual(try samples(target), sourcePCM, name)
        }
    }

    func testOutOfRangeTrackNumberLeavesOriginalIntact() throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("VibeWave-\(UUID()).m4a")
        defer { try? FileManager.default.removeItem(at: target) }
        let original = try Data(contentsOf: fixtures.appendingPathComponent("aac.m4a"))
        try original.write(to: target)
        var edit = AudioTagEdit()
        edit.fields = [.track: "65536"]
        XCTAssertThrowsError(try AudioMetadataFile.write(edit, to: target)) { error in
            guard case AudioMetadataFile.Failure.invalidField(.track) = error else {
                return XCTFail("Некорректная ошибка \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    private func mediaRange(_ url: URL) throws -> (offset: Int, data: Data) {
        let bytes = try Data(contentsOf: url)
        var reader = TagByteReader(bytes)
        while reader.remaining >= 8 {
            let offset = reader.offset
            let shortSize = try reader.integer(4)
            let type = try reader.read(4)
            let size = shortSize == 1 ? try reader.integer(8) : shortSize
            let header = shortSize == 1 ? 16 : 8
            let payload = try reader.read(size - header)
            if type == Data("mdat".utf8) { return (offset, payload) }
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    private func samples(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        return (0..<Int(buffer.format.channelCount)).map {
            Array(UnsafeBufferPointer(start: channels[$0], count: Int(buffer.frameLength)))
        }
    }
}
