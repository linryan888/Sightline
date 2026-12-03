//
//  DevAuth.swift
//  SightLine
//
//  DEBUG ONLY. Real sign-in now lives in AuthSession + LoginView. This file
//  keeps two debug conveniences:
//
//  - DevAuth.testUser: if TEST_USER_EMAIL / TEST_USER_PASSWORD are set in
//    Secrets.xcconfig, the sign-in screen shows a one-tap "Use test user"
//    button. Both are optional now.
//  - UploadService.debug(): the upload service the debug buttons use.
//

#if DEBUG
import Foundation

enum DevAuth {
    // For iOS: test user is optional now (real sign-in is in AuthSession)
    /// The test user from Secrets.xcconfig, or nil if either value is missing.
    static var testUser: (email: String, password: String)? {
        guard let email = try? AppConfig.string("TEST_USER_EMAIL"),
              let password = try? AppConfig.string("TEST_USER_PASSWORD")
        else { return nil }
        return (email, password)
    }
}

extension UploadService {
    // For iOS: uses the signed-in user's token
    /// Upload service for the debug buttons: our backend + the signed-in user's token.
    static func debug() throws -> UploadService {
        try live()
    }
}
#endif
