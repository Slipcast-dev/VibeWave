import Accelerate
import Foundation

/// Частотный анализ стереосигнала. Экземпляр принадлежит одному потоку;
/// Hann-окно и рабочая память FFT переиспользуются для каждого кадра.
public final class SpectrumAnalyzer {
    public static let sampleCount = 4_096
    public static let bandCount = 19
    private static let logSize: vDSP_Length = 12
    private static let lowFrequency = 32.0
    private static let highFrequency = 20_000.0

    private let setup: FFTSetup
    private var window = [Float](repeating: 0, count: sampleCount)
    private var real = [Float](repeating: 0, count: sampleCount / 2)
    private var imaginary = [Float](repeating: 0, count: sampleCount / 2)
    private var binLevels = [Float](repeating: 0, count: sampleCount / 2)
    private var bandForBin: [Int] = []
    private var previousRate = 0.0

    public init?() {
        guard let setup = vDSP_create_fftsetup(Self.logSize, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        vDSP_hann_window(&window, vDSP_Length(Self.sampleCount), Int32(vDSP_HANN_DENORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Возвращает уровни 19 логарифмических полос на шкале −70…0 дБFS.
    /// Берём максимальный уровень в полосе по обоим каналам, чтобы противофаза
    /// не превращала реально звучащий сигнал в нулевой спектр.
    public func levels(left: [Float], right: [Float], sampleRate: Double) -> [Double] {
        var result = [Double](repeating: 0, count: Self.bandCount)
        guard sampleRate.isFinite, sampleRate > 0,
              left.count == Self.sampleCount, right.count == Self.sampleCount else { return result }
        if sampleRate != previousRate { prepareBands(sampleRate: sampleRate) }
        transform(left, accumulate: false)
        transform(right, accumulate: true)
        for bin in 1..<binLevels.count {
            let band = bandForBin[bin]
            if band >= 0 { result[band] = max(result[band], Double(binLevels[bin])) }
        }
        // vDSP удваивает спектр действительного преобразования; Hann-окно
        // ослабляет гармонику точно в центре бина ещё вдвое. Для амплитуды
        // единичного синуса итоговый коэффициент равен 2/N.
        let scale = 2.0 / Double(Self.sampleCount)
        for band in result.indices {
            let amplitude = sqrt(result[band]) * scale
            let decibels = 20 * log10(max(amplitude, 1e-7))
            result[band] = min(1, max(0, (decibels + 70) / 70))
        }
        return result
    }

    private func prepareBands(sampleRate: Double) {
        previousRate = sampleRate
        let width = log(Self.highFrequency / Self.lowFrequency) / Double(Self.bandCount)
        bandForBin = binLevels.indices.map { bin in
            let frequency = Double(bin) * sampleRate / Double(Self.sampleCount)
            guard frequency >= Self.lowFrequency, frequency <= Self.highFrequency else { return -1 }
            return min(Self.bandCount - 1, Int(log(frequency / Self.lowFrequency) / width))
        }
    }

    private func transform(_ samples: [Float], accumulate: Bool) {
        let half = binLevels.count
        for index in 0..<half {
            let sample = index * 2
            real[index] = samples[sample] * window[sample]
            imaginary[index] = samples[sample + 1] * window[sample + 1]
        }
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                guard let realBase = real.baseAddress, let imaginaryBase = imaginary.baseAddress else { return }
                // У действительного FFT чётные и нечётные отсчёты упакованы
                // в realp/imagp. Бин 0 содержит DC и Найквист, поэтому пропускается.
                var split = DSPSplitComplex(realp: realBase, imagp: imaginaryBase)
                vDSP_fft_zrip(setup, &split, 1, Self.logSize, FFTDirection(FFT_FORWARD))
                for index in 1..<half {
                    let power = real[index] * real[index] + imaginary[index] * imaginary[index]
                    let finitePower = power.isFinite ? power : 0
                    binLevels[index] = accumulate ? max(binLevels[index], finitePower) : finitePower
                }
            }
        }
    }
}
