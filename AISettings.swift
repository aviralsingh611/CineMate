import SwiftUI
import Security

enum AIProvider: String, CaseIterable, Identifiable {
    case claudeCLI = "claude_cli"
    case openAI = "openai"
    case anthropic = "anthropic"
    case gemini = "gemini"
    case ollama = "ollama"
    case compatible = "compatible"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .claudeCLI: return "Claude Code"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic API"
        case .gemini: return "Google Gemini"
        case .ollama: return "Ollama (local)"
        case .compatible: return "OpenAI-compatible"
        }
    }
    var defaultModel: String {
        switch self {
        case .claudeCLI: return "claude-opus-5-6"
        case .openAI: return "gpt-4.1"
        case .anthropic: return "claude-sonnet-5-6"
        case .gemini: return "gemini-2.5-flash"
        case .ollama: return "qwen2.5vl"
        case .compatible: return ""
        }
    }
    var defaultEndpoint: String {
        switch self {
        case .claudeCLI: return ""
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .ollama: return "http://localhost:11434/v1"
        case .compatible: return "https://"
        }
    }
    var requiresKey: Bool { [.openAI, .anthropic, .gemini].contains(self) }
    var usesAPI: Bool { self != .claudeCLI }
    var editableEndpoint: Bool { [.ollama, .compatible].contains(self) }
    var setupHint: String {
        switch self {
        case .claudeCLI: return "Uses your signed-in Claude Code CLI and its web research tools."
        case .openAI: return "Use an OpenAI API key with a chat model that accepts image input."
        case .anthropic: return "Use an Anthropic API key to access Claude directly."
        case .gemini: return "Use a Google AI Studio API key and a Gemini model ID."
        case .ollama: return "Run Ollama on this Mac, pull your preferred model, and enter its model name."
        case .compatible: return "Enter the base URL and model ID of a provider implementing OpenAI Chat Completions. An API key is optional if the server does not require one."
        }
    }
}

struct AIConfiguration {
    var provider: AIProvider
    var model: String
    var endpoint: String
    var apiKey: String
    var vision: Bool

    static func current() -> Self {
        let provider = AIProvider(rawValue: UserDefaults.standard.string(forKey: "ai.provider") ?? "") ?? .claudeCLI
        return load(provider)
    }

    static func load(_ provider: AIProvider) -> Self {
        let defaults = UserDefaults.standard
        let prefix = "ai." + provider.rawValue + "."
        return Self(provider: provider,
                    model: defaults.string(forKey: prefix + "model") ?? provider.defaultModel,
                    endpoint: defaults.string(forKey: prefix + "endpoint") ?? provider.defaultEndpoint,
                    apiKey: provider.usesAPI ? readKey(provider) : "",
                    vision: defaults.object(forKey: prefix + "vision") as? Bool ?? true)
    }

    private static func keyQuery(_ provider: AIProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.cinemate.player.ai",
         kSecAttrAccount as String: provider.rawValue]
    }

    private static func readKey(_ provider: AIProvider) -> String {
        var query = keyQuery(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func save() throws {
        if provider.usesAPI {
            let query = Self.keyQuery(provider)
            let data = Data(apiKey.utf8)
            let result: OSStatus
            if apiKey.isEmpty {
                let deletion = SecItemDelete(query as CFDictionary)
                result = deletion == errSecItemNotFound ? errSecSuccess : deletion
            } else {
                let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
                if updated == errSecItemNotFound {
                    var item = query
                    item[kSecValueData as String] = data
                    result = SecItemAdd(item as CFDictionary, nil)
                } else { result = updated }
            }
            guard result == errSecSuccess else {
                throw NSError(domain: "CineMate.Keychain", code: Int(result), userInfo: [NSLocalizedDescriptionKey: "Could not save the API key in macOS Keychain."])
            }
        }
        let defaults = UserDefaults.standard
        let prefix = "ai." + provider.rawValue + "."
        defaults.set(provider.rawValue, forKey: "ai.provider")
        defaults.set(model, forKey: prefix + "model")
        defaults.set(endpoint, forKey: prefix + "endpoint")
        defaults.set(vision, forKey: prefix + "vision")
    }

    var validationError: String? {
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a model ID." }
        if provider.usesAPI {
            guard let url = URLComponents(string: endpoint), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                return "Enter a valid HTTP or HTTPS base URL."
            }
            if provider.requiresKey && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Enter your API key."
            }
        }
        return nil
    }

    var message: [String: Any] {
        ["provider": provider.rawValue, "model": model, "endpoint": endpoint, "apiKey": apiKey, "vision": vision]
    }
}

struct AISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AIConfiguration
    @State private var error: String?
    var onSave: (AIConfiguration) -> Void

    init(configuration: AIConfiguration, onSave: @escaping (AIConfiguration) -> Void) {
        _draft = State(initialValue: configuration)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape").font(.system(size: 24, weight: .medium)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Companion Settings").font(.title2.weight(.semibold))
                    Text("Select a provider and model.").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 14) {
                Text("Provider").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Picker("Provider", selection: Binding(get: { draft.provider }, set: { draft = AIConfiguration.load($0) })) {
                    ForEach(AIProvider.allCases) { provider in Text(provider.title).tag(provider) }
                }.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                Text(draft.provider.setupHint).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Text("Model ID").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TextField("Enter model name", text: $draft.model).textFieldStyle(.roundedBorder)
                if draft.provider.usesAPI {
                    Text("API base URL").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("https://…/v1", text: $draft.endpoint).textFieldStyle(.roundedBorder).disabled(!draft.provider.editableEndpoint)
                    if draft.provider != .ollama {
                        Text(draft.provider.requiresKey ? "API key" : "API key (optional)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        SecureField("Paste your key", text: $draft.apiKey).textFieldStyle(.roundedBorder)
                        Label("Stored in macOS Keychain", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                Toggle("Send video frames (vision)", isOn: $draft.vision).toggleStyle(.checkbox)
                Text(draft.vision ? "The selected model must support image inputs." : "Uses subtitles and playback timing. Visual details may be unavailable.").font(.caption).foregroundStyle(.secondary)
                if draft.provider.usesAPI {
                    Text("API requests use the selected provider's billing. Web research is currently available through Claude Code.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(18).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save & use model") {
                    draft.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.endpoint = draft.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.apiKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let message = draft.validationError { error = message; return }
                    do {
                        try draft.save()
                        onSave(draft)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(.white.opacity(0.9))
            }
        }
        .padding(26).frame(width: 490).preferredColorScheme(.dark)
    }
}
