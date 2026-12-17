import Foundation
import Testing
import T3Protocol
@testable import T3Client
@testable import T3Transport

/// `mapEnvironmentAuthInvalidError` (client-runtime connection/errors.ts at 6347, #49759): a 401 names why the host
/// refused the sign-in, on a direct route and through T3 Connect alike.
struct AuthInvalidCauseTests {
    static func body(_ json: String) -> EnvironmentHTTPErrorBody {
        try! JSONDecoder().decode(EnvironmentHTTPErrorBody.self, from: Data(json.utf8))
    }

    /// (body fields, cause, detail)
    @Test(arguments: [
        (#""reason":"invalid_credential","credentialFailureReason":"session_expired""#, "session_expired", "The environment session has expired."),
        (#""reason":"invalid_credential","credentialFailureReason":"session_revoked""#, "session_revoked", "The environment session was revoked."),
        (#""reason":"missing_credential""#, "missing_credential", "The environment did not receive credentials for this request."),
        (#""reason":"invalid_credential","dpopFailureReason":"time_window""#, "clock_skew", nil),
        (#""reason":"invalid_credential","dpopFailureReason":"replay""#, "dpop_proof_rejected", nil),
        // An older server says nothing more; a newer reason this client doesn't know is ignored.
        (#""reason":"invalid_credential""#, nil, nil),
        (#""reason":"invalid_credential","credentialFailureReason":"future_reason""#, nil, nil),
    ] as [(String, String?, String?)])
    func a401NamesItsCause(_ fields: String, _ cause: String?, _ detail: String?) {
        let body = Self.body(#"{"_tag":"EnvironmentAuthInvalidError","code":"auth_invalid","# + fields + #","traceId":"t1"}"#)
        #expect(body.authInvalidCause == cause)
        #expect(body.authInvalidDetail == detail)
        let error = EnvironmentHTTPError.status(401, body)
        let direct = ConnectionFailure.locate(error)
        #expect(direct.cause == cause && direct.hop == .server && direct.traceId == "t1")
        if let detail { #expect(ConnectionFailure.classify(error) == .blocked(.authentication, detail)) }
        #expect(T3Connect.locate(error).cause == cause)
        if let detail { #expect(T3Connect.failure(for: error) == .blocked(.authentication, detail)) }
    }

    @Test func otherErrorsNameNoCause() {
        let forbidden = Self.body(#"{"_tag":"EnvironmentScopeRequiredError","code":"scope_required","reason":"missing_credential"}"#)
        #expect(forbidden.authInvalidCause == nil)
    }
}
