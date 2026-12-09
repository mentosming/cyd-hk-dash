// HTTP client for the 香港有格 one-shot bus alerts service.
// Conforms strictly to PUT /v1/installations/{installId} and
// PUT/GET/DELETE /v1/installations/{installId}/alerts/{alertId}.
// Never logs installation secrets or APNs device tokens.
import Foundation
import Security

// MARK: - Installation Credentials (UUIDv4 + 43-char base64url 32-byte secret)

struct BusAlertCredentials: Codable, Equatable {
    let installId: String   // canonical lowercase UUIDv4
    let secret: String      // 43-char unpadded base64url encoding of 32 random bytes

    var isValid: Bool {
        UUID(uuidString: installId) != nil
            && secret.count == 43
            && Self.decodeBase64URL(secret)?.count == 32
    }

    static func generate() -> BusAlertCredentials? {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { return nil }
        let secret = encodeBase64URL(Data(bytes))
        guard secret.count == 43 else { return nil }
        return BusAlertCredentials(
            installId: UUID().uuidString.lowercased(),
            secret: secret)
    }

    static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ raw: String) -> Data? {
        guard !raw.isEmpty,
              !raw.contains("+"),
              !raw.contains("/"),
              !raw.contains("=") else { return nil }
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem == 1 { return nil }
        if rem > 0 {
            base64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: base64)
    }
}

// MARK: - API Errors

enum BusAlertAPIError: Error, Equatable {
    case notConfigured
    case invalidCredentials
    case conflict(state: BusAlertState?, message: String?)
    case validationFailed(message: String?)
    case rateLimited(message: String?)
    case pushUnavailable(message: String?)
    case upstreamUnavailable(message: String?)
    case notFound
    case httpError(statusCode: Int, message: String?)
    case transportError(String)
    case invalidResponse

    var isDefinitiveArmError: Bool {
        switch self {
        case .invalidCredentials, .conflict, .validationFailed, .rateLimited, .notFound:
            return true
        case .pushUnavailable, .upstreamUnavailable, .transportError, .httpError, .invalidResponse, .notConfigured:
            return false
        }
    }

    var userMessage: String {
        switch self {
        case .notConfigured:
            return "尚未設定到站提醒伺服器（BusAlertsBaseURL）。"
        case .invalidCredentials:
            return "裝置認證已失效，已重設本地提醒狀態，請重新開啟提醒。"
        case .conflict(let state, let message):
            if state == .sending {
                return "提醒正在發送中，無法取消。"
            }
            if state == .sent {
                return "提醒已發送，無需取消。"
            }
            if let message, !message.isEmpty { return message }
            return "提醒狀態已變更（409），請重新整理後再試。"
        case .validationFailed(let message):
            if let message, !message.isEmpty { return message }
            return "伺服器未能驗證此路線或巴士站資料（422）。"
        case .rateLimited(let message):
            if let message, !message.isEmpty { return message }
            return "已達同時提醒上限或請求過密，請稍後再試。"
        case .pushUnavailable:
            return "推送通知服務暫時未能使用，請稍後重試。"
        case .upstreamUnavailable:
            return "九巴實時資料暫時未能連線，請稍後重試。"
        case .notFound:
            return "伺服器已無此提醒紀錄。"
        case .httpError(let code, let message):
            if let message, !message.isEmpty { return "\(message)（HTTP \(code)）" }
            return "伺服器回應異常（HTTP \(code)），請稍後再試。"
        case .transportError:
            return "網絡連線逾時或中斷，請檢查網絡後重試。"
        case .invalidResponse:
            return "未能解析伺服器回應，請稍後重試。"
        }
    }
}

// MARK: - Transport Protocol (URLSession with explicit timeouts)

protocol BusAlertHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

final class URLSessionBusAlertTransport: BusAlertHTTPTransport {
    private let session: URLSession

    init(requestTimeout: TimeInterval = 12, resourceTimeout: TimeInterval = 20) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

// MARK: - API Client

final class BusAlertAPIClient: Sendable {
    let baseURL: URL
    private let transport: BusAlertHTTPTransport

