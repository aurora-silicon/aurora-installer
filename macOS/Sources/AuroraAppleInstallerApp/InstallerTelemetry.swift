import Foundation

/// One report about reaching Recovery setup, never a claim that Recovery succeeded.
struct InstallerTelemetry: Sendable {
  let profile: String

  init?(profile: String, allowedProfiles: Set<String>) {
    guard allowedProfiles.contains(profile) else { return nil }
    self.profile = profile
  }

  func request() throws -> URLRequest {
    let endpoint = URL(string: "https://telemetry.aurorasilicon.org/v1/events")!
    var request = URLRequest(url: endpoint, timeoutInterval: 5)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "type": "installer",
      "schema_version": 1,
      "data": ["profile": profile, "stage": "recovery_handoff"],
    ])
    return request
  }

  func send() async -> Bool {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 5
    let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      let (_, response) = try await session.data(for: request())
      return (response as? HTTPURLResponse)?.statusCode == 201
    } catch {
      return false
    }
  }

  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
}
