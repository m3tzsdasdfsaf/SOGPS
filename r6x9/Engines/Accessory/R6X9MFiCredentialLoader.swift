//
//  R6X9MFiCredentialLoader.swift
//  r6x9
//

import Foundation

/// Loads the bundled MFi-v3 certificate container (`certificate.p7b`) and EC P-256 private key
/// (`identity.pk8`) from the app bundle (`MFi/` subdirectory with root fallback).
public final class R6X9MFiCredentialLoader: @unchecked Sendable {
    public let signer: RLMFiSigner?
    public let statusSummary: String

    public var isReady: Bool { signer != nil }
    public var leafSubject: String { signer?.leafSubjectSummary ?? "Unavailable" }
    public var certificateCount: UInt { signer?.certificateCount ?? 0 }

    public init(bundle: Bundle = .main) {
        guard let certURL = bundle.url(forResource: "certificate", withExtension: "p7b", subdirectory: "MFi")
                ?? bundle.url(forResource: "certificate", withExtension: "p7b"),
              let keyURL = bundle.url(forResource: "identity", withExtension: "pk8", subdirectory: "MFi")
                ?? bundle.url(forResource: "identity", withExtension: "pk8") else {
            self.signer = nil
            self.statusSummary = "Bundled MFi credentials not found"
            return
        }

        do {
            let certData = try Data(contentsOf: certURL)
            let keyData = try Data(contentsOf: keyURL)
            let created = try RLMFiSigner(certificateData: certData, privateKeyData: keyData)
            self.signer = created
            self.statusSummary = "Local MFi identity loaded (\(created.leafSubjectSummary)) — unverified until iOS session auth"
        } catch {
            self.signer = nil
            self.statusSummary = "MFi load error: \(error.localizedDescription)"
        }
    }
}
