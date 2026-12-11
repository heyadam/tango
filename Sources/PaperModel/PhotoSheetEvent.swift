#if os(WASI)
import FoundationEssentials
#else
import Foundation
#endif

/// A presentation in one running prototype. Each host reads its own photos.
public enum PhotoSheetEvent: Codable, Equatable, Sendable {
    case present(request: UUID, node: UUID, multiple: Bool, dark: Bool)
    case dismiss(request: UUID)

    public var request: UUID {
        switch self {
        case let .present(request, _, _, _), let .dismiss(request): request
        }
    }
}
