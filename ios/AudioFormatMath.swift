import Foundation

/// Small numeric rules shared by the AAC and MP3 paths.
enum AudioFormatMath {
    /// Sample rates both AAC-LC and MP3 can carry.
    static let supportedSampleRates: [Int] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]

    static func nearestSampleRate(to requested: Int) -> Int {
        guard requested > 0 else {
            return 44100
        }
        var best = supportedSampleRates[0]
        for rate in supportedSampleRates where abs(rate - requested) < abs(best - requested) {
            best = rate
        }
        return best
    }

    /// 1 or 2. Anything else (0 = unknown, 5.1, ...) becomes stereo.
    static func outputChannels(requested: Int) -> Int {
        return requested == 1 ? 1 : 2
    }
}
