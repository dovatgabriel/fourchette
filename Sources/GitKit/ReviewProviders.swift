import Foundation

/// Who runs the model. Each vendor offers a login through its own CLI, an API key, or both.
public enum ReviewVendor: String, CaseIterable, Sendable {
  case anthropic, openAI, google, local

  public var displayName: String {
    switch self {
    case .anthropic: "Anthropic"
    case .openAI: "OpenAI"
    case .google: "Google"
    case .local: "Local"
    }
  }

  /// Login first: it's the one that needs no key.
  public var providers: [ReviewProvider] {
    switch self {
    case .anthropic: [.claudeCode, .anthropic]
    case .openAI: [.codex, .openAI]
    case .google: [.gemini]
    case .local: [.local]
    }
  }
}

/// One way to run a review: a vendor's CLI with its login, a vendor's API with a key, or a local OpenAI-compatible server.
public enum ReviewProvider: String, CaseIterable, Codable, Sendable {
  case claudeCode, anthropic, codex, openAI, gemini, local

  public var vendor: ReviewVendor {
    switch self {
    case .claudeCode, .anthropic: .anthropic
    case .codex, .openAI: .openAI
    case .gemini: .google
    case .local: .local
    }
  }

  public var displayName: String {
    switch self {
    case .claudeCode: "Claude Code"
    case .anthropic: "Anthropic API"
    case .codex: "Codex"
    case .openAI: "OpenAI API"
    case .gemini: "Gemini API"
    case .local: "Local model"
    }
  }

  public var needsKey: Bool { self == .anthropic || self == .openAI || self == .gemini }
  public var isLocal: Bool { self == .local }

  /// The CLI a login-based provider drives, and how to get and sign in to it.
  public var cli: (name: String, brewCask: String, signIn: String)? {
    switch self {
    case .claudeCode: ("claude", "claude-code", "claude")
    case .codex: ("codex", "codex", "codex login")
    default: nil
    }
  }

  public var defaultBaseURL: String? {
    switch self {
    case .claudeCode, .codex: nil
    case .anthropic: "https://api.anthropic.com"
    case .openAI: "https://api.openai.com/v1"
    case .gemini: "https://generativelanguage.googleapis.com/v1beta"
    case .local: "http://localhost:1234/v1"
    }
  }

  /// shortcut: a fixed list for hosted providers, refresh it when they ship new models. Local servers list theirs live;
  /// Codex runs its own default model when none is given.
  public var suggestedModels: [String] {
    switch self {
    case .claudeCode: ["opus", "sonnet", "haiku"]
    case .anthropic: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
    case .openAI: ["gpt-5.5", "gpt-5.4", "gpt-5.4-mini"]
    case .gemini: ["gemini-3.7-flash", "gemini-3.1-pro-preview", "gemini-2.5-pro"]
    case .codex, .local: []
    }
  }

  public var defaultModel: String? { suggestedModels.first }
  public var allowsDefaultModel: Bool { self == .codex }

  /// Where the diff ends up, shown next to the picker.
  public var privacyNote: String {
    switch self {
    case .claudeCode: "Runs the `claude` command with the Claude account it's signed in to. It can read related files of the repository, never secrets like .env or keys."
    case .codex: "Runs the `codex` command with the ChatGPT account it's signed in to, in a read-only sandbox. It can read related files of the repository."
    case .anthropic: "Sent to Anthropic with your API key, kept in the macOS Keychain."
    case .openAI: "Sent to OpenAI with your API key, kept in the macOS Keychain."
    case .gemini: "Sent to Google with your API key, kept in the macOS Keychain. Google moved personal-account logins out of Gemini CLI, so only a key works here."
    case .local: "Stays on this Mac. Any OpenAI-compatible server: LM Studio (http://localhost:1234/v1) or Ollama (http://localhost:11434/v1). Give the model a 32k context or more."
    }
  }
}

/// Anything that can turn a branch into review comments.
public protocol Reviewer: Sendable {
  func review(_ context: ReviewContext, in root: URL, model: String) async throws -> ReviewResult
}

