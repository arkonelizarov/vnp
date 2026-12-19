import Foundation
import SystemExtensions
import VNPCore

/// Turns on VNP's network extension. macOS asks the user to allow it once; after that, and after
/// app updates, this finishes silently.
@MainActor
final class ExtensionInstaller: NSObject, OSSystemExtensionRequestDelegate {
    var onChange: (ExtensionState) -> Void = { _ in }

    func activate(_ identifier: String) {
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: identifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) { report(.needsApproval) }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        report(result == .completed ? .ready : .failed("Restart your Mac to finish the update."))
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let isMisplaced = (error as? OSSystemExtensionError)?.code == .unsupportedParentBundleLocation
        report(.failed(isMisplaced ? "Move VNP to the Applications folder."
                                   : Problem.text(for: error, otherwise: "macOS did not start VNP. Restart your Mac and try again.")))
    }

    // The request's queue is the main queue.
    nonisolated private func report(_ state: ExtensionState) { MainActor.assumeIsolated { onChange(state) } }
}
