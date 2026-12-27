import XCTest
@testable import VibeWaveCore

final class SpectrumAnalyzerTests: XCTestCase {
    func testTonesOccupyDifferentLogarithmicBands() throws {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer())
        let count = SpectrumAnalyzer.sampleCount
        // Частоты центра FFT-бинов исключают неопределённость рядом с границей полосы.
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            for (bin, expected) in [(9, rate == 96_000 ? 5 : 3), (90, rate == 96_000 ? 12 : 10)] {
                let tone = (0..<count).map { Float(sin(2 * .pi * Double(bin * $0) / Double(count))) }
                let spectrum = analyzer.levels(left: tone, right: tone.map { -$0 }, sampleRate: rate)
                XCTAssertEqual(spectrum.count, SpectrumAnalyzer.bandCount)
                XCTAssertEqual(spectrum.indices.max(by: { spectrum[$0] < spectrum[$1] }), expected)
                XCTAssertEqual(spectrum[expected], 1, accuracy: 0.001)
            }
        }
    }

    func testSilenceAndInvalidInputStayAtZero() throws {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer())
        let zeros = [Float](repeating: 0, count: SpectrumAnalyzer.sampleCount)
        XCTAssertTrue(analyzer.levels(left: zeros, right: zeros, sampleRate: 48_000).allSatisfy { $0 == 0 })
        XCTAssertTrue(analyzer.levels(left: zeros, right: [], sampleRate: 48_000).allSatisfy { $0 == 0 })
        XCTAssertTrue(analyzer.levels(left: zeros, right: zeros, sampleRate: .infinity).allSatisfy { $0 == 0 })
    }

    func testDominantRightChannelAndDecibels() throws {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer())
        let count = SpectrumAnalyzer.sampleCount
        let zeros = [Float](repeating: 0, count: count)
        let quiet = (0..<count).map { Float(0.1 * sin(2 * .pi * Double(120 * $0) / Double(count))) }
        let peak = try XCTUnwrap(analyzer.levels(left: zeros, right: quiet, sampleRate: 48_000).max())
        XCTAssertEqual(peak, 50 / 70, accuracy: 0.001)
    }
}