/// The JSON every provider is asked for, turned into anchored, sorted comments.
public struct ReviewAnswer: Decodable, Sendable {
  struct Comment: Decodable, Sendable {
    let filePath: String
    let startLine: Int?
    let endLine: Int?
    let severity: String?
    let category: String?
    let title: String?
    let message: String
    let originalSnippet: String?
    let suggestion: String?
  }
  let summary: String?
  let comments: [Comment]?

  /// Strict JSON first; local models sometimes wrap it in prose or fences, so the outermost object is tried next.
  static func decode(_ text: String) throws -> ReviewAnswer {
    let decoder = JSONDecoder()
    if let answer = try? decoder.decode(ReviewAnswer.self, from: Data(text.utf8)) { return answer }
    guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
      let answer = try? decoder.decode(ReviewAnswer.self, from: Data(text[start...end].utf8))
    else { throw ReviewError.unreadableAnswer }
    return answer
  }

  /// Comments on files outside the review are dropped; the rest are re-anchored on their snippet and sorted bugs first.
  func result(for context: ReviewContext) -> ReviewResult {
    let reviewed = Set(context.diffs.map(\.path))
    let comments = (comments ?? []).compactMap { raw -> ReviewComment? in
      guard reviewed.contains(raw.filePath), !raw.message.isEmpty else { return nil }
      let start = max(0, raw.startLine ?? 0)
      let snippet = raw.originalSnippet ?? ""
      let suggestion = raw.suggestion.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty || snippet.isEmpty ? nil : $0 }
      let comment = ReviewComment(
        filePath: raw.filePath, startLine: start, endLine: max(start, raw.endLine ?? start),
        severity: ReviewSeverity(rawValue: raw.severity?.uppercased() ?? "") ?? .info, category: raw.category ?? "other",
        title: raw.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", message: raw.message,
        originalSnippet: snippet, suggestion: suggestion)
      return ReviewAnchoring.anchor(comment, in: context.contents[raw.filePath] ?? nil)
    }
    return ReviewResult(
      summary: summary ?? "",
      comments: comments.sorted { ($1.severity, $0.filePath, $0.startLine) < ($0.severity, $1.filePath, $1.startLine) })
  }
}

/// Reviews through a provider's HTTP API in one request, using its structured-output mode with the review schema.
/// No file tools here: the diff and the full changed files are all the model sees.
public struct APIReviewer: Reviewer {
  public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  let provider: ReviewProvider
  let baseURL: URL
  let key: String?
  let send: Send

  static let timeout: TimeInterval = 600
  static let maxOutputTokens = 32_000
  static let anthropicVersion = "2026-10-21"
  static let fallbackBeta = "server-side-fallback-2026-07-01"

  public init(provider: ReviewProvider, baseURL: URL, key: String?, send: @escaping Send = { try await URLSession.shared.data(for: $0) }) {
    self.provider = provider
    self.baseURL = baseURL
    self.key = key
    self.send = send
  }

  public func review(_ context: ReviewContext, in root: URL, model: String) async throws -> ReviewResult {
    guard !context.isEmpty else { return ReviewResult(summary: "", comments: []) }
    if provider.needsKey, key?.isEmpty ?? true { throw ReviewError.missingKey(provider.displayName) }
    let request = try request(system: ReviewPrompt.system(tools: false), user: ReviewPrompt.user(context), model: model)
    let data: Data, response: URLResponse
    do {
      (data, response) = try await send(request)
    } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .cannotFindHost {
      throw ReviewError.unreachable(provider.displayName, baseURL.absoluteString)
    }
    try check(response, data)
    return try ReviewAnswer.decode(try answerText(data)).result(for: context)
  }

  // MARK: requests

