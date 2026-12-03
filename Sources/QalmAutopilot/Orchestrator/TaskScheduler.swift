import Foundation
import QalmCore

/// Which approved tasks get a slot (§4.3). Pure: aging is computed from `queuedAt`, so no timer.
struct TaskScheduler {
    enum Profile: Int { case quick, standard, deep }

    struct Candidate {
        let id: TaskID, profile: Profile, unattended: Bool, queuedAt: Date
    }

    /// The queued tasks to start now, best first; with 2+ slots at most `slots - 1` run Deep (quick lane).
    func next(queued: [Candidate], running: [Candidate], slots: Int, now: Date) -> [TaskID] {
        var free = slots - running.count
        guard free > 0, !queued.isEmpty else { return [] }
        var deep = running.count { $0.profile == .deep }
        var out: [TaskID] = []
        for c in queued.sorted(by: { (rank($0, now), $0.queuedAt) < (rank($1, now), $1.queuedAt) }) where free > 0 {
            if c.profile == .deep {
                guard deep < (slots >= 2 ? slots - 1 : slots) else { continue }
                deep += 1
            }
            out.append(c.id)
            free -= 1
        }
        return out
    }

    /// Interactive before unattended, then Quick, Standard, Deep; one class better per 60 s queued.
    func rank(_ c: Candidate, _ now: Date) -> Int {
        (c.unattended ? 3 : 0) + c.profile.rawValue - Int(max(0, now.timeIntervalSince(c.queuedAt)) / 60)
    }

    static func profile(_ name: String?) -> Profile { name == "quick" ? .quick : name == "deep" ? .deep : .standard }
}
