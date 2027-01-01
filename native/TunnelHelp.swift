import SwiftUI
import AppKit

/// Local setup help. Verified against the official Secure MCP Tunnel guide on 2026-10-30.
/// Never reads or displays credentials.
enum TunnelGuideKind: String, Identifiable {
    case terminal, playwright
    var id: String { rawValue }
    var name: String { self == .terminal ? "TerminalHub" : "Playwright" }
    var icon: String { self == .terminal ? "terminal" : "globe" }
    var proposedName: String { self == .terminal ? "MCP CLVN — TerminalHub" : "MCP CLVN — Playwright" }
    var keyName: String { self == .terminal ? "MCP CLVN TerminalHub runtime" : "MCP CLVN Playwright runtime" }
    var pluginName: String { self == .terminal ? "ChatTerminalHub" : "PlaywrightHub" }
}

private enum GuideLinks {
    static let tunnels = URL(string: "https://platform.openai.com/settings/organization/tunnels")!
    static let keys = URL(string: "https://platform.openai.com/settings/organization/api-keys")!
    static let roles = URL(string: "https://platform.openai.com/settings/organization/people/roles")!
    static let plugins = URL(string: "https://chatgpt.com/plugins")!
    static let docs = URL(string: "https://developers.openai.com/api/docs/guides/secure-mcp-tunnels")!
}

private struct GuideStep: Identifiable {
    let id: Int
    let title: String
    let detail: String
    var warning: String? = nil
    var action: String? = nil
    var url: URL? = nil
}

