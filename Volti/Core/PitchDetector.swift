import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// Détection de hauteur par la méthode YIN : fiable sur les cordes, les vents et la voix,
/// y compris quand la fondamentale est faible.
struct PitchDetector: Sendable {
    struct Reading: Equatable, Sendable {
        var frequency: Double
        /// 0 (bruit) à 1 (son pur).
        var clarity: Double
        var level: Double
    }

    var sampleRate: Double
    var minFrequency: Double = 27
    var maxFrequency: Double = 4300
    var threshold: Float = 0.14

    /// Taille de tampon conseillée : au moins deux périodes et demie de la note la plus grave.
    var recommendedLength: Int { 4096 }

    func detect(_ samples: [Float]) -> Reading? {
        let n = samples.count
        let half = n / 2
        guard half > 64 else { return nil }

        var energy: Float = 0
        for s in samples { energy += s * s }
        let rms = sqrt(Double(energy) / Double(n))
        guard rms > 0.0012 else { return nil }

        let maxTau = min(half - 1, Int(sampleRate / minFrequency))
        let minTau = max(2, Int(sampleRate / maxFrequency))
        guard maxTau > minTau + 2 else { return nil }

        // Fonction de différence.
        var d = [Float](repeating: 0, count: maxTau + 1)
        samples.withUnsafeBufferPointer { p in
            guard let base = p.baseAddress else { return }
            for tau in 1...maxTau {
                #if canImport(Accelerate)
                var sum: Float = 0
                vDSP_distancesq(base, 1, base + tau, 1, &sum, vDSP_Length(half))
                d[tau] = sum
                #else
                var sum: Float = 0
                for i in 0..<half {
                    let x = base[i] - base[i + tau]
                    sum += x * x
                }
                d[tau] = sum
                #endif
            }
        }

        // Moyenne cumulée normalisée.
        var cmnd = [Float](repeating: 1, count: maxTau + 1)
        var running: Float = 0
        for tau in 1...maxTau {
            running += d[tau]
            cmnd[tau] = running > 0 ? d[tau] * Float(tau) / running : 1
        }

        var tau = minTau
        var found: Int?
        while tau <= maxTau {
            if cmnd[tau] < threshold {
                while tau + 1 <= maxTau, cmnd[tau + 1] < cmnd[tau] { tau += 1 }
                found = tau
                break
            }
            tau += 1
        }
        let best: Int
        if let found {
            best = found
        } else {
            guard let m = (minTau...maxTau).min(by: { cmnd[$0] < cmnd[$1] }), cmnd[m] < 0.35 else { return nil }
            best = m
        }

        // Interpolation parabolique : la période tombe rarement pile sur un échantillon.
        func vertex(around center: Int, in values: [Float]) -> Double {
            guard center > 1, center < maxTau else { return Double(center) }
            let a = Double(values[center - 1]), b = Double(values[center]), c = Double(values[center + 1])
            let denominator = a - 2 * b + c
            guard abs(denominator) > 1e-12 else { return Double(center) }
            return Double(center) + min(max(0.5 * (a - c) / denominator, -1), 1)
        }
        var refined = vertex(around: best, in: cmnd)
        // Dans l'aigu, une période ne fait que quelques échantillons : on mesure plusieurs périodes d'un coup.
        var periods = 1
        while refined < 200, Double(periods * 2) * refined + 3 < Double(min(maxTau, 1200)) {
            let expected = Int((Double(periods * 2) * refined).rounded())
            guard let m = ((expected - 2)...(expected + 2)).min(by: { d[$0] < d[$1] }), cmnd[m] < 0.3 else { break }
            periods *= 2
            refined = vertex(around: m, in: d) / Double(periods)
        }
        guard refined > 0 else { return nil }
        let clarity = Double(max(0, min(1, 1 - cmnd[best])))
        return Reading(frequency: sampleRate / refined, clarity: clarity, level: rms)
    }
}

/// Lisse les lectures successives : une aiguille stable, sans traîner quand la note change.
struct PitchSmoother: Sendable {
    private var history: [Double] = []

    mutating func add(_ frequency: Double) -> Double {
        if let last = history.last, abs(1200 * log2(frequency / last)) > 80 { history.removeAll() }
        history.append(frequency)
        if history.count > 5 { history.removeFirst() }
        let sorted = history.sorted()
        return sorted[sorted.count / 2]
    }

    mutating func reset() { history.removeAll() }
}
