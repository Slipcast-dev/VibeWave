import Foundation
import os

/// Запись файлов состояния вне главного потока.
///
/// Все записи идут по одной последовательной очереди, поэтому файл никогда не пишется
/// параллельно. Запись откладывается на `delay`: серия быстрых изменений (перетаскивание,
/// пакетная правка, импорт) даёт одну запись последнего состояния, а не перекодирование
/// всей медиатеки на каждое изменение. `flush()` сразу выполняет отложенные записи
/// и дожидается их — перед чтением файлов и при выходе.
final class PersistenceQueue: Sendable {
    static let shared = PersistenceQueue()

    private struct Job: Sendable {
        let sequence: UInt64
        let work: @Sendable () throws -> Void
        let onError: @Sendable (Error) -> Void
    }

    private struct State: Sendable {
        var nextSequence: UInt64 = 0
        var jobs: [URL: Job] = [:]
    }

    private let queue = DispatchQueue(label: "VibeWave.persistence", qos: .utility)
    private let pending = OSAllocatedUnfairLock(initialState: State())
    private let delay: TimeInterval

    init(delay: TimeInterval = 0.5) { self.delay = delay }

    func write(_ url: URL, onError: @escaping @Sendable (Error) -> Void,
               _ work: @escaping @Sendable () throws -> Void) {
        let alreadyQueued = pending.withLock { state -> Bool in
            let existed = state.jobs[url] != nil
            state.nextSequence += 1
            state.jobs[url] = Job(sequence: state.nextSequence, work: work, onError: onError)
            return existed
        }
        guard !alreadyQueued else { return }
        queue.asyncAfter(deadline: .now() + delay) { [pending] in
            guard let job = pending.withLock({ $0.jobs.removeValue(forKey: url) }) else { return }
            Self.run(job)
        }
    }

    func flush() {
        queue.sync {
            let jobs = pending.withLock { state -> [Job] in
                defer { state.jobs.removeAll() }
                return state.jobs.values.sorted { $0.sequence < $1.sequence }
            }
            jobs.forEach(Self.run)
        }
    }

    private static func run(_ job: Job) {
        do { try job.work() } catch { job.onError(error) }
    }
}
