import Foundation
import LocalAuthentication

/// Confirms the person at the Mac is its owner.
public protocol Authenticator: Sendable {
    func authenticate(reason: String) async throws
}

public enum AuthFailure: LocalizedError, Equatable {
    /// The user, the system or a newer prompt closed it: not an error to show in red.
    case canceled
    /// No Touch ID and no password set up.
    case unavailable(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .canceled: "已取消"
        case .unavailable(let message): "这台 Mac 不能验证身份：\(message)"
        case .failed(let message): "验证没有通过：\(message)"
        }
    }
}

/// Touch ID, falling back to the Mac's login password. The prompt names the login
/// password itself, as people often mistake it for their Apple Account password.
public struct LocalAuthenticator: Authenticator {
    public init() {}

    public func authenticate(reason: String) async throws {
        let context = LAContext()
        context.localizedFallbackTitle = "使用登录密码"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw AuthFailure.unavailable(error?.localizedDescription ?? "")
        }
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch let error as LAError {
            switch error.code {
            // A second prompt started while one was open cancels the first (systemCancel).
            case .userCancel, .systemCancel, .appCancel: throw AuthFailure.canceled
            default: throw AuthFailure.failed(error.localizedDescription)
            }
        }
    }
}
