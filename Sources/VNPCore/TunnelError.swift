import Foundation

public struct TunnelError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
    public static let shouldBeOn = TunnelError("Should be on, but could not connect")
    public static let serverNotFound = TunnelError("Could not find the server. Check your internet connection.")
}