  func request(system: String, user: String, model: String) throws -> URLRequest {
    let schema = try JSONSerialization.jsonObject(with: Data(ReviewPrompt.schema.utf8))
    var headers = ["Content-Type": "application/json"]
    let path: String
    let body: [String: Any]
    switch provider {
    case .claudeCode, .codex:
      preconditionFailure("CLI reviews go through their own reviewer")
    case .anthropic:
      path = "v1/messages"
      headers["x-api-key"] = key
      headers["anthropic-version"] = Self.anthropicVersion
      var anthropic: [String: Any] = [
        "model": model, "max_tokens": Self.maxOutputTokens, "system": system,
        "messages": [["role": "user", "content": user]],
        "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": schema]],
      ]
      // A safety decline is re-run server-side on Anthropic's recommended model; Haiku has no such fallback.
      if !model.contains("haiku") {
        headers["anthropic-beta"] = Self.fallbackBeta
        anthropic["fallbacks"] = "default"
      }
      body = anthropic
    case .openAI, .local:
      path = "chat/completions"
      if let key, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
      body = [
        "model": model,
        "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        "response_format": ["type": "json_schema", "json_schema": ["name": "review", "strict": true, "schema": schema]],
      ]
    case .gemini:
      path = "models/\(model):generateContent"
      headers["x-goog-api-key"] = key
      body = [
        "systemInstruction": ["parts": [["text": system]]],
        "contents": [["role": "user", "parts": [["text": user]]]],
        "generationConfig": ["responseMimeType": "application/json", "responseJsonSchema": schema],
      ]
    }
    var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: Self.timeout)
    request.httpMethod = "POST"
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    return request
  }

  // MARK: responses

  /// HTTP failures as typed errors. The provider's own message is shown, cut short, never its headers.
  func check(_ response: URLResponse, _ data: Data) throws {
    guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
    switch http.statusCode {
    case 401, 403: throw ReviewError.badKey(provider.displayName)
    case 429: throw ReviewError.rateLimited(provider.displayName)
    default:
      let message = Self.errorMessage(in: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
      throw ReviewError.failed("\(provider.displayName) answered \(http.statusCode): \(message.prefix(300))")
    }
  }

  static func errorMessage(in data: Data) -> String? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if let error = json["error"] as? [String: Any] { return error["message"] as? String }
    return json["error"] as? String
  }

  /// The model's JSON text out of each provider's envelope, with refusals and truncation as errors.
  func answerText(_ data: Data) throws -> String {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ReviewError.unreadableAnswer }
    switch provider {
    case .claudeCode, .codex:
      preconditionFailure("CLI reviews go through their own reviewer")
    case .anthropic:
      if json["stop_reason"] as? String == "refusal" { throw ReviewError.refused("") }
      if json["stop_reason"] as? String == "max_tokens" { throw ReviewError.cutOff }
      let blocks = json["content"] as? [[String: Any]] ?? []
      return blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
    case .openAI, .local:
      let choice = (json["choices"] as? [[String: Any]])?.first
      let message = choice?["message"] as? [String: Any]
      if let refusal = message?["refusal"] as? String, !refusal.isEmpty { throw ReviewError.refused(refusal) }
      if choice?["finish_reason"] as? String == "length" { throw ReviewError.cutOff }
      guard let content = message?["content"] as? String else { throw ReviewError.unreadableAnswer }
      return content
    case .gemini:
      let candidate = (json["candidates"] as? [[String: Any]])?.first
      let reason = candidate?["finishReason"] as? String
      if reason == "SAFETY" || reason == "PROHIBITED_CONTENT" { throw ReviewError.refused("") }
      if reason == "MAX_TOKENS" { throw ReviewError.cutOff }
      let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
      return parts.compactMap { $0["text"] as? String }.joined()
    }
  }

  // MARK: local models

  /// Models a local OpenAI-compatible server offers, for the picker.
  public static func localModels(baseURL: URL, send: Send = { try await URLSession.shared.data(for: $0) }) async throws -> [String] {
    let (data, _) = try await send(URLRequest(url: baseURL.appendingPathComponent("models"), timeoutInterval: 5))
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let entries = (json?["data"] as? [[String: Any]]) ?? []
    // Embedding models can't write a review.
    return entries.compactMap { $0["id"] as? String }.filter { !$0.contains("embed") }.sorted()
  }
}
