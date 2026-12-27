import AVFoundation
import Foundation
import os
import VibeWaveCore

struct SpectrumBand {
    static let count = SpectrumAnalyzer.bandCount
    static let silence = Array(repeating: SpectrumBand(level: 0, peak: 0), count: count)

    let level: Double
    let peak: Double
}

/// Одно кольцо отсчётов на микшере. Отвод копирует только последние PCM-отсчёты
/// в выделенную заранее память. Если другой поток читает окно, отвод пропускает
/// буфер и продолжает воспроизведение без ожидания.
final class SpectrumInput: Sendable {
    private static let count = SpectrumAnalyzer.sampleCount
    private static let mask = count - 1

    private struct State {
        var left = [Float](repeating: 0, count: SpectrumInput.count)
        var right = [Float](repeating: 0, count: SpectrumInput.count)
        var index = 0
        var validCount = 0
        var sampleRate = 0.0
        var sequence: UInt64 = 0
    }

    private let current = OSAllocatedUnfairLock(initialState: State())

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0,
              buffer.format.channelCount > 0 else { return }
        let stride = buffer.stride
        let left = data[0]
        let right = buffer.format.channelCount > 1 ? data[1] : left
        let sampleRate = buffer.format.sampleRate
        let frames = Int(buffer.frameLength)
        let first = max(0, frames - Self.count)
        _ = current.withLockIfAvailableUnchecked { state in
            if state.sampleRate != sampleRate {
                state.sampleRate = sampleRate
                state.index = 0
                state.validCount = 0
            }
            for frame in first..<frames {
                state.left[state.index] = left[frame * stride]
                state.right[state.index] = right[frame * stride]
                state.index = (state.index + 1) & Self.mask
            }
            state.validCount = min(Self.count, state.validCount + frames - first)
            state.sequence &+= 1
        }
    }

    func copyLatest(after sequence: UInt64?, left: inout [Float], right: inout [Float]) -> (UInt64, Double)? {
        current.withLockUnchecked { state in
            guard state.validCount == Self.count, state.sequence != sequence else { return nil }
            for offset in 0..<Self.count {
                let index = (state.index + offset) & Self.mask
                left[offset] = state.left[index]
                right[offset] = state.right[index]
            }
            return (state.sequence, state.sampleRate)
        }
    }

    func reset() {
        current.withLock { state in
            state.validCount = 0
            state.index = 0
            state.sequence &+= 1
        }
    }
}

/// Анимация огибающей и пиков работает на главном потоке вместе с таймером UI.
@MainActor
final class AudioSpectrum {
    let input = SpectrumInput()
    private let analyzer = SpectrumAnalyzer()
    private var left = [Float](repeating: 0, count: SpectrumAnalyzer.sampleCount)
    private var right = [Float](repeating: 0, count: SpectrumAnalyzer.sampleCount)
    private var sequence: UInt64?
    private var levels = [Double](repeating: 0, count: SpectrumBand.count)
    private var bands = SpectrumBand.silence
    private var holdUntil = [TimeInterval](repeating: 0, count: SpectrumBand.count)
    private var lastRead: TimeInterval?

    func reset() {
        input.reset()
        sequence = nil
        lastRead = nil
        bands = SpectrumBand.silence
        levels = [Double](repeating: 0, count: SpectrumBand.count)
        holdUntil = [TimeInterval](repeating: 0, count: SpectrumBand.count)
    }

    func read() -> [SpectrumBand] {
        guard let analyzer else { return SpectrumBand.silence }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(0.3, now - (lastRead ?? now - 0.05))
        lastRead = now
        if let (revision, rate) = input.copyLatest(after: sequence, left: &left, right: &right) {
            sequence = revision
            levels = analyzer.levels(left: left, right: right, sampleRate: rate)
        }
        for index in bands.indices {
            let old = bands[index]
            let level = max(levels[index], old.level - 1.8 * elapsed)
            let peak: Double
            if level >= old.peak {
                peak = level
                holdUntil[index] = now + 0.35
            } else {
                peak = max(level, old.peak - max(0, now - max(now - elapsed, holdUntil[index])) * 1.3)
            }
            bands[index] = SpectrumBand(level: level, peak: peak)
        }
        return bands
    }
}
