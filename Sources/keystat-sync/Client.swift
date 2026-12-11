import Foundation
import KeystatCore

struct SyncError: Error {
    var message: String
    /// The HTTP status, when the service answered and refused.
    var status: Int?
}

/// Refuses every redirect. A redirect would carry the signed headers to wherever it points, and
/// could move an https request to plain http.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Talks to the leaderboard service. One request at a time, each waited for.
final class Client {
    let credentials: BoardsCredentials
    private let session: URLSession

    init(credentials: BoardsCredentials) throws {
        // Checked again on every run: the file could have been edited by hand.
        var checked = credentials
        checked.server = try Boards.serverAddress(credentials.server)
        self.credentials = checked
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// Sends one request and returns the decoded JSON object of a 2xx answer. `path` includes any
    /// query string and is signed exactly as sent.
    @discardableResult
    func send(_ method: String, _ path: String, body: Data? = nil, signed: Bool = true) throws -> [String: Any] {
        guard let url = URL(string: credentials.server + path) else { throw SyncError(message: "Bad request path \(path).") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        let payload = body ?? Data()
        if body != nil {
            request.httpBody = payload
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if signed {
            guard let installID = credentials.installID, let secret = credentials.secret, credentials.isRegistered else {
                throw SyncError(message: "No handle registered yet. Run `keystat board register <handle>`.")
            }
            let headers = Boards.signedHeaders(installID: installID, secret: secret, method: method, path: path, body: payload)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        }

        let done = DispatchSemaphore(value: 0)
        var outcome: Result<(Data, HTTPURLResponse), Error> = .failure(SyncError(message: "No answer."))
        session.dataTask(with: request) { data, response, error in
            if let error {
                outcome = .failure(error)
            } else if let response = response as? HTTPURLResponse {
                outcome = .success((data ?? Data(), response))
            }
            done.signal()
        }.resume()
        done.wait()

        let data: Data, response: HTTPURLResponse
        switch outcome {
        case .success(let answer): (data, response) = answer
        case .failure(let error as SyncError): throw error
        case .failure(let error):
            throw SyncError(message: "Could not reach \(credentials.server): \(error.localizedDescription)")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(response.statusCode) else {
            let reason = (object?["error"] as? String).map { BoardsCache.printable($0, limit: 200) } ?? "no reason given"
            throw SyncError(message: "The server refused (\(response.statusCode)): \(reason)", status: response.statusCode)
        }
        guard let object else { throw SyncError(message: "The server's answer was not JSON.") }
        return object
    }
}