    init(baseURL: URL, transport: BusAlertHTTPTransport = URLSessionBusAlertTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    // MARK: PUT /v1/installations/{installId}

    func registerInstallation(credentials: BusAlertCredentials, apnsTokenHex: String) async throws {
        guard credentials.isValid else { throw BusAlertAPIError.invalidCredentials }
        let url = baseURL
            .appendingPathComponent("v1")
            .appendingPathComponent("installations")
            .appendingPathComponent(credentials.installId)

        let body = RegisterInstallationBody(platform: "ios", token: apnsTokenHex)
        let req = try makeRequest(url: url, method: "PUT", credentials: credentials, body: body)
        let (data, http) = try await perform(req)

        switch http.statusCode {
        case 200...299:
            return
        default:
            throw mapError(statusCode: http.statusCode, data: data)
        }
    }

    // MARK: PUT /v1/installations/{installId}/alerts/{alertId}

    func armAlert(
        credentials: BusAlertCredentials,
        alertId: String,
        target: BusAlertTarget,
        leadMinutes: BusAlertLeadMinutes
    ) async throws -> BusAlertRecord {
        guard credentials.isValid else { throw BusAlertAPIError.invalidCredentials }
        let url = alertURL(installId: credentials.installId, alertId: alertId)
        let body = ArmAlertBody(
            stopId: target.stopId,
            route: target.route,
            direction: target.direction,
            serviceType: target.serviceType,
            stopSequence: target.stopSequence,
            leadMinutes: leadMinutes.rawValue)

        let req = try makeRequest(url: url, method: "PUT", credentials: credentials, body: body)
        let (data, http) = try await perform(req)

        switch http.statusCode {
        case 200, 201:
            return try decodeAlertRecord(from: data)
        default:
            throw mapError(statusCode: http.statusCode, data: data)
        }
    }

    // MARK: GET /v1/installations/{installId}/alerts/{alertId}

    func getAlert(credentials: BusAlertCredentials, alertId: String) async throws -> BusAlertRecord {
        guard credentials.isValid else { throw BusAlertAPIError.invalidCredentials }
        let url = alertURL(installId: credentials.installId, alertId: alertId)
        let req = makeRequest(url: url, method: "GET", credentials: credentials)
        let (data, http) = try await perform(req)

        switch http.statusCode {
        case 200:
            return try decodeAlertRecord(from: data)
        default:
            throw mapError(statusCode: http.statusCode, data: data)
        }
    }

    // MARK: DELETE /v1/installations/{installId}/alerts/{alertId}

    func cancelAlert(credentials: BusAlertCredentials, alertId: String) async throws -> BusAlertState {
        guard credentials.isValid else { throw BusAlertAPIError.invalidCredentials }
        let url = alertURL(installId: credentials.installId, alertId: alertId)
        let req = makeRequest(url: url, method: "DELETE", credentials: credentials)
        let (data, http) = try await perform(req)

        switch http.statusCode {
        case 200, 204:
            if let dto = try? JSONDecoder().decode(AlertStateProbe.self, from: data),
               let rawState = dto.state,
               let parsed = BusAlertState(rawValue: rawState) {
                return parsed
            }
            return .cancelled
        default:
            throw mapError(statusCode: http.statusCode, data: data)
        }
    }

    // MARK: Helpers

    private func alertURL(installId: String, alertId: String) -> URL {
        baseURL
            .appendingPathComponent("v1")
            .appendingPathComponent("installations")
            .appendingPathComponent(installId)
            .appendingPathComponent("alerts")
            .appendingPathComponent(alertId)
    }

    private func makeRequest(url: URL, method: String, credentials: BusAlertCredentials) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 12
        req.setValue("Bearer \(credentials.secret)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func makeRequest<T: Encodable>(
        url: URL,
        method: String,
        credentials: BusAlertCredentials,
        body: T
    ) throws -> URLRequest {
        var req = makeRequest(url: url, method: method, credentials: credentials)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw BusAlertAPIError.transportError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw BusAlertAPIError.invalidResponse
        }
        return (data, http)
    }

    private func decodeAlertRecord(from data: Data) throws -> BusAlertRecord {
        guard let dto = try? JSONDecoder().decode(AlertResponseDTO.self, from: data),
              let state = BusAlertState(rawValue: dto.state),
              let expiresAt = TransitService.parseISO8601(dto.expiresAt) else {
            throw BusAlertAPIError.invalidResponse
        }
        return BusAlertRecord(
            id: dto.id,
            state: state,
            expiresAt: expiresAt,
            stopId: dto.stopId.uppercased(),
            route: dto.route.uppercased(),
            direction: dto.direction.uppercased(),
            serviceType: dto.serviceType,
            stopSequence: dto.stopSequence,
            leadMinutes: dto.leadMinutes)
    }

    private func mapError(statusCode: Int, data: Data) -> BusAlertAPIError {
        let probe = try? JSONDecoder().decode(ErrorBodyProbe.self, from: data)
        let message = probe?.message ?? probe?.error
        let parsedState = probe?.state.flatMap(BusAlertState.init(rawValue:))

        switch statusCode {
        case 401, 403:
            return .invalidCredentials
        case 404:
            return .notFound
        case 409:
            return .conflict(state: parsedState, message: message)
        case 422:
            return .validationFailed(message: message)
        case 429:
            return .rateLimited(message: message)
        case 503:
            let code = (probe?.code ?? probe?.error)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if code == "push_unavailable" {
                return .pushUnavailable(message: message)
            }
            return .upstreamUnavailable(message: message)
        default:
            return .httpError(statusCode: statusCode, message: message)
        }
    }

    private struct RegisterInstallationBody: Encodable {
        let platform: String
        let token: String
    }

    private struct ArmAlertBody: Encodable {
        let stopId: String
        let route: String
        let direction: String
        let serviceType: Int
        let stopSequence: Int?
        let leadMinutes: Int
    }

    private struct AlertResponseDTO: Decodable {
        let id: String
        let state: String
        let expiresAt: String
        let stopId: String
        let route: String
        let direction: String
        let serviceType: Int
        let stopSequence: Int?
        let leadMinutes: Int
    }

    private struct AlertStateProbe: Decodable {
        let state: String?
    }

    private struct ErrorBodyProbe: Decodable {
        let code: String?
        let error: String?
        let message: String?
        let state: String?
    }
}
