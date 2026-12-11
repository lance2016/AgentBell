import BellCore
import BellUI

extension LampKind {
    init(_ session: Session) {
        if session.isEnded { self = .faint; return }
        switch session.state {
        case .waiting: self = .waiting
        case .working: self = .working
        case .background: self = .background
        case .completed: self = .completed
        case .failed: self = .failed
        case .interrupted: self = .interrupted
        case .idle: self = .faint
        }
    }
}
