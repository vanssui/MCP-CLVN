import AppKit
import SwiftUI
import Foundation
import Darwin
import UniformTypeIdentifiers

/// Minimal native event writer. Secrets and subprocess payloads stay in Python;
/// this layer records navigation, process lifecycle and failure boundaries only.
enum OnboardingDiagnostics {
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/McpGo/Onboarding/Logs")
    private static let queue = DispatchQueue(label: "ru.clvn.onboarding.diagnostics")

    static func record(_ name: String, _ details: [String: Any] = [:]) {
        queue.sync {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                let sessionURL = folder.appendingPathComponent("attempt.id")
                if !fm.fileExists(atPath: sessionURL.path) {
                    let handle = Darwin.open(sessionURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
                    if handle >= 0 {
                        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                        let bytes = Array(value.utf8)
                        _ = bytes.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, bytes.count) }
                        _ = Darwin.fsync(handle)
                        _ = Darwin.close(handle)
                    }
                }
                let attempt = (try? String(contentsOf: sessionURL, encoding: .ascii))
                    .map { String($0.prefix(32)) } ?? "unknown"
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let row: [String: Any] = [
                    "time": formatter.string(from: Date()),
                    "attempt": attempt, "pid": ProcessInfo.processInfo.processIdentifier,
                    "platform": "darwin", "event": name, "details": details
                ]
                let payload = try JSONSerialization.data(withJSONObject: row)
                let logPath = folder.appendingPathComponent("onboarding.log").path
                let descriptor = Darwin.open(logPath, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW, 0o600)
                guard descriptor >= 0 else { return }
                defer { _ = Darwin.close(descriptor) }
                var line = payload
                line.append(0x0A)
                _ = line.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, line.count) }
                _ = Darwin.fsync(descriptor)
            } catch {
                // Diagnostic failure must never block onboarding.
            }
        }
    }
}

/// The wizard talks to a local Python setup engine over stdin/stdout.
/// Admin credentials travel only in stdin, never in process args or saved state.
private enum WizardBridge {
    enum Failure: LocalizedError {
        case failed(String)
        var errorDescription: String? { if case .failed(let s) = self { return s }; return nil }
    }
    static func perform(_ action: String, _ data: [String: Any] = [:]) async throws -> [String: Any] {
        let root = CLVNPaths.root
        let payload = try JSONSerialization.data(withJSONObject: data)
        OnboardingDiagnostics.record("mac.wizard.action.requested", [
            "action": action, "payloadFields": Array(data.keys).sorted(), "payloadBytes": payload.count
        ])
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                let bundledPython = root + "/vendor/python/bin/python3"
                let executable = FileManager.default.isExecutableFile(atPath: bundledPython)
                    ? bundledPython : "/usr/bin/python3"
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = [root + "/onboarding/cli.py", action]
                var environment=ProcessInfo.processInfo.environment
                let bundledBins = ["/vendor/node/bin", "/vendor/python/bin", "/vendor/tunnel/bin"]
                    .map { root + $0 }.joined(separator: ":")
                environment["PATH"]=bundledBins + ":/opt/homebrew/bin:/usr/local/bin:" +
                    (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
                environment["MCPGO_PYTHON_BIN"] = executable
                environment["MCPGO_TUNNEL_CLIENT"] = root + "/vendor/tunnel/bin/tunnel-client"
                p.environment=environment
                let input = Pipe(), output = Pipe(), errors = Pipe()
                p.standardInput = input
                p.standardOutput = output
                p.standardError = errors
                do {
                    OnboardingDiagnostics.record("mac.wizard.process.start", [
                        "action": action, "executable": executable, "root": root
                    ])
                    try p.run()
                    input.fileHandleForWriting.write(payload)
                    try? input.fileHandleForWriting.close()
                    let bytes = output.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    OnboardingDiagnostics.record("mac.wizard.process.exit", [
                        "action": action, "exitCode": p.terminationStatus, "stdoutBytes": bytes.count
                    ])
                    let answer = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
                    if (answer["ok"] as? Bool) != true {
                        throw Failure.failed(answer["error"] as? String ?? L("Настройка не выполнена.","Setup failed."))
                    }
                    OnboardingDiagnostics.record("mac.wizard.action.success", ["action": action])
                    continuation.resume(returning: answer["result"] as? [String:Any] ?? [:])
                } catch {
                    OnboardingDiagnostics.record("mac.wizard.action.failure", [
                        "action": action, "failureType": String(describing: type(of: error))
                    ])
                    // Never relay raw stderr from subprocesses: it may include user input.
                    continuation.resume(throwing: Failure.failed(
                        L("Мастер не смог выполнить действие: ","The setup assistant could not complete this action.") + error.localizedDescription))
                }
            }
        }
    }
}

@MainActor final class WizardModel: ObservableObject {
    @Published var page = 0
    @Published var busy = false
    @Published var note = ""
    @Published var error = ""
    @Published var phase = ""
    @Published var checks: [[String:Any]] = []
    @Published var browserCompatibility: [String:Any] = [:]
    @Published var browserMode = "not-configured"
    @Published var terminalID = ""
    @Published var browserID = ""
    @Published var terminalReady = false
    @Published var browserReady = false
    @Published var browserMcpReady = false
    @Published var browserDetail = ""
    @Published var chatgptVerified = false
    @Published var localConfigured = false
    @Published var loginStart = "unavailable"
    @Published var localServicesInstalled = false
    @Published var remoteVerified = false
    @Published var pending = false
    @Published var runtimeProjectSelected = false
    @Published var runtimeOperationPending = ""
    @Published var runtimeKeyIssuanceStatus = ""
    @Published var runtimeKeyRecoveryAttempted = false
    private var restoredPage = false

    func navigate(to target: Int) {
        OnboardingDiagnostics.record("mac.wizard.navigation", ["from": page, "to": target])
        page = max(0, min(6, target))
        note = ""
        error = ""
    }

