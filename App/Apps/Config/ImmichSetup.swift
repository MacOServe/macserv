import Foundation

/// Immich's first run, through its API on this Mac: makes the administrator, then switches off
/// machine learning (faces and smart search), which needs a separate service MacServ doesn't run.
enum ImmichSetup {
    /// Immich's answers when it already has an administrator (a reinstall that found its old database).
    static let alreadySetUp = ["Admin setup is not available", "already has an admin"]

    static func adminSignUpBody(_ request: AppRequest) throws -> Data {
        let name = request.adminEmail.split(separator: "@").first.map(String.init) ?? "Admin"
        return try JSONSerialization.data(withJSONObject: ["email": request.adminEmail, "name": name, "password": request.adminPassword])
    }

    /// The system settings with machine learning off (everything else as it was).
    static func withoutMachineLearning(_ config: Data) throws -> Data {
        guard var settings = try JSONSerialization.jsonObject(with: config) as? [String: Any] else {
            throw MacServError("Immich's settings weren't what MacServ expected.")
        }
        var machineLearning = settings["machineLearning"] as? [String: Any] ?? [:]
        machineLearning["enabled"] = false
        settings["machineLearning"] = machineLearning
        return try JSONSerialization.data(withJSONObject: settings)
    }

    /// Returns a note for Activity if there was nothing to do (it already had an administrator).
    @discardableResult
    static func firstRun(port: Int, request: AppRequest) async throws -> String? {
        let base = "http://127.0.0.1:\(port)/api"
        let signUp = try await call("POST", base + "/auth/admin-sign-up", body: adminSignUpBody(request))
        if !(200..<300).contains(signUp.status) {
            let message = String(decoding: signUp.data, as: UTF8.self)
            if alreadySetUp.contains(where: message.contains) {
                return "Immich already had an administrator (from its earlier database), so it was left as it was."
            }
            throw MacServError("Immich didn't create its administrator: \(message.prefix(300))")
        }
        let login = try await call("POST", base + "/auth/login",
                                   body: try JSONSerialization.data(withJSONObject: ["email": request.adminEmail, "password": request.adminPassword]))
        guard (200..<300).contains(login.status),
              let token = (try? JSONSerialization.jsonObject(with: login.data) as? [String: Any])?["accessToken"] as? String else {
            throw MacServError("MacServ couldn't log in to Immich to finish setting it up.")
        }
        let config = try await call("GET", base + "/system-config", token: token)
        guard (200..<300).contains(config.status) else { throw MacServError("MacServ couldn't read Immich's settings.") }
        let updated = try await call("PUT", base + "/system-config", body: try withoutMachineLearning(config.data), token: token)
        guard (200..<300).contains(updated.status) else {
            throw MacServError("MacServ couldn't switch off Immich's machine learning: \(String(decoding: updated.data, as: UTF8.self).prefix(300))")
        }
        return nil
    }

    private static func call(_ method: String, _ url: String, body: Data? = nil, token: String? = nil) async throws -> (status: Int, data: Data) {
        guard let address = URL(string: url) else { throw MacServError("Bad address \(url).") }
        var request = URLRequest(url: address, timeoutInterval: 60)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}
