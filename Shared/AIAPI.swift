import Foundation

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum AIAPI {
    private struct ModelsResponse: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }

    static func testConnection(baseURL: String, apiKey: String) async throws -> String {
        let base = KeyboardSettings.normalizedBaseURL(baseURL)
        guard let url = URL(string: "\(base)/models") else {
            throw APIError(message: "Invalid base URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(KeyboardSettings.apiKey(apiKey))", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
        let models = try JSONDecoder().decode(ModelsResponse.self, from: data)
        return models.data.map(\.id).joined(separator: ", ")
    }

    private static func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError(message: "No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data.prefix(240), encoding: .utf8) ?? ""
            throw APIError(message: "HTTP \(http.statusCode) \(bodyText)".trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
