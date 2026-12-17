import SwiftUI

/// Settings of the in-game translator: service, API key and languages.
@MainActor
struct TranslationSettingsView: View {
    @AppStorage(TranslatorSettings.providerKey) private var providerRaw = TranslationProvider.google.rawValue
    @AppStorage(TranslatorSettings.targetKey) private var targetCode = "vi"
    @AppStorage(TranslatorSettings.sourceKey) private var sourceCode = "auto"
    @AppStorage(TranslatorSettings.aiVisionKey) private var aiVision = true
    @State private var apiKey = ""
    @State private var model = ""
    @State private var testing = false
    @State private var testResult: String?

    private var provider: TranslationProvider {
        TranslationProvider(rawValue: providerRaw) ?? .google
    }

    var body: some View {
        Form {
            Section(
                header: Text("Dịch vụ dịch"),
                footer: Text("Trong game, mở menu và chọn \"Dịch màn hình\" (hoặc nhấn F9 trên bàn phím). App chụp màn hình, nhận diện chữ ngay trên máy, rồi gửi đoạn chữ đó tới dịch vụ bạn chọn nên cần có mạng và API key của riêng bạn. Key được lưu trong Keychain của máy. DeepL có thể chưa hỗ trợ một số ngôn ngữ đích.")
            ) {
                Picker("Dịch vụ", selection: $providerRaw) {
                    ForEach(TranslationProvider.allCases) { provider in
                        Text(provider.name).tag(provider.rawValue)
                    }
                }
                if provider.needsKey {
                    SecureField("API key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                }
            }

            if provider == .offline {
                Section(footer: Text("Dịch ngay trên máy bằng Apple Translation, không cần API key và không gửi dữ liệu đi đâu. Lần đầu iOS sẽ hỏi tải gói ngôn ngữ (một lần), sau đó dùng được khi không có mạng. Chất lượng thường kém tự nhiên hơn AI. Cần iOS 18 trở lên.")) {
                    if !OfflineTranslation.isSupported {
                        Text("Máy này chưa có iOS 18 nên chưa dùng được dịch offline.")
                            .foregroundColor(.red)
                    }
                }
            }

            if provider.isAI {
                Section(
                    header: Text("Dịch bằng AI"),
                    footer: Text("AI đọc thẳng ảnh màn hình và dịch theo ngữ cảnh nên câu văn tự nhiên hơn, đọc được cả font khó. Từ điển của bạn được gửi kèm để AI dùng đúng từ. Gemini có gói miễn phí tại aistudio.google.com; Claude tính phí theo lượng dùng tại console.anthropic.com. Mỗi lần dịch gửi một ảnh màn hình tới dịch vụ.")
                ) {
                    TextField("Tên model", text: $model)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    Toggle("AI tự đọc chữ từ ảnh", isOn: $aiVision)
                }
            }

            Section(header: Text("Ngôn ngữ")) {
                Picker("Dịch sang", selection: $targetCode) {
                    ForEach(TranslationLanguages.targets) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                Picker("Chữ trong game", selection: $sourceCode) {
                    ForEach(TranslationLanguages.sources) { language in
                        Text(L(language.name)).tag(language.code)
                    }
                }
            }

            Section {
                NavigationLink("Từ điển dịch (sửa / thêm / xoá)") {
                    GlossaryView()
                }
            }

            Section(footer: Text("Nhận diện chữ chạy tốt nhất với font rõ nét. Chọn đúng ngôn ngữ của game (nhất là tiếng Nhật, Hàn, Trung) sẽ cho kết quả chính xác hơn.")) {
                Button {
                    runTest()
                } label: {
                    HStack(spacing: 10) {
                        Text("Thử dịch")
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing || (provider.needsKey && apiKey.trimmingCharacters(in: .whitespaces).isEmpty))
                if let testResult {
                    Text(testResult)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Dịch trong game")
        .offlineTranslationHost()
        .onAppear {
            apiKey = TranslatorSettings.apiKey(for: provider)
            model = TranslatorSettings.model(for: provider)
        }
        .onChange(of: providerRaw) { _ in
            apiKey = TranslatorSettings.apiKey(for: provider)
            model = TranslatorSettings.model(for: provider)
            testResult = nil
        }
        .onChange(of: model) { value in
            guard provider.isAI else { return }
            UserDefaults.standard.set(value, forKey: TranslatorSettings.modelKey(for: provider))
        }
        .onChange(of: apiKey) { value in
            TranslatorSettings.setAPIKey(value, for: provider)
        }
    }

    private func runTest() {
        testing = true
        testResult = nil
        let provider = provider
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = TranslatorSettings.target
        Task {
            do {
                let result = try await TextTranslator.translate(
                    ["Hello, world!"],
                    provider: provider,
                    target: target,
                    apiKey: key
                )
                testResult = L("Hello, world! → %@", result.first ?? "")
            } catch {
                testResult = error.localizedDescription
            }
            testing = false
        }
    }
}
