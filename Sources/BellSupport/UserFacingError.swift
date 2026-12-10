import Foundation

/// A failure whose message is shown to the user as it is.
public struct UserFacingError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