    func refresh() async {
        do {
            let data = try await WizardBridge.perform("status")
            let preflight = data["preflight"] as? [String:Any] ?? [:]
            checks = preflight["checks"] as? [[String:Any]] ?? []
            browserCompatibility = data["browserCompatibility"] as? [String:Any] ?? [:]
            browserMode = data["browserMode"] as? String ?? "not-configured"
            phase = data["phase"] as? String ?? "preflight"
            OnboardingDiagnostics.record("mac.wizard.status", [
                "phase": phase, "checksCount": checks.count
            ])
            if !restoredPage {
                restoredPage = true
                page = ["preflight":0, "authorization":1, "tunnels":2,
                        "local":3, "chrome":4, "chatgpt":5,
                        "verification":6][phase] ?? 0
            }
            localConfigured = data["localConfigured"] as? Bool ?? false
            loginStart = data["loginStart"] as? String ?? "unavailable"
            localServicesInstalled = data["localServicesInstalled"] as? Bool ?? false
            pending = !(data["pending"] is NSNull) && data["pending"] != nil
            let runtimeProgress = data["runtimeProvision"] as? [String:Any] ?? [:]
            runtimeProjectSelected = runtimeProgress["projectSelected"] as? Bool ?? false
            runtimeOperationPending = runtimeProgress["pending"] as? String ?? ""
            runtimeKeyIssuanceStatus = runtimeProgress["status"] as? String ?? ""
            runtimeKeyRecoveryAttempted = runtimeProgress["keyRecoveryAttempted"] as? Bool ?? false
            let tunnels = data["tunnels"] as? [String: [String:Any]] ?? [:]
            terminalID = tunnels["terminal"]?["id"] as? String ?? ""
            browserID = tunnels["browser"]?["id"] as? String ?? ""
            remoteVerified = ["terminal","browser"].allSatisfy {
                tunnels[$0]?["remoteVerified"] as? Bool == true
            }
            error = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
    func perform(_ action: String, data: [String:Any] = [:], onSuccess: Int? = nil) async {
        OnboardingDiagnostics.record("mac.wizard.ui.action", [
            "action": action, "page": page, "busy": busy
        ])
        guard !busy else { return }
        busy = true
        note = ""
        error = ""
        defer { busy = false }
        do {
            let result = try await WizardBridge.perform(action, data)
            if action == "login-start" {
                note = L("Сохранено. Изменения вступят в силу при следующем входе в macOS.","Saved. Changes take effect at next macOS login.")
            } else if action == "doctor" {
                let checks = result["checks"] as? [String:[String:Any]] ?? [:]
                note = "Doctor — Terminal: " +
                    ((checks["terminal"]?["ready"] as? Bool == true) ? "OK" : L("нужна настройка","setup required")) +
                    "; Browser: " +
                    ((checks["browser"]?["ready"] as? Bool == true) ? "OK" : L("нужна настройка","setup required"))
            } else if action == "verify-local" {
                terminalReady = result["terminal"] as? Bool ?? false
                browserReady = result["browser"] as? Bool ?? false
                browserMcpReady = result["browserMcp"] as? Bool ?? false
                browserDetail = result["browserDetail"] as? String ?? ""
                note = result["blocker"] as? String ??
                       (browserReady ? L("Локальные MCP и доступ к вкладкам Chrome подтверждены.","Local MCP services and tab access verified.")
                        : browserDetail.isEmpty ? L("Локальная диагностика выполнена.","Local diagnostics completed.")
                        : browserDetail)
            } else if action == "activate-browser-extension" {
                note = result["verified"] as? Bool == true
                    ? L("Playwright Extension подключено. Вкладки открываются в группе MCP CLVN в фоновом режиме.","Playwright Extension connected.")
                    : L("Проверка расширения не подтверждена.","Extension connection not verified.")
            } else if action == "discover" {
                let arr = result["tunnels"] as? [[String:Any]] ?? []
                note = L("В выбранной области найдено туннелей: ","Tunnels found in scope: ") + String(arr.count)
            } else if action == "start-local" {
                // Launching a service does not automatically mean its local
                // MCP endpoint is healthy. Immediately perform a read-only
                // MCP handshake so step 5 reflects what actually works.
                if let checks = try? await WizardBridge.perform("verify-local") {
                    terminalReady = checks["terminal"] as? Bool ?? false
                    browserReady = checks["browser"] as? Bool ?? false
                    browserMcpReady = checks["browserMcp"] as? Bool ?? false
                    browserDetail = checks["browserDetail"] as? String ?? ""
                    let group = data["group"] as? String ?? ""
                    let expectedReady = group == "terminal" ? terminalReady : browserReady
                    note = expectedReady
                        ? (group == "terminal"
                            ? L("Terminal MCP работает локально. Туннель к ChatGPT проверяется отдельно.","Terminal MCP is running locally.")
                            : L("Browser MCP и доступ к вкладкам Chrome подтверждены.","Browser MCP and tab access are ready."))
                        : (browserMcpReady && group == "playwright"
                            ? browserDetail
                            : L("Команда запуска выполнена, но MCP ещё не ответил. ","Start requested, but readiness is not confirmed.") +
                              L("Нажми «Проверить локальные MCP».","Select Check local MCP services."))
                } else {
                    note = L("Команда запуска выполнена, но проверка MCP временно недоступна.","Start requested, but the service is not ready.")
                }
            } else {
                note = action == "provision" ? L("Туннели созданы или безопасно восстановлены.","Tunnels created or safely recovered.") :
                       action == "import" ? L("Tunnel ID сохранены. Подтвердите права на их использование.","Tunnel IDs saved. Confirm permission to use them.") :
                       action == "configure" ? L("Runtime API Key сохранён в Keychain, профили настроены. Теперь запускаем локальные службы.","Runtime API key saved to Keychain. Starting local services.") :
                       action == "install" ? L("Службы MCP CLVN установлены.","MCP CLVN services installed.") :
                       action == "install-deps" ? L("Зависимости Playwright проверены и установлены.","Playwright dependencies checked.") :
                       action == "start-local" ? L("Команда запуска локальных служб выполнена. Проверьте их доступность.","Local service startup requested.") :
                       action == "chatgpt-instructions" ? L("Инструкция ChatGPT подтверждена.","ChatGPT instructions acknowledged.") :
                       action == "dismiss" ? L("Мастер можно открыть снова из MCP CLVN.","Reopen Setup from the menu at any time.") : ""
            }
            await refresh()
            if let onSuccess { page = onSuccess }
        } catch {
            self.error = error.localizedDescription
            // A failed browser startup must not make an already working
            // Terminal appear offline. Refresh read-only MCP readiness after
            // any failed start, without retrying the launch action.
            if action == "start-local",
               let verified = try? await WizardBridge.perform("verify-local") {
                terminalReady = verified["terminal"] as? Bool ?? false
                browserReady = verified["browser"] as? Bool ?? false
                browserMcpReady = verified["browserMcp"] as? Bool ?? false
                browserDetail = verified["browserDetail"] as? String ?? ""
            }
        }
    }
}

private struct RuntimeProject: Identifiable {
    let id: String
    let name: String
}

struct OnboardingView: View {
    @Environment(\.locale) private var clvnLocale
    @StateObject private var model = WizardModel()
    @State private var mode = "create"
    @State private var organizationID = ""
    @State private var workspaceID = ""
    @State private var adminKey = ""
    @State private var runtimeKey = ""
    @State private var showTunnelDetails = false
    @State private var changeTunnels = false
    @State private var replaceRuntimeKey = false
    @State private var runtimeMode = "auto"
    @State private var runtimeProjects: [RuntimeProject] = []
    @State private var showAdminKeyGuide = false
    @State private var showChatGPTFormGuide = false
    @State private var showChatGPTNextSteps = false
    @State private var runtimeProjectsLoaded = false
    @State private var keyInventoryChecked = false
    @State private var keyInventoryCount = 0
    @State private var keyAccountReady = false
    @State private var keyRecoveryConsent = false
    @State private var recoveryInspected = false
    @State private var recoveryLastFailure: [String: Any] = [:]
    @State private var showRecoveryDetails = false
    @State private var recoveryRetryExhausted = false
    @State private var recoveryReplacementRoleValid = false
    @State private var recoveryDefaultProject = false
    @State private var recoveryProjectAvailable = false
    @State private var recoveryRoleFound = false
    @State private var recoveryRoleValid = false
    @State private var recoveryRolePermissionsValid = false
    @State private var recoveryRoleHasValidID = false
    @State private var recoveryRoleResponseShape: [String:Any] = [:]
    @State private var recoveryRoleIDDiagnostic: [String:Any] = [:]
    @State private var recoveryMissingPermissions: [String] = []
    @State private var recoveryUnexpectedPermissions: [String] = []
    @State private var recoveryRoleReplacementConfirmed = false
    @State private var recoveryRoleRetryConfirmed = false
    @State private var runtimeProjectMode = "create"
    @State private var chosenRuntimeProject = ""
    @State private var importedTerminal = ""
    @State private var importedBrowser = ""
    @State private var extensionToken = ""
    private let titles = [
        L("Проверка Mac","Check Mac"), L("OpenAI и права","OpenAI permissions"), L("Туннели","Tunnels"),
        L("Локальные службы","Local services"), "Google Chrome", "ChatGPT", L("Проверка","Checking")
    ]
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                HStack {
                    VStack(alignment:.leading,spacing:6) {
                        Text(L("Первое подключение","Setup")).font(.system(size:23, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text(L("Шаг \(model.page+1) из \(titles.count) · \(titles[model.page])","Step \(model.page+1) of \(titles.count) · \(titles[model.page])"))
                            .foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    Button { exportDiagnostics() } label: {
                        Label(L("Экспорт диагностики","Export diagnostics"), systemImage:"square.and.arrow.up")
                    }.buttonStyle(HubInteractiveButtonStyle())
                    Button { Task { await model.refresh() } } label: {
                        Label(L("Обновить","Refresh"),systemImage:"arrow.clockwise")
                    }.buttonStyle(HubInteractiveButtonStyle())
                }
                HStack(spacing:7) {
                    ForEach(titles.indices,id:\.self) { index in
                        Button { model.navigate(to:index) } label: {
                            RoundedRectangle(cornerRadius:3)
                                .fill(index <= model.page ? Palette.accent : Palette.stroke)
                                .frame(height:6)
                        }.buttonStyle(.plain).help(titles[index])
                    }
                }
                VStack(alignment:.leading,spacing:15) {
                    switch model.page {
                    case 0: systemStep
                    case 1: accountStep
                    case 2: tunnelStep
                    case 3: localStep
                    case 4: chromeStep
                    case 5: chatgptStep
                    default: finalStep
                    }
                }
                .padding(22)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.panel,in:RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.stroke))
                if !model.error.isEmpty {
                    Label(model.error,systemImage:"exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.red).textSelection(.enabled)
                }
                if !model.note.isEmpty {
                    Label(model.note,systemImage:"info.circle")
                        .foregroundStyle(Palette.online).textSelection(.enabled)
                }
                HStack {
                    Button(L("Назад","Back")) { model.navigate(to:model.page-1) }
                        .disabled(model.page==0||model.busy)
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Button(model.page == titles.count-1 ? L("К началу","Start over") : L("Далее","Next")) {
                        model.navigate(to:model.page == titles.count-1 ? 0 : model.page+1)
                    }.disabled(model.busy || (model.page == 2 && !tunnelSetupComplete))
                }
                .font(.system(size:13))
            }
            .padding(28)
        }
        .background(Palette.background)
        .task {
            OnboardingDiagnostics.record("mac.wizard.visible")
            await model.refresh()
        }
    }

    private func exportDiagnostics() {
        OnboardingDiagnostics.record("mac.wizard.export.clicked")
        let panel = NSSavePanel()
        panel.title = L("Экспорт диагностики первого подключения","Export setup diagnostics")
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "clvn-onboarding-diagnostics-" +
            String(ISO8601DateFormatter().string(from: Date()).prefix(10)) + ".zip"
        guard panel.runModal() == .OK, let location = panel.url else { return }
        Task {
            do {
                let result = try await WizardBridge.perform("export-diagnostics",
                    ["destination": location.path])
                model.note = L("Диагностика сохранена: ","Diagnostics saved: ") +
                    (result["fileName"] as? String ?? location.lastPathComponent)
            } catch {
                model.error = L("Ошибка экспорта диагностики: ","Export failed: ") + error.localizedDescription
            }
        }
    }

    @State private var showPreflightDetails = false

    /// Group low-level preflight diagnostics into things a first-time user understands.
    /// The full check list is still available below for troubleshooting.
    private func preflightPassed(_ names: [String]) -> Bool {
        names.allSatisfy { name in
            model.checks.first(where: { $0["name"] as? String == name })?["ok"] as? Bool == true
        }
    }

    private var preflightLoaded: Bool { !model.checks.isEmpty }
    private var browserDependenciesReady: Bool { preflightPassed(["browser-deps"]) }
    private var allPreflightPassed: Bool {
        preflightLoaded && model.checks.allSatisfy { $0["ok"] as? Bool == true }
    }

    private func preflightSummaryRow(_ title: String, detail: String, checks: [String]) -> some View {
        let ready = preflightPassed(checks)
        return HStack(alignment: .top, spacing: 13) {
            Image(systemName:ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 19))
                .foregroundStyle(ready ? Palette.online : Palette.warning)
                .frame(width: 22)
            VStack(alignment:.leading,spacing:4) {
                Text(title)
                    .font(.system(size:14,weight:.semibold))
                    .foregroundStyle(Palette.ink)
                Text(ready ? detail : L("Требуется проверка или настройка","Check configuration"))
                    .font(.system(size:11))
                    .foregroundStyle(ready ? Palette.muted : Palette.warning)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
        }
        .padding(.vertical,9)
    }

    /// Read-only version guidance. Chrome is optional and never blocks terminal setup.
    private var chromeVersionNotice: some View {
        VStack(alignment:.leading,spacing:8) {
            let ready = model.browserCompatibility["backgroundReady"] as? Bool == true
            let version = model.browserCompatibility["version"] as? String
            Label(ready ? L("Chrome готов для фоновой работы","Chrome ready for background operation")
                  : (version == nil ? L("Не удалось определить Chrome","Chrome not detected") : L("Фоновая работа Chrome ограничена","Background mode limited")),
                  systemImage:ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size:13,weight:.semibold))
                .foregroundStyle(ready ? Palette.online : Palette.warning)
            Text(ready
                 ? L("Найден Chrome \(version ?? ""). Фоновый режим доступен.","Chrome \(version ?? "") detected. Background mode available.")
                 : (version == nil
                    ? L("Не удалось определить версию установленного Google Chrome. Это не означает, что браузер устарел. MCP CLVN проверил стандартные папки и системный индекс macOS.","Unable to detect Chrome version.")
                    : L("Найден Chrome \(version!). Для дополнительного фонового режима без переключения окон нужен Chrome 158.0.8127.2 или новее. Ваша версия может быть последней доступной стабильной.","Chrome \(version!) detected. Optional background mode requires Chrome 158.0.8127.2 or newer. Your version may be the latest stable build.")))
                .font(.system(size:12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)
            if !ready {
                Text(version == nil
                     ? L("Chrome необязателен для первого подключения. Если он установлен, можно продолжить настройку; позже проверить путь установки и повторить проверку.","Chrome is optional for initial setup.")
                     : L("Версия ниже порога дополнительного фонового режима не блокирует MCP CLVN. Playwright Extension может работать, но иногда Chrome будет получать фокус.","Below the optional background mode threshold."))
                    .font(.system(size:11))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal:false,vertical:true)
            }
            HStack(spacing:10) {
                if !ready {
                    Button(L("Официальный сайт Chrome","Official Chrome website")) {
                        if let url = URL(string:"https://www.google.com/chrome/") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Button(L("Проверить снова","Check again")) { Task { await model.refresh() } }
                    .disabled(model.busy)
            }
        }
        .padding(13)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(Palette.background.opacity(0.45),
                    in:RoundedRectangle(cornerRadius: 7))
    }

    private var systemStep: some View {
        VStack(alignment:.leading,spacing:18) {
            heading(L("1. Проверяем Mac","1. Check your Mac"), L("Убедимся, что всё готово к подключению ChatGPT.","Verify that this Mac is ready to connect."))
            if preflightLoaded { chromeVersionNotice }

            if !preflightLoaded {
                HStack(spacing:10) {
                    ProgressView().controlSize(.small)
                    Text(L("Проверяем компоненты…","Checking components…"))
                        .font(.system(size:12))
                        .foregroundStyle(Palette.muted)
                }
            } else {
                VStack(alignment:.leading,spacing:2) {
                    preflightSummaryRow(L("Mac поддерживается","Mac supported"),
                        detail:L("macOS 14+ и Apple Silicon","macOS 14+ and Apple silicon"),
                        checks:["macos","architecture","platform"])
                    Divider().overlay(Palette.stroke)
                    preflightSummaryRow(L("Компоненты MCP CLVN готовы","MCP CLVN components ready"),
                        detail:L("Не нужно устанавливать Node.js или Python отдельно","No separate Node.js or Python installation needed."),
                        checks:["node","npm","python","tunnel-client","bundle","source"])
                    Divider().overlay(Palette.stroke)
                    preflightSummaryRow(L("Браузерные инструменты готовы","Browser tools ready"),
                        detail:L("Playwright включён — можно подключать Chrome","Playwright is available."),
                        checks:["browser-deps"])
                }
                .padding(.horizontal,15)
                .padding(.vertical,6)
                .background(Palette.background.opacity(0.45),in:RoundedRectangle(cornerRadius: 7))

                if allPreflightPassed {
                    Label(L("Всё готово! Нажми «Далее», чтобы подключить ChatGPT.","Ready. Select Next to continue."),
                          systemImage:"checkmark.seal.fill")
                        .font(.system(size:12,weight:.medium))
                        .foregroundStyle(Palette.online)
                } else {
                    Label(L("Некоторые компоненты требуют внимания. Открой диагностику ниже.","Some components need attention."),
                          systemImage:"exclamationmark.triangle")
                        .font(.system(size:12))
                        .foregroundStyle(Palette.warning)
                    if !browserDependenciesReady {
                        Button(L("Установить браузерные инструменты","Install browser tools")) {
                            Task { await model.perform("install-deps",data:["confirmed":true]) }
                        }
                        .disabled(model.busy)
                        Text(L("Потребуется подключение к интернету. Установка начнётся только после нажатия кнопки.","Internet connection required."))
                            .font(.system(size:11))
                            .foregroundStyle(Palette.muted)
                    }
                }
            }

            HStack(spacing:10) {
                Button(L("Проверить ещё раз","Recheck")) { Task { await model.refresh() } }
                    .disabled(model.busy)
                if model.busy { ProgressView().controlSize(.small) }
            }

            DisclosureGroup(isExpanded:$showPreflightDetails) {
                VStack(alignment:.leading,spacing:9) {
                    ForEach(Array(model.checks.enumerated()),id:\.offset) { _,check in
                        HStack(alignment:.top,spacing:8) {
                            Image(systemName:check["ok"] as? Bool == true
                                  ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(check["ok"] as? Bool == true ? Palette.online : Palette.warning)
                            Text(check["detail"] as? String ?? L("Компонент","Component"))
                                .foregroundStyle(Palette.muted)
                            Spacer(minLength:0)
                        }
                        .font(.system(size:11))
                    }
                }
                .padding(.top,12)
            } label: {
                Text(L("Техническая диагностика","Technical diagnostics"))
                    .font(.system(size:11,weight:.medium))
                    .foregroundStyle(Palette.quiet)
            }
            .tint(Palette.muted)
        }
    }

    private var accountStep: some View {
        VStack(alignment:.leading,spacing:15) {
            heading(L("2. Подключаем OpenAI","2. Connect OpenAI"),
                    L("Не нужно разбираться с API заранее. Выбери свой сценарий — мастер покажет, где взять нужные данные.","The assistant will walk you through the required permissions."))

            Picker(L("Как будем подключать?","How do you want to connect?"),selection:$mode) {
                Text(L("Создать два туннеля","Create two tunnels")).tag("create")
                Text(L("Туннели уже есть","Use existing tunnels")).tag("import")
            }
            .pickerStyle(.segmented)
            .onChange(of:mode) { _, selected in
                if selected == "import" { adminKey = "" }
                model.note = ""
                model.error = ""
            }

            if mode == "create" {
                Label(L("Понадобится доступ к OpenAI Platform. Это отдельный кабинет, не окно ChatGPT.","Requires access to OpenAI Platform."),
                      systemImage:"info.circle")
                    .foregroundStyle(Palette.muted)
                    .font(.system(size:12))
                    .fixedSize(horizontal:false,vertical:true)

                setupGuideCard(
                    "01", L("Найди Organization ID","Find your Organization ID"),
                    L("Открой настройки своей организации OpenAI Platform. Скопируй Organization ID — он обычно начинается с org- (старый формат org_ тоже поддерживается).","Open your organization settings and copy its ID."),
                    linkTitle:L("Открыть настройки организации","Open organization settings"),
                    url:"https://platform.openai.com/settings/organization/general"
                ) {
                    TextField(L("Вставь Organization ID: org-...","Organization ID: org-…"),text:$organizationID)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.none)
                }

                setupGuideCard(
                    "02", L("Workspace ID — при необходимости","Workspace ID if required"),
                    L("Для личного подключения это поле можно оставить пустым. Если работаешь в отдельном ChatGPT Workspace, укажи его ID (ws_...), чтобы туннель был связан с нужным пространством.","Usually optional for personal connections."),
                    linkTitle:L("Открыть настройки ChatGPT","Open ChatGPT settings"),
                    url:"https://chatgpt.com/#settings"
                ) {
                    TextField(L("Workspace ID: ws_... (необязательно)","Workspace ID: ws_… (optional)"),text:$workspaceID)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.none)
                    Text(L("Не знаешь Workspace ID? Оставь пустым. При необходимости связь с workspace можно уточнить в Platform.","If unsure, leave Workspace ID blank."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.quiet)
                        .fixedSize(horizontal:false,vertical:true)
                }

                setupGuideCard(
                    "03", L("Создай ключ для настройки туннелей","Create a setup key"),
                    L("Открой Admin API Keys в OpenAI Platform, создай ключ и вставь его ниже. Для создания туннелей нужны права Tunnels: Read + Manage.","Open Admin API Keys in OpenAI Platform."),
                    linkTitle:L("Открыть Admin API Keys","Open Admin API Keys"),
                    url:"https://platform.openai.com/settings/organization/admin-keys"
                ) {
                    DisclosureGroup(isExpanded:$showAdminKeyGuide) {
                        VStack(alignment:.leading,spacing:14) {
                            Text(L("1. В разделе Admin keys нажми «Create new Admin key».","1. Under Admin keys, select Create."))
                                .font(.system(size:12,weight:.medium))
                                .foregroundStyle(Palette.ink)
                            setupExample(
                                "admin-key-list",
                                description:L("Список Admin keys с выделенной кнопкой Create new Admin key","Admin keys list with Create highlighted"),
                                maxWidth:800
                            )

                            Text(L("2. Введи понятное название, например MCP CLVN, выбери срок действия и нужные разрешения. Нажми «Create admin key».","2. Choose a name, expiration and required permissions. Select Create admin key."))
                                .font(.system(size:12,weight:.medium))
                                .foregroundStyle(Palette.ink)
                                .fixedSize(horizontal:false,vertical:true)
                            setupExample(
                                "admin-key-dialog",
                                description:L("Форма создания ключа с выделенной кнопкой Create admin key","Key creation form"),
                                maxWidth:520
                            )
                            Label(L("Скопируй созданный ключ сразу: OpenAI может показать его только один раз. Не отправляй его в чат и не оставляй в документах.","Copy the new key now. Do not send it to chat."),
                                  systemImage:"lock.shield")
                                .font(.system(size:11))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                        .padding(.top,12)
                    } label: {
                        Label(L("Как создать Admin API Key — инструкция со скриншотами","How to create an Admin API Key"),
                              systemImage:"photo.on.rectangle.angled")
                            .font(.system(size:12,weight:.semibold))
                            .foregroundStyle(Palette.accent)
                    }
                    .tint(Palette.accent)

                    SecureField(L("Вставь Admin API Key (временный)","Temporary Admin API Key"),text:$adminKey)
                        .textFieldStyle(.roundedBorder)
                        .privacySensitive()
                    Label(L("Это не подписка ChatGPT и не ключ для постоянной работы. MCP CLVN передаёт его только на время проверки и создания туннелей.","This is neither a ChatGPT subscription nor a regular project key."),
                          systemImage:"lock.shield")
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                }

                VStack(alignment:.leading,spacing:9) {
                    HStack(spacing:8) {
                        Image(systemName:"person.crop.circle.badge.exclamationmark")
                            .foregroundStyle(Palette.warning)
                        Text(L("Не получается создать ключ?","Cannot create a key?"))
                            .font(.system(size:12,weight:.semibold))
                            .foregroundStyle(Palette.ink)
                    }
                    Text(L("Попроси владельца организации или администратора OpenAI Platform предоставить права Tunnels Read + Manage и право создавать Admin API Keys. Без этих прав автоматическое создание может вернуть ошибку 403.","Ask the organization owner to check your permissions."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                    setupExternalLink(L("Посмотреть роли и разрешения","View roles and permissions"),
                                      "https://platform.openai.com/settings/organization/people/roles")
                }
                .padding(13)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.background.opacity(0.5),in:RoundedRectangle(cornerRadius: 7))

                HStack(spacing:12) {
                    Button(L("Проверить доступ и список туннелей","Check access and list tunnels")) {
                        Task {
                            await model.perform("discover",data:[
                                "organizationId":organizationID.trimmingCharacters(in:.whitespacesAndNewlines),
                                "workspaceId":workspaceID.trimmingCharacters(in:.whitespacesAndNewlines),
                                "adminKey":adminKey
                            ])
                        }
                    }
                    .disabled(!canCheckPlatform || model.busy)
                    if model.busy { ProgressView().controlSize(.small) }
                }
                if !canCheckPlatform {
                    Text(!isOrganizationIDValid
                         ? L("Вставь Organization ID в формате org-... (или org_...). После этого кнопка проверки станет доступна, если ключ тоже заполнен.","Enter an Organization ID starting with org-.")
                         : L("Вставь Admin API Key — затем можно проверить доступ и список туннелей.","Enter the Admin API Key to check access."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.quiet)
                        .fixedSize(horizontal:false,vertical:true)
                }
                Label(L("Проверка только показывает доступные туннели. Создание выполняется отдельно на следующем шаге — после подтверждения.","This check lists available tunnels without creating any."),
                      systemImage:"checkmark.shield")
                    .font(.system(size:11))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal:false,vertical:true)
            } else {
                VStack(alignment:.leading,spacing:14) {
                    Label(L("Отлично, заново создавать ничего не нужно.","No need to create anything again."),
                          systemImage:"checkmark.circle.fill")
                        .font(.system(size:14,weight:.semibold))
                        .foregroundStyle(Palette.online)
                    Text(L("Открой список туннелей в OpenAI Platform. На следующем шаге вставишь два готовых Tunnel ID: один для TerminalHub и один для PlaywrightHub.","Open your existing tunnels in OpenAI Platform."))
                        .font(.system(size:12))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal:false,vertical:true)
                    setupExternalLink(L("Открыть мои туннели","Open my tunnels"),
                                      "https://platform.openai.com/settings/organization/tunnels")
                    Text(L("Административный API-ключ для импорта готовых Tunnel ID не нужен. Для запуска понадобится отдельный Runtime API Key с правами Tunnels Read + Use — мастер попросит его на следующем шаге.","No admin key is needed to import existing IDs."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                }
                .padding(18)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.background.opacity(0.5),in:RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private var isOrganizationIDValid: Bool {
        let id = organizationID.trimmingCharacters(in:.whitespacesAndNewlines)
        return id.range(of:#"^org[-_][A-Za-z0-9_-]{3,180}$"#,
                        options:.regularExpression) != nil
    }

    private var canCheckPlatform: Bool {
        let key = adminKey.trimmingCharacters(in:.whitespacesAndNewlines)
        return isOrganizationIDValid && !key.isEmpty
    }

    private func setupExample(_ name:String,description:String,maxWidth:CGFloat=620)->some View {
        let steps:[String:[String]]=[
            "admin-key-list":["OpenAI Platform","Admin keys","Create new Admin key"],
            "admin-key-dialog":["MCP CLVN",L("Срок и разрешения","Expiry and permissions"),"Create admin key"],
            "chatgpt-plugin-menu":["ChatGPT",L("Плагины","Plugins"),L("Добавить сервер MCP","Add MCP server")],
            "chatgpt-server-form":["MCP CLVN Terminal",L("Туннель","Tunnel"),L("Твой Tunnel ID","Your Tunnel ID")],
            "chatgpt-connect-confirmation":["MCP CLVN Terminal",L("Подключить","Connect")]
        ]
        return VStack(alignment:.leading,spacing:9) {
            ForEach(Array((steps[name] ?? []).enumerated()),id:\.offset){idx,label in
                HStack(spacing:12){
                    Image(systemName:idx==0 ? "circle.fill":"arrow.turn.down.right").frame(width:16)
                        .foregroundStyle(Palette.accent)
                    Text(label).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.ink)
                }
            }
        }.padding(15).frame(maxWidth:maxWidth,alignment:.leading)
        .background(Palette.inner,in:RoundedRectangle(cornerRadius:9))
        .accessibilityElement(children:.combine).accessibilityHint(description)
    }

    private func setupExternalLink(_ title: String, _ url: String) -> some View {
        Link(destination:URL(string:url)!) {
            Label(title,systemImage:"arrow.up.right.square")
                .font(.system(size:12,weight:.medium))
                .foregroundStyle(Palette.accent)
        }
        .buttonStyle(.plain)
    }

    private func setupGuideCard<Content: View>(
        _ number: String, _ title: String, _ detail: String,
        linkTitle: String, url: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(alignment:.center,spacing:10) {
                Text(number)
                    .font(.system(size:12,weight:.bold,design:.monospaced))
                    .foregroundStyle(Palette.accent)
                    .padding(7)
                    .background(Palette.accentSoft,in:RoundedRectangle(cornerRadius:7))
                Text(title)
                    .font(.system(size:14,weight:.semibold))
                    .foregroundStyle(Palette.ink)
            }
            Text(detail)
                .font(.system(size:12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)
            setupExternalLink(linkTitle,url)
            content()
        }
        .padding(14)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(Palette.background.opacity(0.5),in:RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.stroke.opacity(0.7)))
    }

    private func heading(_ title:String,_ detail:String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.system(size:20,weight:.semibold)).foregroundStyle(Palette.ink)
            Text(detail).font(.system(size:12)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)
        }
    }

    private var tunnelsExist: Bool {
        !model.terminalID.isEmpty && !model.browserID.isEmpty
    }

    private var savedRuntimeKeyExists: Bool {
        PrivateKeychain.exists(TunnelPaths.terminalService) &&
        PrivateKeychain.exists(TunnelPaths.browserService)
    }

    private var keyIssuanceNeedsRecovery: Bool {
        !savedRuntimeKeyExists &&
        ["key-issuing", "key-issued", "recovery-key-issuing",
         "key-recovery-rejected"].contains(model.runtimeKeyIssuanceStatus)
    }

    private var tunnelSetupComplete: Bool {
        tunnelsExist && model.localConfigured && savedRuntimeKeyExists
    }

    private var canSaveTunnelAccess: Bool {
        tunnelsExist && !model.busy &&
        (!runtimeKey.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || savedRuntimeKeyExists)
    }

    private var runtimeKeyRecoverySection: some View {
        VStack(alignment:.leading,spacing:12) {
            Label(L("Проект и Service Account уже созданы","Project and service account already exist."),
                  systemImage:"checkmark.shield.fill")
                .font(.system(size:14,weight:.semibold))
                .foregroundStyle(Palette.online)
            Text(L("Мастер дошёл до выпуска Runtime API Key, но ключ не оказался ","The assistant reached key issuance but could not confirm storage ") +
                 L("в Keychain. Возвращаться к созданию проекта, роли или Service Account не нужно.","in Keychain. Do not recreate the project."))
                .font(.system(size:12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)

            Text(L("OpenAI показывает секрет ключа только при его создании. ","OpenAI shows a key secret only once. ") +
                 L("Если ответ потерялся, старый ключ восстановить нельзя.","If the response was lost, the previous key may exist."))
                .font(.system(size:11))
                .foregroundStyle(Palette.warning)
                .fixedSize(horizontal:false,vertical:true)

            Button {
                inspectRuntimeRecovery()
            } label: {
                Label(recoveryInspected ? L("Проверить существующие ключи ещё раз","Check existing keys again")
                      : L("Проверить Service Account и ключи (только чтение)","Check service account and keys"),
                      systemImage:"arrow.clockwise")
                    .font(.system(size:12,weight:.semibold))
            }
            .disabled(adminKey.isEmpty || model.busy)

            if recoveryInspected {
                if keyAccountReady && keyInventoryChecked {
                    Label(L("Существующий Service Account подтверждён. ","Existing service account verified. ") +
                          L("Найдено его ключей: ","Keys found: ") + String(keyInventoryCount) + ".",
                          systemImage:"checkmark.circle.fill")
                        .font(.system(size:12))
                        .foregroundStyle(Palette.online)
                    Text(L("Возможно, один из них был выпущен при прежней попытке. ","One of them may have been issued earlier. ") +
                         L("Содержимое таких ключей OpenAI больше не показывает.","OpenAI will not display their secrets again."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                } else {
                    Text(L("Проверка ключей не завершена. Не создавай новый ключ, ","Key check incomplete. Do not issue another key ") +
                         L("пока не подтвердится существующий Service Account.","until the existing service account is verified."))
                        .font(.system(size:12))
                        .foregroundStyle(Palette.warning)
                }
            }

            if recoveryInspected && keyAccountReady && keyInventoryChecked &&
               !model.runtimeKeyRecoveryAttempted &&
               ["key-issuing","key-issued"].contains(model.runtimeKeyIssuanceStatus) {
                Toggle(
                    L("Подтверждаю выпуск одного нового ключа для существующего ","I approve issuing one new key for the existing ") +
                    L("Service Account. Прежний ключ может остаться активным.","service account. The old key is not revoked."),
                    isOn:$keyRecoveryConsent
                )
                .toggleStyle(.checkbox)
                .font(.system(size:11))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal:false,vertical:true)
                Button {
                    recoverRuntimeKey()
                } label: {
                    Label(L("Выпустить новый Runtime API Key и сохранить в Keychain","Issue new runtime API key"),
                          systemImage:"key.fill")
                        .font(.system(size:12,weight:.semibold))
                }
                .disabled(!keyRecoveryConsent || adminKey.isEmpty || model.busy)
            } else if model.runtimeKeyRecoveryAttempted {
                Text(L("Одна попытка восстановления ключа уже была выполнена. ","One key recovery attempt has already been made. ") +
                     L("Повторное создание заблокировано. Используй ручной режим.","Duplicate creation is blocked."))
                    .font(.system(size:11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal:false,vertical:true)
            }

            Button(L("Ввести Runtime API Key вручную","Enter runtime API key manually")) {
                runtimeMode = "manual"
            }
            .buttonStyle(.plain)
            .font(.system(size:11,weight:.semibold))
            .foregroundStyle(Palette.accent)
        }
        .padding(15)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(Palette.background.opacity(0.5),
                    in:RoundedRectangle(cornerRadius: 7))
    }

    private var tunnelStep: some View {
        VStack(alignment:.leading,spacing:17) {
            heading(L("3. Подключаем туннели","3. Connect tunnels"),
                    L("Туннели соединяют ChatGPT с твоим Mac. Выполни два действия: создай подключения и сохрани ключ для их работы.","Tunnels connect ChatGPT to this Mac without opening public ports."))

            if tunnelsExist {
                VStack(alignment:.leading,spacing:12) {
                    Label(L("Шаг 1 из 2 · Туннели уже созданы","Step 1 of 2 · Existing tunnels"),
                          systemImage:"checkmark.circle.fill")
                        .font(.system(size:14,weight:.semibold))
                        .foregroundStyle(Palette.online)
                    HStack(spacing:10) {
                        Image(systemName:"terminal")
                            .frame(width:22).foregroundStyle(Palette.accent)
                        Text(L("Терминал","Terminal")).font(.system(size:12,weight:.medium))
                        Spacer()
                        Text(L("Подключён","Connected")).foregroundStyle(Palette.online)
                    }
                    HStack(spacing:10) {
                        Image(systemName:"globe")
                            .frame(width:22).foregroundStyle(Palette.accent)
                        Text("Chrome / Playwright").font(.system(size:12,weight:.medium))
                        Spacer()
                        Text(L("Подключён","Connected")).foregroundStyle(Palette.online)
                    }
                    .font(.system(size:12))
                    Text(model.remoteVerified
                         ? L("Оба Tunnel ID подтверждены OpenAI. Создавать туннели повторно не нужно.","Both tunnel IDs verified by OpenAI.")
                         : L("Оба Tunnel ID сохранены. Проверка прав на их использование выполняется отдельно.","Both IDs saved. Verify permissions."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                    DisclosureGroup(isExpanded:$showTunnelDetails) {
                        VStack(alignment:.leading,spacing:8) {
                            Text(L("Терминал: \(model.terminalID)","Terminal: \(model.terminalID)"))
                            Text(L("Браузер: \(model.browserID)","Browser: \(model.browserID)"))
                        }
                        .font(.system(size:11,design:.monospaced))
                        .foregroundStyle(Palette.muted)
                        .textSelection(.enabled)
                        .padding(.top,8)
                    } label: {
                        Text(L("Показать Tunnel ID","Show tunnel IDs"))
                            .font(.system(size:11))
                            .foregroundStyle(Palette.accent)
                    }
                    .tint(Palette.accent)
                }
                .padding(17)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.background.opacity(0.45),in:RoundedRectangle(cornerRadius: 7))
                Button(changeTunnels ? L("Скрыть изменение туннелей","Hide tunnel changes") : L("Использовать другие туннели","Use other tunnels")) {
                    changeTunnels.toggle()
                }
                .font(.system(size:11))
                .buttonStyle(.plain)
                .foregroundStyle(Palette.quiet)
            } else {
                Label(L("Шаг 1 из 2 · Создать или подключить два туннеля","Step 1 of 2 · Create or connect tunnels"),
                      systemImage:"1.circle.fill")
                    .font(.system(size:14,weight:.semibold))
                    .foregroundStyle(Palette.ink)
            }

            if !tunnelsExist || changeTunnels {
                VStack(alignment:.leading,spacing:12) {
                    Picker(L("Режим","Mode"),selection:$mode) {
                        Text(L("Создать автоматически","Create automatically")).tag("create")
                        Text(L("Подключить существующие","Connect existing")).tag("import")
                    }
                    .pickerStyle(.segmented)
                    if mode == "create" {
                        Text(L("MCP CLVN сначала ищет твои туннели в OpenAI и создаёт только недостающие. Admin API Key нужен только для этого действия.","MCP CLVN checks for existing tunnels first and creates only missing ones. The admin key is needed for setup."))
                            .font(.system(size:12)).foregroundStyle(Palette.muted)
                            .fixedSize(horizontal:false,vertical:true)
                        Button(L("Найти или создать туннели","Find or create tunnels")) {
                            Task {
                                await model.perform("provision",data:[
                                    "confirmed":true,"organizationId":organizationID,
                                    "workspaceId":workspaceID,"adminKey":adminKey
                                ])
                                // Keep the one-time admin key in SwiftUI memory until the
                                // runtime provisioning step finishes. Never persist it.
                            }
                        }
                        .disabled(model.busy || adminKey.isEmpty ||
                                  (organizationID.isEmpty && workspaceID.isEmpty))
                        if adminKey.isEmpty {
                            Text(L("Если нужен новый туннель, вернись на шаг 2 и введи Admin API Key.","To create a new tunnel, return to step 2."))
                                .font(.system(size:11)).foregroundStyle(Palette.quiet)
                        }
                        if model.pending {
                            Label(L("Результат предыдущего создания неизвестен. Сначала проверь туннели в Platform — автоматический повтор запрещён.","Previous creation outcome unknown. Check existing resources first."),
                                  systemImage:"exclamationmark.triangle")
                                .font(.system(size:11))
                                .foregroundStyle(Palette.warning)
                        }
                    } else {
                        Text(L("Вставь два разных Tunnel ID, если уже создал их раньше.","Enter two distinct tunnel IDs."))
                            .font(.system(size:12))
                            .foregroundStyle(Palette.muted)
                        TextField(L("Терминал · tunnel_...","Terminal · tunnel_…"),text:$importedTerminal)
                            .textFieldStyle(.roundedBorder)
                        TextField(L("Браузер · tunnel_...","Browser · tunnel_…"),text:$importedBrowser)
                            .textFieldStyle(.roundedBorder)
                        Button(L("Подключить указанные туннели","Connect these tunnels")) {
                            Task {
                                await model.perform("import",data:[
                                    "confirmed":true,
                                    "terminalId":importedTerminal,
                                    "browserId":importedBrowser
                                ])
                                changeTunnels = false
                            }
                        }
                        .disabled(importedTerminal.isEmpty || importedBrowser.isEmpty || model.busy)
                    }
                }
                .padding(16)
                .background(Palette.background.opacity(0.45),in:RoundedRectangle(cornerRadius: 7))
            }

            if tunnelsExist {
                Divider()
                VStack(alignment:.leading,spacing:12) {
                    if tunnelSetupComplete && !replaceRuntimeKey {
                        Label(L("Шаг 2 из 2 · Ключ сохранён, настройка готова","Step 2 of 2 · Key saved"),
                              systemImage:"checkmark.circle.fill")
                            .font(.system(size:14,weight:.semibold))
                            .foregroundStyle(Palette.online)
                        Text(L("MCP CLVN уже сохранил ключ доступа в macOS Keychain и создал локальные профили. Теперь нажми «Далее» — перейдём к запуску служб.","The key is in Keychain and local profiles are ready. Select Next to start services."))
                            .font(.system(size:12))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal:false,vertical:true)
                        Button(L("Заменить Runtime API Key","Replace runtime API key")) {
                            replaceRuntimeKey = true
                            runtimeKey = ""
                        }
                        .font(.system(size:11))
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                    } else {
                        Label(L("Шаг 2 из 2 · Осталось сохранить ключ доступа","Step 2 of 2 · Save an access key"),
                              systemImage:"key.fill")
                            .font(.system(size:14,weight:.semibold))
                            .foregroundStyle(Palette.ink)
                        Text(L("Туннели готовы. Можешь дать MCP CLVN создать отдельный ключ автоматически — не нужно искать настройки API Keys вручную.","Tunnels are ready. Create a key automatically or enter one manually."))
                            .font(.system(size:12))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal:false,vertical:true)

                        Picker(L("Настройка ключа","Key setup"),selection:$runtimeMode) {
                            Text(L("Автоматически","Automatic")).tag("auto")
                            Text(L("Ввести вручную","Manual")).tag("manual")
                        }
                        .pickerStyle(.segmented)

                        if runtimeMode == "auto" {
                            Label(L("С твоего подтверждения MCP CLVN создаст отдельный Service Account с доступом только Tunnels Read + Use, выпустит ключ и сохранит его в Keychain.","With your approval, the assistant will create restricted credentials."),
                                  systemImage:"wand.and.stars")
                                .font(.system(size:12))
                                .foregroundStyle(Palette.ink)
                                .fixedSize(horizontal:false,vertical:true)

                            Text(L("Нужны права администратора OpenAI Platform на проекты, роли, группы и служебные аккаунты. Если организация не разрешает это, используй ручной способ.","OpenAI admin privileges required."))
                                .font(.system(size:11))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal:false,vertical:true)

                            if adminKey.isEmpty {
                                SecureField(L("Вставь Admin API Key с шага 2","Enter the admin key from step 2"),text:$adminKey)
                                    .textFieldStyle(.roundedBorder)
                                    .privacySensitive()
                            } else {
                                Label(L("Временный Admin API Key уже введён на предыдущем шаге","Temporary admin key already entered"),
                                      systemImage:"checkmark.circle.fill")
                                    .font(.system(size:11))
                                    .foregroundStyle(Palette.online)
                            }

                            if keyIssuanceNeedsRecovery {
                                runtimeKeyRecoverySection
                            } else {
                                VStack(alignment:.leading,spacing:10) {
                                    Text(L("Где взять проект?","Choose a project"))
                                    .font(.system(size:13,weight:.semibold))
                                    .foregroundStyle(Palette.ink)
                                Text(L("В каждой организации OpenAI уже есть Default project, но он не поддерживает прямое создание Service Account. Для MCP CLVN нужен обычный проект. Можем создать его прямо здесь.","The default project does not support direct service account creation. Choose or create a regular project."))
                                    .font(.system(size:11))
                                    .foregroundStyle(Palette.muted)
                                    .fixedSize(horizontal:false,vertical:true)

                                if model.runtimeProjectSelected &&
                                   !model.runtimeOperationPending.isEmpty {
                                    VStack(alignment:.leading,spacing:10) {
                                        Label(L("Предыдущая настройка не завершена. ","Previous setup incomplete. ") +
                                              L("Сначала проверим реальные ресурсы в OpenAI ","Check existing resources first ") +
                                              L("без создания новых.","without creating more."),
                                              systemImage:"exclamationmark.triangle")
                                            .font(.system(size:12))
                                            .foregroundStyle(Palette.warning)
                                            .fixedSize(horizontal:false,vertical:true)
                                        Button {
                                            inspectRuntimeRecovery()
                                        } label: {
                                            Label(recoveryInspected
                                                  ? L("Повторно проверить ресурсы (только чтение)","Recheck resources (read only)")
                                                  : L("Проверить ресурсы OpenAI (без изменений)","Check OpenAI resources without creating any"),
                                                  systemImage:"arrow.clockwise")
                                                .font(.system(size:12,weight:.semibold))
                                        }
                                        .disabled(adminKey.isEmpty || model.busy)
                                        if recoveryInspected && recoveryRoleFound &&
                                           !recoveryRoleIDDiagnostic.isEmpty {
                                            VStack(alignment:.leading,spacing:6) {
                                                Text(L("Диагностика Role ID (режим тестирования)","Role ID diagnostics (test mode)"))
                                                    .font(.system(size:12,weight:.semibold))
                                                    .foregroundStyle(Palette.ink)
                                                Text("Role ID: " +
                                                     (recoveryRoleIDDiagnostic["id"] as? String ?? L("отсутствует","missing")))
                                                    .font(.system(size:11,design:.monospaced))
                                                    .foregroundStyle(Palette.ink)
                                                    .textSelection(.enabled)
                                                Text("resource_type: " +
                                                     (recoveryRoleIDDiagnostic["resourceType"] as? String ?? L("отсутствует","missing")))
                                                    .font(.system(size:11,design:.monospaced))
                                                    .foregroundStyle(Palette.muted)
                                                Text("object: " +
                                                     (recoveryRoleIDDiagnostic["object"] as? String ?? L("отсутствует","missing")))
                                                    .font(.system(size:11,design:.monospaced))
                                                    .foregroundStyle(Palette.muted)
                                                Text(L("Проверка ID: ","ID check: ") +
                                                     (recoveryRoleIDDiagnostic["reason"] as? String ?? L("нет данных","no data")))
                                                    .font(.system(size:11,design:.monospaced))
                                                    .foregroundStyle(recoveryRoleHasValidID
                                                        ? Palette.online : Palette.warning)
                                                Text(L("Это ответ на чтение, он не сохраняется в журнал. ","Read-only response. Nothing saved.") +
                                                     L("API-ключи не показываются.","API keys are hidden."))
                                                    .font(.system(size:10))
                                                    .foregroundStyle(Palette.quiet)
                                            }
                                            .padding(10)
                                            .frame(maxWidth:.infinity,alignment:.leading)
                                            .background(Palette.background.opacity(0.6),
                                                        in:RoundedRectangle(cornerRadius:9))
                                        }

                                        if recoveryInspected && recoveryRoleFound &&
                                           recoveryRolePermissionsValid && !recoveryRoleHasValidID {
                                            Text(L("Разрешения роли уже правильные. ","Role permissions are correct. ") +
                                                 L("Проблема именно в отсутствующем или некорректном Role ID. ","The role ID is missing or invalid. ") +
                                                 L("Новые роли не создаём; используй ручной Runtime API Key.","No new roles will be created."))
                                                .font(.system(size:12))
                                                .foregroundStyle(Palette.warning)
                                                .fixedSize(horizontal:false,vertical:true)
                                            Button(L("Ввести Runtime API Key вручную","Enter runtime API key manually")) {
                                                runtimeMode = "manual"
                                            }
                                            .buttonStyle(.plain)
                                            .font(.system(size:11,weight:.semibold))
                                            .foregroundStyle(Palette.accent)
                                        }
                                        if recoveryInspected &&
                                           !recoveryLastFailure.isEmpty {
                                            DisclosureGroup(isExpanded:$showRecoveryDetails) {
                                                VStack(alignment:.leading,spacing:6) {
                                                    Text(L("Предыдущая операция: ","Previous operation: ") +
                                                         (recoveryLastFailure["operation"] as? String ?? L("неизвестно","unknown")))
                                                    Text(L("Источник: ","Source: ") +
                                                         (recoveryLastFailure["source"] as? String == "post"
                                                          ? L("ответ создания (POST)","creation response (POST)")
                                                          : L("полученный ресурс (GET)","resource lookup (GET)")))
                                                    if let status = recoveryLastFailure["httpStatus"] as? Int {
                                                        Text(L("HTTP-статус создания: ","Creation HTTP status: ") + String(status))
                                                    }
                                                    if let shape = recoveryLastFailure["responseShape"] as? [String:Any] {
                                                        Text(L("Тип идентификатора: ","ID type: ") +
                                                             (shape["idType"] as? String ?? L("неизвестно","unknown")))
                                                        Text(L("Тип ответа: ","Response type: ") +
                                                             (shape["objectKind"] as? String ?? L("неизвестно","unknown")))
                                                        if let keys = shape["fields"] as? [String], !keys.isEmpty {
                                                            Text(L("Поля ответа: ","Response fields: ") +
                                                                 keys.joined(separator:", "))
                                                        }
                                                        if let keys = shape["nestedFields"] as? [String], !keys.isEmpty {
                                                            Text(L("Поля вложенного объекта: ","Nested fields: ") +
                                                                 keys.joined(separator:", "))
                                                        }
                                                        if shape["containsErrorField"] as? Bool == true {
                                                            Text(L("В ответе присутствует поле error. ","Response contains an error field.") +
                                                                 L("Секретные данные не выводятся.","Secrets are hidden."))
                                                        }
                                                    }
                                                    let found = recoveryLastFailure["matchingNamesAfter"] as? Int ?? 0
                                                    Text(L("Совпадений по точному имени после запроса: ","Exact role name matches: ") + String(found))
                                                    Text(L("Это только структура данных OpenAI; ","Only the OpenAI response structure is displayed. ") +
                                                         L("ключи и значения полей не сохраняются.","Keys and field values are not stored."))
                                                        .foregroundStyle(Palette.quiet)
                                                }
                                                .font(.system(size:11,design:.monospaced))
                                                .foregroundStyle(Palette.muted)
                                                .fixedSize(horizontal:false,vertical:true)
                                                .padding(.top,9)
                                            } label: {
                                                Label(L("Диагностика предыдущего ответа (без секретов)","Previous response diagnostics"),
                                                      systemImage:"info.circle")
                                                    .font(.system(size:11))
                                                    .foregroundStyle(Palette.accent)
                                            }
                                            .tint(Palette.accent)
                                        } else if recoveryInspected {
                                            Text(L("Предыдущий ответ не сохранил диагностику. ","No previous diagnostics available. ") +
                                                 L("Новое создание ради диагностики не запускаем.","No creation request will be sent for diagnostics."))
                                                .font(.system(size:11))
                                                .foregroundStyle(Palette.quiet)
                                            Button(L("Продолжить с ручным Runtime API Key","Continue with a manual runtime key")) {
                                                runtimeMode = "manual"
                                            }
                                            .buttonStyle(.plain)
                                            .font(.system(size:11,weight:.semibold))
                                            .foregroundStyle(Palette.accent)
                                        }
                                    }
                                    .padding(12)
                                    .background(Palette.warning.opacity(0.07),
                                                in:RoundedRectangle(cornerRadius: 7))
                                }

                                Picker(L("Проект OpenAI","OpenAI project"),selection:$runtimeProjectMode) {
                                    Text(L("Создать проект MCP CLVN","Create MCP CLVN project")).tag("create")
                                    Text(L("Использовать существующий","Use existing")).tag("existing")
                                }
                                .pickerStyle(.segmented)

                                if runtimeProjectMode == "create" {
                                    if model.runtimeProjectSelected {
                                        Label(L("В прошлой попытке уже был выбран проект. ","A project was selected previously. ") +
                                              L("Сначала проверим его и состояние роли.","Check that project and setup state first."),
                                              systemImage:"checkmark.shield.fill")
                                            .font(.system(size:12))
                                            .foregroundStyle(Palette.muted)
                                            .fixedSize(horizontal:false,vertical:true)
                                        if recoveryInspected {
                                            if recoveryDefaultProject {
                                                Label(L("Ранее выбран Default project. ","Default project selected previously. ") +
                                                      L("Он не подходит для Service Account. ","Service accounts are not supported there. ") +
                                                      L("Создадим отдельный проект MCP CLVN ","A separate MCP CLVN project will be created ") +
                                                      L("после твоего подтверждения.","after approval."),
                                                      systemImage:"exclamationmark.triangle")
                                                    .font(.system(size:12))
                                                    .foregroundStyle(Palette.warning)
                                                    .fixedSize(horizontal:false,vertical:true)
                                            } else if !recoveryProjectAvailable {
                                                Label(L("Прежний проект недоступен. ","Previous project unavailable. ") +
                                                      L("Открой OpenAI Platform и проверь его ","Open OpenAI Platform and check ") +
                                                      L("наличие и права, прежде чем продолжать.","project access before continuing."),
                                                      systemImage:"exclamationmark.triangle")
                                                    .font(.system(size:12))
                                                    .foregroundStyle(Palette.warning)
                                                    .fixedSize(horizontal:false,vertical:true)
                                            } else {
                                                Label(L("Прежний проект подходит. MCP CLVN ","Previous project is eligible. MCP CLVN ") +
                                                      L("использует его повторно, без создания нового.","will reuse it without creating another."),
                                                      systemImage:"checkmark.circle.fill")
                                                    .font(.system(size:12))
                                                    .foregroundStyle(Palette.online)
                                                    .fixedSize(horizontal:false,vertical:true)
                                            }
                                            if recoveryRoleFound {
                                                Label(recoveryRoleValid
                                                      ? L("Роль MCP CLVN найдена и подтверждена. ","Existing MCP CLVN role verified. ") +
                                                        L("Повторное создание не требуется.","No new role needed.")
                                                      : (recoveryRolePermissionsValid && !recoveryRoleHasValidID
                                                         ? L("Разрешения роли правильные, но OpenAI ","Permissions are correct, but OpenAI ") +
                                                           L("не вернул её корректный ID. ","did not return a valid role ID. ") +
                                                           L("Создавать новую роль нельзя.","Do not create another role.")
                                                         : L("Роль найдена, но её разрешения не подходят. ","Role found, but permissions differ. ") +
                                                           L("MCP CLVN может создать новую ограниченную роль ","A new restricted role can be created ") +
                                                           L("после подтверждения.","after confirmation.")),
                                                      systemImage:recoveryRoleValid
                                                        ? "checkmark.circle.fill"
                                                        : "exclamationmark.triangle")
                                                    .font(.system(size:12))
                                                    .foregroundStyle(recoveryRoleValid
                                                        ? Palette.online : Palette.warning)
                                                    .fixedSize(horizontal:false,vertical:true)
                                                if !recoveryRoleValid {
                                                    if recoveryRolePermissionsValid &&
                                                       !recoveryRoleHasValidID {
                                                        Text(L("Это ошибка формата данных OpenAI, ","This is an OpenAI data format issue, ") +
                                                             L("а не недостаток прав. ","not a permission issue. ") +
                                                             L("Автоматическое создание остановлено. ","Automatic creation stopped. ") +
                                                             L("Можно выбрать «Ввести вручную» выше.","You can switch to manual entry."))
                                                            .font(.system(size:11))
                                                            .foregroundStyle(Palette.warning)
                                                            .fixedSize(horizontal:false,vertical:true)
                                                        if let keys = recoveryRoleResponseShape["fields"] as? [String] {
                                                            Text(L("Поля объекта роли: ","Role fields: ") +
                                                                 (keys.isEmpty ? L("нет","none") : keys.joined(separator:", ")))
                                                                .font(.system(size:10,design:.monospaced))
                                                                .foregroundStyle(Palette.quiet)
                                                        }
                                                        Button(L("Перейти к ручному вводу Runtime API Key","Enter runtime key manually")) {
                                                            runtimeMode = "manual"
                                                        }
                                                        .font(.system(size:11,weight:.semibold))
                                                        .buttonStyle(.plain)
                                                        .foregroundStyle(Palette.accent)
                                                    }
                                                    if !recoveryMissingPermissions.isEmpty {
                                                        Text(L("Не хватает: ","Missing: ") +
                                                             recoveryMissingPermissions.joined(separator:", "))
                                                            .font(.system(size:11))
                                                            .foregroundStyle(Palette.warning)
                                                            .fixedSize(horizontal:false,vertical:true)
                                                    }
                                                    if !recoveryUnexpectedPermissions.isEmpty {
                                                        Text(L("Лишние разрешения: ","Excess permissions: ") +
                                                             recoveryUnexpectedPermissions.joined(separator:", "))
                                                            .font(.system(size:11))
                                                            .foregroundStyle(Palette.warning)
                                                            .fixedSize(horizontal:false,vertical:true)
                                                    }
                                                    if !recoveryRolePermissionsValid {
                                                        Toggle(
                                                            L("Разрешаю создать отдельную роль MCP CLVN ","I approve a separate restricted role ") +
                                                            L("с Tunnels Read + Use. Прежнюю роль не изменять.","with Tunnels Read + Use. Keep the existing role unchanged."),
                                                            isOn:$recoveryRoleReplacementConfirmed
                                                        )
                                                        .toggleStyle(.checkbox)
                                                        .font(.system(size:11))
                                                        .foregroundStyle(Palette.ink)
                                                        .fixedSize(horizontal:false,vertical:true)
                                                    }
                                                }
                                            } else if model.runtimeOperationPending == "role" {
                                                if recoveryRetryExhausted {
                                                    Text(L("Автоматический повтор создания роли уже ","The automatic retry was already ") +
                                                         L("использован. Больше не отправляем POST. ","used. No further creation request will be sent.") +
                                                         L("Выбери «Ввести вручную» выше, либо ","Choose Manual above or ") +
                                                         L("проверь роль в OpenAI Platform.","check the role in OpenAI Platform."))
                                                        .font(.system(size:12))
                                                        .foregroundStyle(Palette.warning)
                                                        .fixedSize(horizontal:false,vertical:true)
                                                } else {
                                                    Text(L("OpenAI не показывает роль из предыдущей ","OpenAI does not show the role from the previous ") +
                                                         L("попытки. Повторный запрос допустим ","attempt. A single retry is allowed ") +
                                                         L("только один раз после твоего согласия.","only with your explicit approval."))
                                                        .font(.system(size:12))
                                                        .foregroundStyle(Palette.warning)
                                                        .fixedSize(horizontal:false,vertical:true)
                                                    Toggle(
                                                        L("Разрешаю один повтор создания отсутствующей роли","I approve one retry to create the role"),
                                                        isOn:$recoveryRoleRetryConfirmed
                                                    )
                                                    .toggleStyle(.checkbox)
                                                    .font(.system(size:11))
                                                    .foregroundStyle(Palette.ink)
                                                }
                                            }
                                        }
                                    } else {
                                        Label(L("MCP CLVN создаст отдельный проект, а затем ","MCP CLVN will create a separate project and ") +
                                              L("ограниченный ключ для туннелей. ","a restricted key for tunnels.") +
                                              L("Не нужно создавать проект заранее.","No need to create a project first."),
                                              systemImage:"plus.circle.fill")
                                            .font(.system(size:12))
                                            .foregroundStyle(Palette.online)
                                            .fixedSize(horizontal:false,vertical:true)
                                    }
                                    if !model.runtimeProjectSelected || recoveryInspected {
                                        Button {
                                            configureRuntimeAutomatically()
                                        } label: {
                                            Label(model.runtimeProjectSelected &&
                                                  recoveryRoleFound && !recoveryRoleValid
                                                  ? L("Создать безопасную роль и продолжить","Create restricted role and continue")
                                                  : (model.runtimeProjectSelected
                                                     ? L("Продолжить проверенную настройку","Continue verified setup")
                                                     : L("Создать проект MCP CLVN и ключ доступа","Create MCP CLVN project and access key")),
                                                  systemImage:"wand.and.stars")
                                                .font(.system(size:13,weight:.semibold))
                                        }
                                        .disabled(adminKey.isEmpty || model.busy ||
                                            (model.runtimeProjectSelected &&
                                                (!recoveryProjectAvailable ||
                                                 (recoveryRoleFound && !recoveryRoleValid &&
                                                  (recoveryRolePermissionsValid ||
                                                   !recoveryRoleReplacementConfirmed)))) ||
                                            (model.runtimeOperationPending == "role" &&
                                                !recoveryRoleFound &&
                                                (recoveryRetryExhausted ||
                                                 !recoveryRoleRetryConfirmed)))
                                    }
                                } else {
                                    if !runtimeProjectsLoaded {
                                        Button {
                                            loadRuntimeProjects()
                                        } label: {
                                            Label(L("Найти доступные проекты","Find available projects"),systemImage:"magnifyingglass")
                                        }
                                        .disabled(adminKey.isEmpty || model.busy)
                                    } else if runtimeProjects.isEmpty {
                                        Text(L("Подходящих проектов не найдено. Default project использовать нельзя. Выбери «Создать проект MCP CLVN» выше.","No eligible projects. Default project is not supported. Choose Create MCP CLVN project."))
                                            .font(.system(size:12))
                                            .foregroundStyle(Palette.warning)
                                            .fixedSize(horizontal:false,vertical:true)
                                        Button(L("Проверить список ещё раз","Refresh project list")) {
                                            loadRuntimeProjects()
                                        }
                                        .disabled(adminKey.isEmpty || model.busy)
                                    } else {
                                        Picker(L("Выбери проект","Select project"),selection:$chosenRuntimeProject) {
                                            ForEach(runtimeProjects) { project in
                                                Text(project.name).tag(project.id)
                                            }
                                        }
                                        .pickerStyle(.menu)
                                        Button {
                                            configureRuntimeAutomatically()
                                        } label: {
                                            Label(L("Использовать проект и создать ключ","Use this project and create a key"),
                                                  systemImage:"wand.and.stars")
                                                .font(.system(size:13,weight:.semibold))
                                        }
                                        .disabled(chosenRuntimeProject.isEmpty || adminKey.isEmpty || model.busy ||
                                            (model.runtimeProjectSelected &&
                                             (!recoveryInspected || !recoveryProjectAvailable ||
                                              (recoveryRoleFound && !recoveryRoleValid &&
                                               (recoveryRolePermissionsValid ||
                                                !recoveryRoleReplacementConfirmed)) ||
                                              (model.runtimeOperationPending == "role" &&
                                               !recoveryRoleFound &&
                                               (recoveryRetryExhausted ||
                                                !recoveryRoleRetryConfirmed)))))
                                    }
                                }
                                Text(L("Создание проекта и ключа выполняется только после нажатия кнопки. Нужны права владельца организации OpenAI Platform; проекты не удаляются автоматически.","Project and key creation require confirmation."))
                                    .font(.system(size:11))
                                    .foregroundStyle(Palette.quiet)
                                    .fixedSize(horizontal:false,vertical:true)
                            }
                            .padding(14)
                                .background(Palette.background.opacity(0.5),
                                            in:RoundedRectangle(cornerRadius: 7))
                            }

                            if savedRuntimeKeyExists && !model.localConfigured {
                                Button(L("Повторно проверить сохранённый ключ","Recheck saved key")) {
                                    checkSavedRuntimeAndConfigure()
                                }
                                .disabled(model.busy)
                            }
                            Text(L("Если OpenAI откажет в правах, появится объяснение ошибки. Никаких ключей повторно без подтверждения не создаём.","If denied, check permissions or enter the key manually."))
                                .font(.system(size:11))
                                .foregroundStyle(Palette.quiet)
                                .fixedSize(horizontal:false,vertical:true)
                        } else {
                            Text(L("Ручной вариант: создай Restricted API Key в OpenAI Platform с разрешениями Tunnels Read + Use.","Manual setup: create a restricted runtime key with Tunnels Read + Use."))
                                .font(.system(size:12))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal:false,vertical:true)
                            setupExternalLink(L("Открыть API Keys в OpenAI Platform","Open API Keys in OpenAI Platform"),
                                              "https://platform.openai.com/settings/organization/api-keys")
                            SecureField(L("Вставь Runtime API Key","Enter runtime API key"),text:$runtimeKey)
                                .textFieldStyle(.roundedBorder)
                                .privacySensitive()
                            Text(L("Ключ сохраняется только в macOS Keychain, не в конфигурации и не в логах.","Stored only in macOS Keychain."))
                                .font(.system(size:11))
                                .foregroundStyle(Palette.quiet)
                            Button {
                                configureTunnelProfiles()
                            } label: {
                                Label(replaceRuntimeKey ? L("Сохранить новый ключ и продолжить","Save new key and continue")
                                      : L("Сохранить ключ и перейти к запуску служб","Save key and continue to startup"),
                                      systemImage:"arrow.right.circle.fill")
                                    .font(.system(size:13,weight:.semibold))
                            }
                            .disabled(!canSaveTunnelAccess)
                            if !canSaveTunnelAccess {
                                Text(L("Вставь Runtime API Key, чтобы продолжить.","Enter a runtime key to continue."))
                                    .font(.system(size:11))
                                    .foregroundStyle(Palette.warning)
                            }
                        }
                    }
                }
                .padding(17)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.background.opacity(0.45),in:RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(
                    tunnelSetupComplete ? Palette.online.opacity(0.5) : Palette.stroke))
            }

            if !tunnelSetupComplete {
                Label(L("Кнопка «Далее» станет доступна, когда сохраним Runtime API Key и настроим профили.","Next becomes available when the profiles are ready."),
                      systemImage:"info.circle")
                    .font(.system(size:11))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private func loadRuntimeProjects() {
        Task {
            model.busy = true
            model.error = ""
            model.note = ""
            defer { model.busy = false }
            do {
                let result = try await WizardBridge.perform("runtime-projects",
                                                             ["adminKey":adminKey])
                let list = result["projects"] as? [[String:Any]] ?? []
                let parsed = list.compactMap { item -> RuntimeProject? in
                    guard let id = item["id"] as? String,
                          let name = item["name"] as? String else { return nil }
                    return RuntimeProject(id:id,name:name)
                }
                runtimeProjects = parsed
                runtimeProjectsLoaded = true
                chosenRuntimeProject = parsed.first?.id ?? ""
                if parsed.isEmpty {
                    model.note = L("Среди доступных проектов нет подходящих. ","No eligible project found. ") +
                                 L("Default project не поддерживает Service Accounts. ","Default project does not support this operation. ") +
                                 L("Выбери «Создать проект MCP CLVN».","Choose Create MCP CLVN project.")
                } else {
                    model.note = L("Найдены подходящие проекты. Выбери нужный или ","Select an eligible project or ") +
                                 L("создай отдельный проект MCP CLVN.","create a separate MCP CLVN project.")
                }
            } catch {
                model.error = error.localizedDescription
            }
        }
    }

    private func checkSavedRuntimeAndConfigure() {
        Task {
            model.busy = true
            model.error = ""
            model.note = ""
            defer { model.busy = false }
            do {
                _ = try await WizardBridge.perform("check-ownership")
                guard let secret = PrivateKeychain.read(service:TunnelPaths.terminalService),
                      PrivateKeychain.exists(TunnelPaths.browserService) else {
                    model.error = L("В Keychain нет сохранённого Runtime API Key.","No runtime key saved in Keychain.")
                    return
                }
                // A real per-tunnel GET is mandatory before setting up the profiles.
                _ = try await WizardBridge.perform("verify-remote",["runtimeKey":secret])
                _ = try await WizardBridge.perform("configure",["confirmed":true])
                await model.refresh()
                model.navigate(to:3)
                model.note = L("Ключ проверен, профили созданы. Переходим к службам.","Key verified and profiles created.")
            } catch {
                model.error = L("Ключ есть в Keychain, но OpenAI пока не подтвердил доступ. ","Key saved but access not confirmed.") +
                              L("Роли могут применяться до 30 минут. Нажми «Повторно проверить» позже. ","Role changes may take up to 30 minutes.") +
                              error.localizedDescription
            }
        }
    }

    private func inspectRuntimeRecovery() {
        Task {
            model.busy = true
            model.error = ""
            model.note = ""
            defer { model.busy = false }
            do {
                let result = try await WizardBridge.perform(
                    "runtime-inspect",["adminKey":adminKey])
                recoveryLastFailure = result["lastFailure"] as? [String:Any] ?? [:]
                keyInventoryChecked = result["serviceAccountKeyInventoryChecked"] as? Bool ?? false
                keyInventoryCount = result["serviceAccountKeyCount"] as? Int ?? 0
                keyAccountReady = result["serviceAccountReady"] as? Bool ?? false
                keyRecoveryConsent = false
                recoveryRetryExhausted = result["roleRetryAlreadyUsed"] as? Bool ?? false
                recoveryReplacementRoleValid = result["replacementRoleValid"] as? Bool ?? false
                recoveryDefaultProject = result["priorProjectIsDefault"] as? Bool ?? false
                recoveryProjectAvailable = result["priorProjectAvailable"] as? Bool ?? false
                recoveryRoleFound = result["roleFound"] as? Bool ?? false
                recoveryRoleValid = result["roleValid"] as? Bool ?? false
                recoveryRolePermissionsValid = result["rolePermissionsValid"] as? Bool ?? false
                recoveryRoleHasValidID = result["roleHasValidID"] as? Bool ?? false
                recoveryRoleResponseShape = result["roleResponseShape"] as? [String:Any] ?? [:]
                recoveryRoleIDDiagnostic = result["roleIDDiagnostic"] as? [String:Any] ?? [:]
                recoveryMissingPermissions = result["roleMissingPermissions"] as? [String] ?? []
                recoveryUnexpectedPermissions = result["roleUnexpectedPermissions"] as? [String] ?? []
                recoveryRoleRetryConfirmed = false
                recoveryRoleReplacementConfirmed = false
                recoveryInspected = true
                model.note = recoveryRoleFound
                    ? (recoveryRoleValid
                        ? L("Проверили: роль найдена с нужными разрешениями.","Role found with the required permissions.")
                        : (recoveryRolePermissionsValid
                           ? L("Разрешения роли правильные, но API не вернул ","Permissions are correct but OpenAI did not return a ") +
                             L("корректный ID. Повторное создание остановлено.","valid ID. Duplicate creation is blocked.")
                           : L("Проверили: роль создана, но права не подходят. ","Role created with unexpected permissions.") +
                             L("Можно создать отдельную ограниченную роль после подтверждения.","A separate restricted role can be created.")))
                    : L("Проверили: нужная роль не найдена. ","Required role not found.") +
                      L("Для повторного создания требуется отдельное подтверждение.","Retrying creation requires confirmation.")
            } catch {
                recoveryInspected = false
                recoveryRoleIDDiagnostic = [:]
                model.error = L("Не удалось проверить незавершённую настройку: ","Unable to verify pending setup.") +
                              error.localizedDescription
            }
        }
    }

    private func recoverRuntimeKey() {
        Task {
            guard keyRecoveryConsent && recoveryInspected &&
                  keyAccountReady && keyInventoryChecked &&
                  !model.runtimeKeyRecoveryAttempted else {
                model.error = L("Сначала проверь существующий Service Account и ","Check the existing service account before you ") +
                              L("подтверди выпуск нового ключа.","approve a new key.")
                return
            }
            model.busy = true
            model.error = ""
            model.note = ""
            defer { model.busy = false }
            do {
                _ = try await WizardBridge.perform("check-ownership")
                let result = try await WizardBridge.perform("runtime-recover-key",[
                    "confirmed":true,
                    "acknowledgePossiblePreviousKey":true,
                    "adminKey":adminKey
                ])
                guard let secret = result["runtimeKey"] as? String,
                      secret.hasPrefix("sk-") else {
                    model.error = L("OpenAI не вернул секрет нового ключа. ","OpenAI did not return the key secret. ") +
                                  L("Повторное создание запрещено.","Duplicate creation blocked.")
                    await model.refresh()
                    return
                }
                try PrivateKeychain.save(service:TunnelPaths.terminalService,value:secret)
                try PrivateKeychain.save(service:TunnelPaths.browserService,value:secret)
                adminKey = ""
                keyRecoveryConsent = false
                await model.refresh()
                do {
                    _ = try await WizardBridge.perform("verify-remote",
                                                       ["runtimeKey":secret])
                    _ = try await WizardBridge.perform("configure",
                                                       ["confirmed":true])
                    await model.refresh()
                    model.navigate(to:3)
                    model.note = L("Новый Runtime API Key сохранён в Keychain. ","New runtime API key saved. ") +
                                 L("Профили настроены.","Profiles configured.")
                } catch {
                    model.error = L("Новый ключ сохранён в Keychain, но его права ","New key saved in Keychain but access ") +
                                  L("или профили пока не подтверждены: ","or profiles are not yet verified.") +
                                  error.localizedDescription +
                                  L(" Используй проверку сохранённого ключа. "," Recheck the saved key.") +
                                  L("Ещё один ключ не создавай.","Do not issue another key.")
                }
            } catch {
                await model.refresh()
                keyRecoveryConsent = false
                recoveryInspected = false
                model.error = L("Восстановление ключа не завершено: ","Key recovery incomplete.") +
                              error.localizedDescription +
                              L(" Новый запрос автоматически не повторяется."," No automatic retry will be sent.")
            }
        }
    }

    private func configureRuntimeAutomatically() {
        Task {
            if model.runtimeProjectSelected && !recoveryInspected {
                model.error = L("Предыдущая настройка не завершена. ","Previous setup incomplete. ") +
                              L("Сначала нажми «Проверить ресурсы OpenAI (без изменений)».","Select Check OpenAI resources first.")
                return
            }
            if recoveryRoleFound && recoveryRolePermissionsValid &&
               !recoveryRoleHasValidID {
                model.error = L("Роль имеет нужные права, но OpenAI не подтвердил её ID. ","The role has the required permissions but no valid ID. ") +
                              L("Не создаём новую роль. Выбери ручной Runtime API Key.","Do not recreate the role. Select Manual.")
                return
            }
            model.busy = true
            model.error = ""
            model.note = ""
            defer { model.busy = false }
            do {
                _ = try await WizardBridge.perform("check-ownership")
                let data = try await WizardBridge.perform("runtime-auto",[
                    "confirmed":true,
                    "adminKey":adminKey,
                    "projectId": runtimeProjectMode == "existing" ?
                                 chosenRuntimeProject : "",
                    "createProject": runtimeProjectMode == "create",
                    "replaceDefaultProject": recoveryInspected &&
                                             recoveryDefaultProject &&
                                             runtimeProjectMode == "create",
                    "retryMissingRole": recoveryInspected &&
                                        model.runtimeOperationPending == "role" &&
                                        !recoveryRoleFound &&
                                        recoveryRoleRetryConfirmed,
                    "replaceInvalidRole": recoveryInspected &&
                                          recoveryRoleFound &&
                                          !recoveryRolePermissionsValid &&
                                          recoveryRoleReplacementConfirmed
                ])
                guard let secret = data["runtimeKey"] as? String,
                      secret.hasPrefix("sk-") else {
                    model.error = L("OpenAI не выдал ключ. Используй ручную настройку.","OpenAI did not issue a key. Enter it manually.")
                    return
                }
                // Credential travels only over the local Python -> Swift pipe,
                // directly into Keychain. It is never shown or logged.
                try PrivateKeychain.save(service:TunnelPaths.terminalService,value:secret)
                try PrivateKeychain.save(service:TunnelPaths.browserService,value:secret)
                adminKey = ""
                runtimeProjects = []
                chosenRuntimeProject = ""
                // Verification can fail temporarily while organization roles
                // propagate. In that case the issued key remains in Keychain;
                // do NOT create another service account or key.
                do {
                    _ = try await WizardBridge.perform("verify-remote",["runtimeKey":secret])
                    _ = try await WizardBridge.perform("configure",["confirmed":true])
                    await model.refresh()
                    model.navigate(to:3)
                    model.note = L("Ограниченный ключ создан и сохранён в Keychain. Профили готовы.","Restricted key created and saved.")
                } catch {
                    model.error = L("Ключ создан и сохранён в Keychain. Но OpenAI пока ","Key saved to Keychain but OpenAI ") +
                                  L("не подтвердил доступ к туннелям: ","has not confirmed tunnel access.") +
                                  error.localizedDescription +
                                  L(" Повтори проверку ниже, не создавая ещё один ключ."," Recheck below without creating another key.")
                }
            } catch {
                let description = error.localizedDescription
                // Failed POSTs may have changed the local operation journal.
                // Refresh the exact state and require another READ-only
                // inspection instead of letting the user press POST again.
                await model.refresh()
                recoveryInspected = false
                recoveryRoleReplacementConfirmed = false
                recoveryRoleRetryConfirmed = false
                model.error = L("Автоматическая настройка не завершена: ","Automatic setup incomplete.") +
                              description +
                              L(" Используй «Проверить ресурсы OpenAI» или "," Check OpenAI resources or ") +
                              L("переключись на ручной Runtime API Key.","switch to a manual runtime key.")
            }
        }
    }

    private func configureTunnelProfiles() {
        Task {
            do {
                // Before touching shared Keychain services, verify this install
                // owns the local LaunchAgents and ports.
                _ = try await WizardBridge.perform("check-ownership")
                if !runtimeKey.isEmpty {
                    try PrivateKeychain.save(service:TunnelPaths.terminalService,value:runtimeKey)
                    try PrivateKeychain.save(service:TunnelPaths.browserService,value:runtimeKey)
                    runtimeKey=""
                } else if !PrivateKeychain.exists(TunnelPaths.terminalService) ||
                            !PrivateKeychain.exists(TunnelPaths.browserService) {
                    model.error=L("Укажите ограниченный runtime API key для обоих туннелей.","Enter a restricted runtime API key.")
                    return
                }
                await model.perform("configure",data:["confirmed":true],onSuccess:3)
                if model.error.isEmpty { replaceRuntimeKey = false }
            } catch {
                model.error = "Keychain: " + error.localizedDescription
            }
        }
    }

    private var localStep: some View {
        VStack(alignment:.leading,spacing:13) {
            heading(L("4. Службы macOS","4. macOS services"),L("Только пользовательские LaunchAgents, без sudo.","Only user LaunchAgents are installed."))
            Text(model.localConfigured ? L("Профили готовы. Автозапуск каналов включается на шаге 7.","Profiles ready. Enable auto-start in step 7.") :
                 L("Сначала настройте профили туннелей на предыдущем шаге.","Configure tunnel profiles first."))
                .foregroundStyle(Palette.muted)
            Label(L("Проверяются конфликты портов и принадлежность каждой службы.","Checking port conflicts and service ownership."),
                  systemImage:"lock.shield").font(.system(size:12))
            Label(L("Другие установки MCP CLVN не перезаписываются и не останавливаются.","Other installations will not be overwritten or stopped."),
                  systemImage:"info.circle").font(.system(size:12))
            Button(L("Установить локальные службы","Install local services")) {
                Task { await model.perform("install",data:["confirmed":true],onSuccess:4) }
            }.disabled(!model.localConfigured||model.busy)
            if model.localServicesInstalled {
                Label(L("Службы установлены","Services installed"),systemImage:"checkmark.circle")
                    .foregroundStyle(Palette.online)
            }
            Text(L("При конфликте другой установки операция блокируется. Миграция — отдельное явное действие.","Conflicting installations block setup. Migration requires a separate action."))
                .font(.system(size:11)).foregroundStyle(Palette.quiet)
        }
    }

    private var chromeStep: some View {
        VStack(alignment:.leading,spacing:13) {
            heading(L("5. Личный Chrome","5. Personal Chrome"),
                    L("Playwright подключается к твоему открытому Google Chrome, а не создаёт отдельный профиль.","Playwright connects to your Chrome profile through its extension."))
            chromeVersionNotice

            Text(L("1. Установи официальное расширение Playwright в Chrome","1. Install the official Playwright Extension in Chrome"))
                .font(.system(size:13,weight:.semibold))
                .foregroundStyle(Palette.ink)
            Button {
                guard let storeURL = URL(string:"https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm") else { return }
                if let chrome=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.google.Chrome") {
                    NSWorkspace.shared.open([storeURL],withApplicationAt:chrome,
                                            configuration:NSWorkspace.OpenConfiguration()) { _, error in
                        if let error {
                            DispatchQueue.main.async {
                                model.error=L("Не удалось открыть Chrome Web Store: ","Could not open Chrome Web Store")+error.localizedDescription
                            }
                        }
                    }
                } else {
                    NSWorkspace.shared.open(storeURL)
                }
            } label: {
                Label(L("Установить Playwright Extension · Chrome Web Store","Install Playwright Extension · Chrome Web Store"),
                      systemImage:"arrow.down.circle")
                    .font(.system(size:12,weight:.semibold))
            }
            Text(L("В Chrome Web Store нажми «Установить». Chrome попросит подтвердить доступ расширения к вкладкам. Без этого шага Browser MCP и AutoSend не смогут управлять браузером.","Select Add to Chrome and review the requested tab permissions. Browser MCP and AutoSend need extension access."))
                .font(.system(size:12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)
            Text(L("2. Скопируй токен из расширения","2. Copy the extension token"))
                .font(.system(size:13,weight:.semibold))
                .foregroundStyle(Palette.ink)
            if model.browserMode == "extension" {
                Label(L("Playwright Extension уже подключено · вкладки MCP CLVN в фоне","Playwright Extension connected · background MCP CLVN tabs"),
                      systemImage:"checkmark.circle.fill")
                    .font(.system(size:12,weight:.semibold))
                    .foregroundStyle(Palette.online)
            } else {
                Text(L("Нажми значок Playwright Extension на панели Chrome → Manage clients → скопируй PLAYWRIGHT_MCP_EXTENSION_TOKEN и вставь ниже. Не отправляй токен в чат. Мастер сохранит его только на этом Mac и сначала проверит соединение.","Open Playwright Extension → Manage clients. Copy PLAYWRIGHT_MCP_EXTENSION_TOKEN into the field below. Never send it to chat. The assistant checks the connection before saving it on this Mac."))
                    .font(.system(size:12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal:false,vertical:true)
                SecureField(L("Токен Playwright Extension","Playwright Extension token"), text:$extensionToken)
                    .textContentType(.password)
                    .font(.system(size:12))
                Text(L("3. Проверь доступ и включи Browser MCP","3. Verify access and enable Browser MCP"))
                    .font(.system(size:13,weight:.semibold))
                    .foregroundStyle(Palette.ink)
                Button {
                    let token = extensionToken
                    extensionToken = ""
                    Task { await model.perform("activate-browser-extension",
                        data:["confirmed":true, "token":token]) }
                } label: {
                    Label(L("Проверить и включить фоновый режим","Verify and enable background mode"),
                          systemImage:"rectangle.3.group")
                        .font(.system(size:12,weight:.semibold))
                }
                .disabled(model.busy || extensionToken.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Text(L("Подключение и список вкладок проверяются отдельно на порту 8999. ","Tab access is checked separately on port 8999. ") +
                     L("Если проверка не пройдёт, MCP CLVN сохранит предыдущие настройки. ","If verification fails, existing settings are retained. ") +
                     L("На Chrome 157 служебная вкладка первого подключения может один раз перехватить фокус.","Chrome 157 may briefly focus the setup tab."))
                    .font(.system(size:11))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Divider()

            Text(L("4. Запусти локальные службы","4. Start local services"))
                .font(.system(size:13,weight:.semibold))
                .foregroundStyle(Palette.ink)
            HStack {
                Button(L("Запустить Terminal MCP","Start Terminal MCP")) {
                    Task { await model.perform("start-local",
                        data:["confirmed":true,"group":"terminal"]) }
                }
                Button(L("Запустить Playwright и туннель","Start Playwright and tunnel")) {
                    Task { await model.perform("start-local",
                        data:["confirmed":true,"group":"playwright"]) }
                }
            }
            .disabled(model.busy || !model.localServicesInstalled)

            Text(L("3. Проверь доступность MCP","Check MCP availability"))
                .font(.system(size:13,weight:.semibold))
                .foregroundStyle(Palette.ink)
            Button(L("Проверить локальные MCP","Check local MCP services")) {
                Task { await model.perform("verify-local") }
            }
            .disabled(model.busy)
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Label("Terminal: \(model.terminalReady ? L("готов","ready") : L("не подтверждён","not verified"))",
                          systemImage:model.terminalReady ? "checkmark.circle" : "circle.dotted")
                    Spacer()
                    Label("Browser MCP: \(model.browserMcpReady ? L("готов","ready") : L("не подтверждён","not verified"))",
                          systemImage:model.browserMcpReady ? "checkmark.circle" : "circle.dotted")
                }
                Label(L("Вкладки Chrome Extension: ","Chrome Extension tabs: ") + "\(model.browserReady ? L("доступны","available") : L("не подтверждены","not verified"))",
                      systemImage:model.browserReady ? "checkmark.circle" : "circle.dotted")
            }
            .font(.system(size:12))
            if model.browserMcpReady && !model.browserReady {
                Text(model.browserDetail.isEmpty
                     ? L("Playwright MCP запущен, но Chrome пока не отдал список вкладок. ","Playwright MCP is running, but Chrome tab access is not confirmed.") +
                       L("Проверь разрешения Playwright Extension. Терминал перезапускать не нужно.","Check extension permissions and token.")
                     : model.browserDetail)
                    .font(.system(size:11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal:false,vertical:true)
            } else if model.terminalReady && !model.browserMcpReady {
                Text(L("Terminal MCP уже доступен. Запусти Playwright и proxy, ","Terminal MCP is available. Start Playwright, ") +
                     L("после чего проверь Browser MCP. Терминал перезапускать не нужно.","then check Browser MCP."))
                    .font(.system(size:11))
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Text(L("Проверка здесь локальная. Для полного подтверждения подключения ","This test checks local services. ") +
                 L("на следующем этапе нужен реальный вызов MCP из ChatGPT.","Confirm the connection by calling a tool in ChatGPT."))
                .font(.system(size:11))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)
        }
        .onAppear {
            if !model.busy {
                Task { await model.perform("verify-local") }
            }
        }
    }

    private var chatgptStep: some View {
        VStack(alignment:.leading,spacing:13) {
            heading(L("6. Подключение в ChatGPT","6. Connect in ChatGPT"),
                    L("Добавь два персональных MCP-плагина — отдельно для терминала и браузера.","Add two personal MCP connections."))
            Text(L("ChatGPT создаёт подключения на сайте. MCP CLVN не получает доступ к твоему аккаунту ChatGPT.","Connections are created on the ChatGPT website. MCP CLVN does not receive your account credentials."))
                .font(.system(size:12)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)

            Button {
                NSWorkspace.shared.open(URL(string:"https://chatgpt.com/plugins")!)
            } label: {
                Label(L("Открыть плагины ChatGPT","Open ChatGPT plugins"),systemImage:"arrow.up.right.square")
            }

            VStack(alignment:.leading,spacing:9) {
                Label(L("1. На странице плагинов нажми «Добавить» (справа сверху).","1. On the plugins page, select Add in the upper right."),
                      systemImage:"1.circle")
                Label(L("2. Выбери «Добавить пользовательский сервер MCP».","2. Select Add custom MCP server."),
                      systemImage:"2.circle")
                Label(L("3. Укажи имя плагина и в разделе «Подключение» выбери «Туннель».","3. Enter a plugin name and select Tunnel as the connection type."),
                      systemImage:"3.circle")
                Label(L("4. Выбери нужный туннель из списка или вставь Tunnel ID ниже.","4. Select the matching tunnel or paste its ID below."),
                      systemImage:"4.circle")
                Label(L("5. Выбери «Без аутентификации», подтверди предупреждение и нажми «Создать в виде плагина».","5. For this private tunnel only, choose No authentication, review the warning and select Create as plugin."),
                      systemImage:"5.circle")
                Label(L("6. ChatGPT автоматически откроет окно «Подключить». Нажми кнопку подключения — искать плагин в «Личные» не нужно.","6. Select Connect in the confirmation window."),
                      systemImage:"6.circle")
            }
            .font(.system(size:12))
            .foregroundStyle(Palette.ink)
            .fixedSize(horizontal:false,vertical:true)

            DisclosureGroup(isExpanded:$showChatGPTFormGuide) {
                VStack(alignment:.leading,spacing:10) {
                    Text(L("1–2. На странице ChatGPT Plugins нажми «Добавить» → «Добавить пользовательский сервер MCP».","1–2. Open the custom server form from ChatGPT Plugins."))
                        .font(.system(size:12,weight:.semibold))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal:false,vertical:true)
                    setupExample(
                        "chatgpt-plugin-menu",
                        description:L("Страница ChatGPT Plugins с раскрытым меню «Добавить» и пунктом «Добавить пользовательский сервер MCP»","ChatGPT plugin menu")
                    )
                    Text(L("3–5. Заполни форму подключения. Ниже пример для MCP CLVN Terminal. Название и описание можно изменить. Вместо Tunnel ID в примере используй ID, который создал твой мастер.","3–5. Use your own terminal ID, not the one shown in the example."))
                        .font(.system(size:12))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                    setupExample(
                        "chatgpt-server-form",
                        description:L("Форма добавления пользовательского MCP-сервера: название MCP CLVN Terminal, описание Терминал, подключение Туннель, Tunnel ID, без аутентификации и кнопка Создать в виде плагина","Example custom terminal server form")
                    )
                    Text(L("Для локальных серверов MCP CLVN с доступом через Secure MCP Tunnel выбери «Без аутентификации»: это означает отсутствие дополнительного OAuth на уровне самого MCP-сервера, а не публичный доступ к туннелю.","No authentication refers to the extra MCP OAuth layer only. Never expose a public server without protection."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                }
                .padding(.top,12)
            } label: {
                Label(L("Как подключить MCP — инструкция со скриншотами","Connect MCP · Instructions"),
                      systemImage:"photo.on.rectangle.angled")
                    .font(.system(size:12,weight:.semibold))
                    .foregroundStyle(Palette.accent)
            }
            .tint(Palette.accent)

            DisclosureGroup(isExpanded:$showChatGPTNextSteps) {
                VStack(alignment:.leading,spacing:9) {
                    Label(L("После «Создать в виде плагина» ChatGPT автоматически предложит подключить новый MCP CLVN Terminal.","After creating the plugin, confirm the connection."),
                          systemImage:"checkmark.circle")
                    setupExample(
                        "chatgpt-connect-confirmation",
                        description:L("Автоматическое окно подключения только что созданного плагина MCP CLVN Terminal с выделенной кнопкой «Подключить»","ChatGPT connection dialog")
                    )
                    Label(L("Нажми «Подключить» в появившемся окне. Переходить в раздел «Личные» и искать там плагин не требуется.","Select Connect in the dialog."),
                          systemImage:"checkmark.shield")
                    Label(L("Повтори создание и подключение для MCP CLVN Browser, выбрав второй Tunnel ID.","Repeat for Browser using the second tunnel ID."),
                          systemImage:"arrow.2.circlepath")
                    Text(L("На шаге 7 проверь оба подключения реальными read-only вызовами инструментов.","Test both connections in step 7."))
                        .font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                }
                .font(.system(size:12))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal:false,vertical:true)
                .padding(.top,12)
            } label: {
                Label(L("После создания: автоматическое подключение","After creation: connection dialog"),
                      systemImage:"list.bullet.rectangle")
                    .font(.system(size:12,weight:.semibold))
                    .foregroundStyle(Palette.accent)
            }
            .tint(Palette.accent)

            VStack(alignment:.leading,spacing:10) {
                Text(L("Создай два отдельных подключения","Create two separate connections."))
                    .font(.system(size:13,weight:.semibold))
                    .foregroundStyle(Palette.ink)
                chatgptTunnelRow(name:"MCP CLVN Terminal", description:L("Терминал","Terminal"), tunnelID:model.terminalID)
                chatgptTunnelRow(name:"MCP CLVN Browser", description:"Chrome / Playwright", tunnelID:model.browserID)
            }
            .padding(13)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(Palette.background.opacity(0.45),
                        in:RoundedRectangle(cornerRadius: 7))

            Text(L("Прямой ссылки для открытия формы добавления MCP-сервера у ChatGPT нет: меню «Добавить» нужно нажать вручную.","No direct link to the form is available."))
                .font(.system(size:11)).foregroundStyle(Palette.quiet)
                .fixedSize(horizontal:false,vertical:true)
            Text(L("Если туннель не появляется в списке, проверь выбранный ChatGPT Workspace и права Tunnels Read + Use.","If a tunnel is missing, verify workspace and permissions."))
                .font(.system(size:11)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal:false,vertical:true)
            HStack {
                Button(L("Я добавил плагины — к проверке","Plugins added · verify")) {
                    Task { await model.perform("chatgpt-instructions",
                        data:["confirmed":true],onSuccess:6) }
                }
            }
            Text(L("Terminal выполняет команды с правами пользователя Mac. Browser может работать в уже авторизованных вкладках.","Terminal executes commands with your Mac account privileges."))
                .font(.system(size:12)).foregroundStyle(Palette.warning)
            Text(L("Вход в ChatGPT не является административной API-авторизацией. Cookies не извлекаются.","Signing in to ChatGPT does not grant organization admin permissions."))
                .font(.system(size:11)).foregroundStyle(Palette.quiet)
        }
    }

    private func chatgptTunnelRow(name: String, description: String, tunnelID: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                VStack(alignment:.leading,spacing:2) {
                    Text(name).font(.system(size:12,weight:.semibold))
                        .foregroundStyle(Palette.ink)
                    Text(description).font(.system(size:11))
                        .foregroundStyle(Palette.muted)
                }
                Spacer()
                Button(L("Скопировать Tunnel ID","Copy Tunnel ID")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(tunnelID, forType:.string)
                }
                .disabled(tunnelID.isEmpty)
                .font(.system(size:11))
            }
            Text(tunnelID.isEmpty ? L("Tunnel ID ещё не создан — вернись к шагу 3.","Tunnel ID not created yet. Return to step 3.") : tunnelID)
                .font(.system(size:11,design:.monospaced))
                .foregroundStyle(tunnelID.isEmpty ? Palette.warning : Palette.muted)
                .lineLimit(2)
                .textSelection(.enabled)
        }
        .padding(.vertical,4)
    }

    private var finalStep: some View {
        VStack(alignment:.leading,spacing:13) {
            heading(L("7. Проверка готовности","7. Verify readiness"),L("Автозапуск и проверка связи","Login settings and connection checks"))
            HStack {
                Text(L("При входе в macOS","At macOS login")).font(.headline)
                Spacer()
                Button(model.loginStart == "on" ? L("Отключить автозапуск","Disable auto-start") : L("Включить автозапуск","Enable auto-start")) {
                    Task { await model.perform("login-start", data:["confirmed":true, "enabled":model.loginStart != "on"]) }
                }.disabled(model.busy || !model.localServicesInstalled || model.loginStart == "unavailable")
            }
            Text(model.loginStart == "unavailable" ? L("Сначала установите службы на шаге 4.","Install services in step 4 first.") :
                L("Оба туннеля, браузер и прокси будут запускаться в фоне без окна приложения и перезапускаться после сбоя. Изменения действуют со следующего входа. Стоп отключает канал до запуска или нового входа.","Auto-start runs both tunnels, browser and proxy in the background and retries after a crash. Changes apply at next login. Stop lasts until Start or the next login."))
                .font(.system(size:12)).foregroundStyle(Palette.muted).fixedSize(horizontal:false, vertical:true)
            Divider()
            HStack {
                Button(L("Проверить локальные MCP","Check local MCP services")) {
                    Task { await model.perform("verify-local") }
                }
                Button(L("Проверить tunnel-client doctor","Run tunnel-client doctor")) {
                    Task { await model.perform("doctor") }
                }
            }.disabled(model.busy)
            Label("Terminal: \(model.terminalReady ? L("MCP tools/list доступен","MCP tools/list available") : L("ожидает проверки","awaiting verification"))",
                  systemImage:model.terminalReady ? "checkmark.circle" : "circle")
            Label("Browser: \(model.browserReady ? L("MCP tools/list доступен","MCP tools/list available") : L("ожидает проверки","awaiting verification"))",
                  systemImage:model.browserReady ? "checkmark.circle" : "circle")
            Divider()
            Label(L("ChatGPT: требуется фактический вызов инструмента из подключённого разговора","ChatGPT: actual tool call required"),
                  systemImage:"exclamationmark.shield").foregroundStyle(Palette.warning)
            Text(L("Локальный MCP, работающий туннель и вызов из ChatGPT — три разные проверки. Мастер не объявляет полное подключение по одному открытому порту.","Local MCP and a running tunnel do not prove chat access."))
                .font(.system(size:12)).foregroundStyle(Palette.muted)
            Text(L("Для проверки вызовите read-only terminal_exec (pwd) или browser_tabs(list) из ChatGPT. Если не работает — проверьте права и workspace.","Call a read-only tool from the target chat."))
                .font(.system(size:12)).foregroundStyle(Palette.ink)
            Button(L("Продолжить без подтверждения ChatGPT","Continue without ChatGPT verification")) {
                Task { await model.perform("dismiss",data:["confirmed":true]) }
            }
            .disabled(model.busy)
            Text(L("Эта кнопка только скрывает мастер при следующем запуске. Доступность ChatGPT остаётся неподтверждённой.","This only hides Setup. It does not confirm connectivity."))
                .font(.system(size:11)).foregroundStyle(Palette.quiet)
        }
    }
}