private struct GuideStepCard: View {
    let step: GuideStep
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(String(format: "%02d", step.id))
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundStyle(Palette.accent)
                .frame(width: 39, height: 39)
                .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 9) {
                Text(step.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(step.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let warning = step.warning {
                    Label(warning, systemImage: "exclamationmark.shield")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let label = step.action, let url = step.url {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label(label, systemImage: "arrow.up.right.square")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(HubInteractiveButtonStyle(treatment: .bordered))
                    .help(url.absoluteString)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.stroke.opacity(0.8)))
    }
}

struct TunnelInstructionView: View {
    let kind: TunnelGuideKind
    @Environment(\.dismiss) private var dismiss

    private var localServer: String {
        kind == .terminal
        ? L("Terminal MCP уже установлен: единый сервер PTY/Jobs на порту 12848 и профиль chat-terminal-hub.yaml. Новый локальный MCP-сервер создавать не надо.","Terminal MCP uses the unified PTY/Jobs server on port 12848 and the chat-terminal-hub profile.")
        : L("Личный Chrome через CDP (порт MCP 8931) и Safe proxy (127.0.0.1:8940/mcp) уже настроены. В туннель подключается только Safe proxy, не прямой браузерный MCP.","Chrome uses CDP on 8931. Route the tunnel through the safe proxy at 127.0.0.1:8940/mcp.")
    }

    private var steps: [GuideStep] {
        [
            GuideStep(id: 1, title: L("Подготовь организацию и права","Organization and permissions"),
                detail: L("Войди в OpenAI Platform под нужным аккаунтом. Выбери организацию Platform и целевое пространство ChatGPT. Для создания туннеля требуются Tunnels Read + Manage, для запуска и использования — Tunnels Read + Use. Если раздел недоступен, попроси владельца организации назначить роль через Organization → People → Roles / Groups. Изменения прав могут распространяться до 30 минут.","Sign in to OpenAI Platform. Select the organization and target ChatGPT workspace. Verify Secure MCP Tunnels permissions."),
                action: L("Проверить роли в Platform","Check Platform roles"), url: GuideLinks.roles),
            GuideStep(id: 2, title: L("Создай Tunnel ID для \(kind.name)","Create a tunnel for \(kind.name)"),
                detail: L("Platform → Settings → Organization → Tunnels → Create tunnel. Введи название «\(kind.proposedName)» и описание «Private MCP on my Mac · \(kind.name)». В ассоциациях укажи организацию Platform и ChatGPT workspace, в котором планируешь использовать плагин. Сохрани туннель и скопируй выданный идентификатор tunnel_…. Если подходящий туннель уже создан, его можно переиспользовать вместо создания нового.","Platform → Settings → Organization → Tunnels → Create tunnel. Use \(kind.proposedName) and the description Private MCP on my Mac · \(kind.name). Copy the resulting ID. Associate the intended Platform organization and ChatGPT workspace. Reuse an existing tunnel when possible."),
                warning: L("Для TerminalHub и Playwright рекомендуется по одному отдельному Tunnel ID. Публичный домен и входящие порты для Secure MCP Tunnel не нужны.","Use a separate ID for each channel. No public domain or inbound ports required."),
                action: L("Открыть управление туннелями","Manage tunnels"), url: GuideLinks.tunnels),
            GuideStep(id: 3, title: L("Создай runtime API-ключ","Create a runtime API key"),
                detail: L("Platform → Settings → Organization → API keys (Runtime API keys) → Create. Имя ключа «\(kind.keyName)». Выбери Restricted. Разрешения для Tunnels: Read + Use. Остальные API-разрешения не требуются. Скопируй секретный ключ при создании и сохрани его только в MCP CLVN. Лучше выдать отдельный ключ для каждого из двух туннелей.","Platform → Settings → Organization → API keys → Create. Name: \(kind.keyName). Select Restricted, enable Tunnels Read + Use only, and save the secret securely."),
                warning: L("Не выбирай All permissions и не используй Organization Admin API key. Admin-ключ нужен лишь для административного создания или изменения туннелей.","Avoid All permissions. Never use an organization admin key as your runtime key."),
                action: L("Открыть runtime API keys","Open runtime API keys"), url: GuideLinks.keys),
            GuideStep(id: 4, title: L("Заполни настройки MCP CLVN","Configure MCP CLVN"),
                detail: L("Вернись в Настройки туннелей → \(kind.name). В поле TUNNEL ID вставь идентификатор из шага 2, а в API KEY — ключ из шага 3. Нажми «Сохранить». MCP CLVN хранит новый ключ в Keychain macOS, а Tunnel ID — в защищённой конфигурации. Если изменяешь только Tunnel ID, оставь поле нового API-ключа пустым.","Return to Tunnels → \(kind.name). Enter the tunnel ID and runtime key. Save. Leave the key field blank to keep your current key."),
                warning: L("Никому не отправляй API-ключ в чат, скриншот, Git или лог. Нажатие «Сохранить» само по себе не перезапускает работающий туннель.","Keep secrets out of chat, screenshots, Git and logs. Saving does not restart the tunnel.")),
            GuideStep(id: 5, title: L("Примени конфигурацию и проверь локальный MCP","Apply and check local MCP"),
                detail: L("Нажми «Переподключить туннель» и проверь карту в разделе «Сеть». ","Reconnect and check the Network map. ") + "\(kind == .terminal ? L("Для терминала должны работать единый Terminal MCP (PTY/Jobs на 12848) и Secure MCP tunnel.","Terminal requires PTY/Jobs on 12848 and a secure tunnel.") : L("Для Playwright должны работать Личный Chrome через расширение (8931), Safe proxy (8940) и Secure MCP tunnel. Внешний туннель должен направляться на 127.0.0.1:8940/mcp.","Check Chrome (8931), safe proxy (8940) and the secure tunnel. Route the tunnel to 127.0.0.1:8940/mcp."))" + L(" Нужен исходящий HTTPS к api.openai.com:443."," Outbound HTTPS to api.openai.com:443 is required."),
                warning: kind == .terminal ? L("Переподключение терминального туннеля может временно прервать доступ текущего чата к Mac.","Terminal reconnects may interrupt this chat’s access to your Mac.") : L("Не подключай ChatGPT напрямую к браузерному MCP на порту 8931 — используется безопасный прокси на 8940.","Do not connect ChatGPT directly to port 8931. Use the safe proxy.")),
            GuideStep(id: 6, title: L("Подключи туннель к ChatGPT","Connect the tunnel to ChatGPT"),
                detail: L("В ChatGPT открой Plugins → «+» → Add custom MCP server. Название: «\(kind.pluginName)». В Connection выбери Tunnel, затем нужный туннель из списка или вставь тот же tunnel_…. Настрой Authentication по требованиям самого MCP-сервера (это НЕ runtime API-ключ tunnel-client). Прочитай предупреждение о рисках, отметь «I understand and want to continue», нажми «Create as a plugin». Если плагин уже подключён, сначала проверь его существующие настройки.","ChatGPT → Plugins → Add custom MCP server. Name: \(kind.pluginName). Choose Tunnel and select the correct ID. Review and confirm the private connection."),
                action: L("Открыть настройки Plugins в ChatGPT","Open ChatGPT plugins"), url: GuideLinks.plugins),
            GuideStep(id: 7, title: L("Проверь инструменты и соединение","Verify tools and connectivity"),
                detail: L("В ChatGPT выбери этот плагин и проверь безопасный инструмент. Если туннель не отображается, проверь его ассоциацию с workspace и Tunnels Read + Use. Если список инструментов пуст или запросы не проходят, проверь логи соответствующего туннеля в MCP CLVN и документацию. Статус «Процесс запущен» подтверждает только локальный процесс, но не полноценную связь с OpenAI.","Select the plugin in chat and run a read-only check. If missing, verify workspace and Tunnels permissions. A running process is not proof of end-to-end connectivity."),
                action: L("Официальное руководство Secure MCP Tunnel","Official Secure MCP Tunnel guide"), url: GuideLinks.docs)
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: kind.icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .frame(width: 49, height: 49)
                    .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("SECURE MCP TUNNEL · ПОШАГОВО","SECURE MCP TUNNEL · SETUP"))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundStyle(Palette.accent)
                    Text(L("Инструкция · \(kind.name)","Instructions · \(kind.name)"))
                        .font(.system(size: 21, weight: .semibold, design: .default))
                        .foregroundStyle(Palette.ink)
                }
                Spacer()
                Button(L("Готово","Done")) { dismiss() }
                    .buttonStyle(HubInteractiveButtonStyle(treatment: .bordered))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            Rectangle().fill(Palette.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(Palette.online)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("Что уже готово на этом Mac","Local components"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.ink)
                            Text(localServer)
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(Palette.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))

                    ForEach(steps) { step in
                        GuideStepCard(step: step)
                    }

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(Palette.accent)
                        Text(L("Руководство сверено с официальной документацией OpenAI на 30.10.2026. Интерфейс OpenAI Platform/ChatGPT со временем может меняться. Приложение не создаёт туннели и API-ключи за тебя — только помогает настроить уже созданные.","Platform labels and menus may change. Check the official docs for current requirements."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 17)
            }
            Rectangle().fill(Palette.stroke).frame(height: 1)
            HStack {
                Label(L("API-ключи не отображаются в инструкции","API keys are never displayed here"), systemImage: "lock.shield")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.quiet)
                Spacer()
                Button(L("Закрыть инструкцию","Close instructions")) { dismiss() }
                    .buttonStyle(HubInteractiveButtonStyle(treatment: .bordered))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .frame(width: 770, height: 735)
        .background(Palette.background)
        .preferredColorScheme(.dark)
    }
}
