import AppKit
import SwiftUI
import Foundation

func L(_ ru:String,_ en:String)->String { CLVNLanguage.english ? en:ru }
enum CLVNLanguage {
    static var english:Bool { UserDefaults.standard.string(forKey:"clvn.language") == "en" }
    static let store=URL(string:"https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm")!
    static func extensionLink()->some View {
        Link(destination:store){Label("Playwright Extension ↗",systemImage:"globe")}
    }
}
enum CLVNPaths {
    static let userHome = FileManager.default.homeDirectoryForCurrentUser
    /// Distributable builds copy their signed runtime into writable Application Support.
    /// Local developer bundles without RuntimeSeed keep their original source root.
    static let root: String = {
        let sourceRoot = Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL.path
        OnboardingDiagnostics.record("mac.runtime.prepare.requested", ["sourceRoot": sourceRoot])
        guard let seed = Bundle.main.resourceURL?.appendingPathComponent("RuntimeSeed", isDirectory: true),
              FileManager.default.fileExists(atPath: seed.appendingPathComponent("onboarding/cli.py").path),
              FileManager.default.fileExists(atPath: seed.appendingPathComponent("release-manifest.json").path)
        else {
            OnboardingDiagnostics.record("mac.runtime.prepare.developmentMode")
            return sourceRoot
        }

        let fm = FileManager.default
        let support = userHome.appendingPathComponent("Library/Application Support/McpGo", isDirectory: true)
        let installed = support.appendingPathComponent("Runtime", isDirectory: true)
        // Upgrade only release-owned code inside a staged runtime tree. Keep
        // application data and existing tunnel credentials entirely intact.
        do {
            try fm.createDirectory(at: support, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let helper = seed.appendingPathComponent("scripts/upgrade_runtime.py")
            let python = seed.appendingPathComponent("vendor/python/bin/python3")
            guard fm.fileExists(atPath: helper.path),
                  fm.isExecutableFile(atPath: python.path) else {
                NSLog("MCP CLVN release runtime upgrader or bundled Python missing")
                return installed.standardizedFileURL.path
            }
            if let bytes = try? Data(contentsOf:installed.appendingPathComponent("release-manifest.json")),
               let info = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
               let seedBytes=try? Data(contentsOf: seed.appendingPathComponent("release-manifest.json")),
               let seedInfo=try? JSONSerialization.jsonObject(with:seedBytes) as? [String:Any],
               let installedVersion=info["version"] as? String, installedVersion == (seedInfo["version"] as? String), info["platform"] as? String == "macos-arm64",
               fm.fileExists(atPath:installed.appendingPathComponent("onboarding/cli.py").path) {
                return installed.standardizedFileURL.path
            }
            let operation = Process()
            operation.executableURL = python
            operation.arguments = ["-B", helper.path, seed.path, support.path]
            operation.standardOutput = FileHandle.nullDevice
            operation.standardError = FileHandle.nullDevice
            OnboardingDiagnostics.record("mac.runtime.upgrader.spawn", [
                "helper": helper.path, "python": python.path
            ])
            try operation.run()
            operation.waitUntilExit()
            OnboardingDiagnostics.record("mac.runtime.upgrader.exit", [
                "exitCode": operation.terminationStatus
            ])
            if operation.terminationStatus != 0 {
                // The helper restores the previous runtime after an aborted
                // switch. A failed upgrade never reruns first-time onboarding.
                NSLog("MCP CLVN runtime upgrade failed; previous installation retained")
            }
        } catch {
            OnboardingDiagnostics.record("mac.runtime.prepare.failure", [
                "errorType": String(describing: type(of: error))
            ])
            NSLog("MCP CLVN runtime preparation failed: %@", error.localizedDescription)
        }
        return installed.standardizedFileURL.path
    }()
    static let agentDirectory = userHome.appendingPathComponent("Library/LaunchAgents").path
    // Installed version is sourced from this Mac's writable runtime. This
    // fallback also works while an older Dashboard process is still running;
    // it never claims to know the remote ChatGPT plugin record's version.
    static func installedMCPVersion(_ relativePath: String) -> String? {
        let file = URL(fileURLWithPath: root).appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: file),
              let value = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any],
              let version = value["version"] as? String,
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?$"#,
                            options:.regularExpression) != nil else { return nil }
        return version
    }
    static var shouldShowOnboarding: Bool {
        let file=userHome.appendingPathComponent(
            "Library/Application Support/McpGo/Onboarding/state.json")
        guard let data=try? Data(contentsOf:file),
              let json=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let phase=json["phase"] as? String,
              !phase.isEmpty,
              let source=json["installationRoot"] as? String,
              URL(fileURLWithPath:source).standardizedFileURL.path==root
        else { return true }
        return json["wizardDismissed"] as? Bool != true
    }
}

enum Palette {
    static let background = Color(hex: 0x191A1B)
    static let sidebar = Color(hex: 0x232323)
    static let panel = Color(hex: 0x242526)
    static let inner = Color(hex: 0x1F2021)
    static let stroke = Color(hex: 0x414142)
    static let ink = Color(hex: 0xF4F2ED)
    static let muted = Color(hex: 0xC7C4BD)
    static let quiet = Color(hex: 0xA29F98)
    static let accent = Color(hex: 0xE2CCAE)
    static let accentSoft = Color(hex: 0x433D35)
    static let online = Color(hex: 0x88D5AB)
    static let warning = Color(hex: 0xEBC283)
    static let red = Color(hex: 0xFF9787)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

struct AgentState: Decodable { let loaded:Bool; let running:Bool; let pid:Int? }
struct TerminalState: Decodable { let oneshot:AgentState; let tunnel:AgentState }
struct BrowserState: Decodable { let browser:AgentState; let proxy:AgentState; let tunnel:AgentState; let backend:Bool; let proxyReady:Bool; let mcpReady:Bool?; let configured:Bool }
struct MCPVersionState: Decodable { let terminal:String?; let playwright:String? }
struct RecoveryChannelState: Decodable { let desired:Bool; let status:String }
struct MCPRecoveryState: Decodable {
    let terminal:RecoveryChannelState?
    let playwright:RecoveryChannelState?
}
struct HubState: Decodable {
    let installationRoot:String?
    let busy:Bool
    let terminal:TerminalState
    let playwright:BrowserState
    let mcpVersions:MCPVersionState?
    let recovery:MCPRecoveryState?
}
struct ActionResult: Decodable { let ok:Bool?; let error:String? }

private struct Sample {
    let terminal:Bool?, browser:Bool?
}
private struct LinkEvent:Identifiable {
    let id=UUID(),date=Date()
    let text:String
}
@MainActor final class HubModel: ObservableObject {
    @Published var state: HubState?
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    @Published var updated: Date?
    private let base=URL(string:"http://127.0.0.1:8969")!
    private let root=CLVNPaths.root
    private var poller:Timer?
    private var triedBootstrap=false
    init() {
        poller=Timer.scheduledTimer(withTimeInterval:4, repeats:true){ [weak self] _ in
            Task { @MainActor in guard let self, !self.busy else { return }; await self.refresh() }
        }
        Task { await refresh() }
    }
    private func startDashboard() {
        let uid=String(getuid())
        let svc="gui/\(uid)/com.mcphub.dashboard"
        let plistPath=CLVNPaths.agentDirectory + "/com.mcphub.dashboard.plist"
        guard let raw=FileManager.default.contents(atPath:plistPath),
              let plist=(try? PropertyListSerialization.propertyList(from:raw,format:nil))
                    as? [String:Any],
              let arguments=plist["ProgramArguments"] as? [String],
              arguments.contains(where: {
                  URL(fileURLWithPath:$0).standardizedFileURL.path.hasPrefix(root + "/")
              }) else {
            // Never bootstrap an existing LaunchAgent from another MCP CLVN copy.
            return
        }
        let p=Process(); p.executableURL=URL(fileURLWithPath:"/bin/launchctl")
        p.arguments=["bootstrap","gui/\(uid)",plistPath]
        p.standardOutput=Pipe(); p.standardError=Pipe()
        do { try p.run(); p.waitUntilExit() } catch { print("Dashboard bootstrap: \(error)") }
        print("MCP CLVN dashboard bootstrap checked: \(svc)")
    }
    @Published var actionError:String?
    private var previous:Sample?
    @Published fileprivate var events:[LinkEvent]=[]
    private func log(_ text:String){
        events.insert(LinkEvent(text:text),at:0)
        events=Array(events.prefix(40))
    }
    private func record(_ t:Bool?,_ b:Bool?){
        let prev=previous
        if t==nil {
            if prev==nil || prev?.terminal != nil {log(L("Нет ответа от локальной службы","Local service not responding"))}
        } else {
            if prev?.terminal==nil {log(L("Локальная служба отвечает","Local service online"))}
            if prev?.terminal != t {log(t==true ? L("Терминал готов","Terminal ready"):L("Терминал не готов","Terminal not ready"))}
            if prev?.browser != b {log(b==true ? L("Playwright готов","Playwright ready"):L("Playwright не готов","Playwright not ready"))}
        }
        previous=Sample(terminal:t,browser:b)
    }
    private var refreshing=false
    func refresh() async {
        guard !refreshing else{return}; refreshing=true; defer {refreshing=false}
        do {
            var req=URLRequest(url:base.appendingPathComponent("api/status"))
            req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval=4
            let (bytes,res)=try await URLSession.shared.data(for:req)
            guard (res as? HTTPURLResponse)?.statusCode==200 else {throw URLError(.badServerResponse)}
            let incoming=try JSONDecoder().decode(HubState.self,from:bytes)
            guard let remoteRoot=incoming.installationRoot,
                  URL(fileURLWithPath: remoteRoot).standardizedFileURL.path==root else {
                state=nil; record(nil,nil)
                self.error=L("Обнаружена другая установка MCP. Откройте «Первое подключение», чтобы проверить конфликт и выбрать безопасное действие.","Another MCP installation is active. Open Setup to check the conflict.")
                return
            }
            state=incoming
            let t=incoming.terminal, p=incoming.playwright
            record(t.oneshot.running && t.tunnel.running && incoming.recovery?.terminal?.status=="CONNECTED", p.configured && p.browser.running && p.backend && p.proxy.running && p.proxyReady && p.mcpReady==true && p.tunnel.running && incoming.recovery?.playwright?.status=="CONNECTED")
            updated=Date(); error=nil; triedBootstrap=false
        } catch {
            state=nil; record(nil,nil)
            self.error=L("Локальная служба не отвечает. Проверьте журналы и повторите проверку.","No response from the local service. Check logs and try again.")
            if !triedBootstrap {triedBootstrap=true; startDashboard()}
        }
    }
    func perform(_ action:String, group:String) async {
        guard ["terminal","playwright"].contains(group), ["start","stop","restart"].contains(action), !busy, state?.busy == false, state?.installationRoot == root else {self.actionError=L("Подключение к этой установке MCP CLVN не подтверждено.","Cannot verify the active MCP CLVN installation.");return}; busy=true; notice=nil; actionError=nil
        defer {busy=false; log((group=="terminal" ? L("Терминал: ","Terminal: "):"Playwright: ")+(actionError ?? notice ?? L("Проверка","Checking")))}
        do {
            var req=URLRequest(url:base.appendingPathComponent("api/action"))
            req.httpMethod="POST"; req.timeoutInterval=100
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.setValue("dashboard",forHTTPHeaderField:"X-MCP-Hub")
            req.setValue("http://127.0.0.1:8969",forHTTPHeaderField:"Origin")
            req.httpBody=try JSONSerialization.data(withJSONObject:["group":group,"action":action])
            let (bytes,res)=try await URLSession.shared.data(for:req)
            let output=try JSONDecoder().decode(ActionResult.self,from:bytes)
            guard (res as? HTTPURLResponse)?.statusCode==200 && output.ok==true else {
                throw NSError(domain:"MCPHub",code:1,userInfo:[NSLocalizedDescriptionKey:output.error ?? L("Действие не выполнено","Action failed")])
            }
            notice=action=="stop" ? L("Службы остановлены","Services stopped") : L("Команда выполнена","Command completed"); actionError=nil
        } catch {self.actionError=error.localizedDescription}
        await refresh()
    }
    func openFolder(_ path:String) {
        openLocalURL(URL(fileURLWithPath:root).appendingPathComponent(path),
                     title:L("Папка MCP","MCP folder"))
    }

    func openLogs() {
        // Logs belong to ~/Library/Logs/McpGo, not Runtime/logs.
        let folder=CLVNPaths.userHome.appendingPathComponent(
            "Library/Logs/McpGo", isDirectory:true)
        do {
            try FileManager.default.createDirectory(
                at:folder, withIntermediateDirectories:true)
            openLocalURL(folder,title:L("Журналы","Logs"))
        } catch {
            self.error=L("Не удалось открыть журналы: ","Could not open logs: ") + error.localizedDescription
        }
    }

    func openDocumentation() {
        // Ship a readable offline HTML manual inside the signed app bundle.
        guard let page=Bundle.main.resourceURL?
            .appendingPathComponent("Documentation/index.html"),
              FileManager.default.isReadableFile(atPath:page.path) else {
            self.error=L("Не найдена локальная документация MCP CLVN. ","Local MCP CLVN guide not found. ") +
                       L("Проверь установку приложения.","Check the app installation.")
            return
        }
        openLocalURL(CLVNLanguage.english ? page.deletingLastPathComponent().appendingPathComponent("en.html"):page,title:L("Документация","Documentation"))
    }

    private func openLocalURL(_ url:URL,title:String) {
        guard FileManager.default.fileExists(atPath:url.path) else {
            self.error=L("Не найдена папка или файл «","Missing file or folder: «") + title + "»."
            return
        }
        guard NSWorkspace.shared.open(url) else {
            self.error=L("Не удалось открыть «","Could not open «") + title +
                       L("». Проверь приложение по умолчанию для этого типа файла.","». Check the default app for this file type.")
            return
        }
        self.error=nil
    }
}



private struct Station:Identifiable {
    let id:String, title:String, icon:String, detail:String, note:String
    let ok:Bool?
    var color:Color {ok == nil ? Palette.quiet : ok == true ? Palette.online : Palette.warning}
}
private struct PatchBay:View {
    let nodes:[Station]
    @Binding var selected:String
    let live:Bool
    var body:some View {
        GeometryReader { geo in
            let w=geo.size.width, h=geo.size.height
            let points=[CGPoint(x:w*0.115,y:h*0.5),CGPoint(x:w*0.515,y:h*0.25),CGPoint(x:w*0.85,y:h*0.25),CGPoint(x:w*0.395,y:h*0.75),CGPoint(x:w*0.62,y:h*0.75),CGPoint(x:w*0.85,y:h*0.75)]
            ZStack(alignment:.topLeading){
                Canvas {ctx,size in
                    for x in stride(from:10.0,to:Double(size.width),by:19){
                        for y in stride(from:10.0,to:Double(size.height),by:19){
                            ctx.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.35,height:1.35)),with:.color(.white.opacity(0.115)))
                        }
                    }
                    for (a,b) in [(0,1),(1,2),(0,3),(3,4),(4,5)] {
                        let p=points[a], q=points[b]
                        var line=Path()
                        line.move(to:p)
                        if a==0 {
                            let mid=w*0.255, sign:CGFloat=b==1 ? -1:1
                            line.addLine(to:CGPoint(x:mid-22,y:p.y))
                            line.addQuadCurve(to:CGPoint(x:mid,y:p.y+sign*22),control:CGPoint(x:mid,y:p.y))
                            line.addLine(to:CGPoint(x:mid,y:q.y-sign*22))
                            line.addQuadCurve(to:CGPoint(x:mid+22,y:q.y),control:CGPoint(x:mid,y:q.y))
                        }
                        line.addLine(to:q)
                        let good=nodes[a].ok==true && nodes[b].ok==true
                        let color:Color=live ? (good ? Palette.online:Palette.warning):Palette.quiet
                        ctx.stroke(line,with:.color(color.opacity(0.12)),lineWidth:5)
                        ctx.stroke(line,with:.color(color.opacity(0.76)),style:StrokeStyle(lineWidth:1.4,dash:good ? []:[4,5]))
                    }
                }
                ForEach(Array(nodes.enumerated()),id:\.element.id){i,n in
                    let focus=n.id==selected
                    Button {selected=n.id} label:{
                        VStack(spacing:6){
                            ZStack {
                                Circle().fill(Color(hex:0x1C1D1D)).frame(width:60,height:60)
                                Circle().stroke(focus ? Palette.accent:Color(hex:0x555550),lineWidth:focus ? 2:1).frame(width:59,height:59)
                                if focus {Circle().stroke(Palette.accent.opacity(0.18),lineWidth:5).frame(width:66,height:66)}
                                Image(systemName:n.icon).font(.system(size:23,weight:.medium)).foregroundStyle(focus ? Palette.accent:Palette.ink)
                                Circle().fill(n.color).frame(width:11,height:11).overlay(Circle().stroke(Palette.background,lineWidth:2)).offset(x:21,y:21)
                            }
                            Text(n.title).font(.system(size:13,weight:.semibold)).foregroundStyle(focus ? Palette.accent:Palette.ink)
                            Text(n.detail).font(.system(size:11)).foregroundStyle(n.color)
                        }.frame(width:154).contentShape(Rectangle())
                    }.buttonStyle(.plain).position(x:points[i].x,y:points[i].y+20).help(n.note)
                }
            }
        }.background(Color(hex:0x141516))
    }
}
private struct TabBar:View {
    @AppStorage("clvn.language") private var language="ru"
    @Environment(\.locale) private var locale
    @Binding var section:String
    @EnvironmentObject var model:HubModel
    func tab(_ key:String,_ name:String,_ symbol:String)->some View {
        Button{section=key} label:{
            Label(name,systemImage:symbol).font(.system(size:13,weight:.medium))
                .foregroundStyle(section==key ? Palette.accent:Palette.muted)
                .padding(.horizontal,12).frame(height:52)
                .overlay(alignment:.bottom){if section==key {Rectangle().fill(Palette.accent).frame(height:2)}}
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var body:some View {
        HStack(spacing:3){
            HStack(spacing:5){Text("MCP").fontWeight(.light);Text("CLVN").fontWeight(.bold).foregroundStyle(Palette.accent)}.font(.system(size:16)).tracking(1)
            Spacer()
            if Bundle.main.bundleIdentifier == "local.mcphub.native.dev" {Text("DEV v"+(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")).foregroundStyle(Palette.warning)}
            tab("overview",L("Сеть","Network"),"point.3.connected.trianglepath.dotted")
            tab("messages",L("Агенты","Agents"),"bubble.left.and.bubble.right")
            tab("autosend",L("Расписание","Schedule"),"clock")
            tab("skills",L("Навыки","Skills"),"books.vertical")
            tab("settings",L("Туннели","Tunnels"),"lock")
            tab("guide",L("С чего начать","Get started"),"questionmark.circle")
            Spacer()
            Button(language=="ru" ? "EN":"RU"){language=language=="ru" ? "en":"ru"}
                .buttonStyle(.plain).font(.system(size:12,weight:.semibold,design:.monospaced)).foregroundStyle(Palette.accent)
                .help(language=="ru" ? "Switch to English":"Переключить на русский")
            Menu{
                Button(L("Первое подключение","Setup")){section="onboarding"}
                Button(L("Журналы","Logs")){model.openLogs()}
                Button(L("Папка MCP","MCP folder")){model.openFolder("")}
                Button(L("Руководство","User guide")){model.openDocumentation()}
            } label:{Image(systemName:"ellipsis.circle").font(.title3)}.menuStyle(.borderlessButton).frame(width:40).help(L("Настройка и инструменты","Settings and tools"))
        }.padding(.horizontal,21).background(Palette.sidebar)
    }
}

private struct FirstSteps:View {
    @Environment(\.locale) private var locale
    @Binding var section:String
    @State private var copied=""
    func block(_ title:String,_ body:String)->some View {
        VStack(alignment:.leading,spacing:6){
            Text(title).font(.system(size:16,weight:.semibold))
            Text(body).foregroundStyle(Palette.muted).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }
    }
    func example(_ title:String,_ command:String)->some View {
        HStack(spacing:16){
            Text(command).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Spacer()
            Button(copied==title ? L("Скопировано","Copied"):L("Скопировать","Copy")){let pb=NSPasteboard.general;pb.clearContents(); if pb.setString(command,forType:.string){copied=title}}
        }.padding(14).background(Palette.panel,in:RoundedRectangle(cornerRadius:8))
    }
    var body:some View {
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                Text(L("Как подключить Mac к чату","Connect this Mac to a chat")).font(.system(size:26,weight:.semibold))
                Text(L("MCP позволяет чату вызывать инструменты на компьютере. Терминал работает с файлами и командами, а Playwright открывает страницы в Chrome. Задачи ты пишешь в чате, здесь проверяешь связь.","MCP lets a chat call tools on your Mac. Terminal runs commands and works with files. Playwright controls Chrome tabs. Give instructions in chat and check the connection here.")).lineSpacing(3)
                HStack{
                    Button(L("Первое подключение","Setup")){section="onboarding"}.buttonStyle(.borderedProminent).tint(Palette.accent).foregroundStyle(Palette.background)
                    Button(L("Посмотреть карту","View network")){section="overview"}
                }
                Divider()
                block(L("1. Проверь доступ","1. Check access"),L("Нужны Mac с чипом Apple и macOS 14 или новее. В ChatGPT должны быть доступны пользовательские MCP-подключения, а в организации OpenAI Platform нужны права на Secure MCP Tunnels. Если их нет, обратись к администратору. Одна подписка не гарантирует доступ.","Use an Apple silicon Mac with macOS 14 or later. Your ChatGPT workspace must allow custom MCP connections and your OpenAI Platform organization must support Secure MCP Tunnels. A subscription alone does not grant these permissions."))
                block(L("2. Запусти мастер","2. Run Setup"),L("Нажми «Первое подключение». Проверь Mac и выбери организацию и рабочее пространство. Если туннели уже есть, используй их. Для новой настройки следуй указаниям мастера. Не вставляй ключи в чат и не публикуй их на скриншотах.","Select Setup and check your Mac, organization and workspace. Reuse existing tunnels where possible. Never paste credentials into chat or share screenshots of keys."))
                block(L("3. Выбери инструменты","3. Choose tools"),L("Для браузера установи официальное расширение в нужном профиле Chrome. В Manage clients скопируй PLAYWRIGHT_MCP_EXTENSION_TOKEN в защищённое поле шага «Google Chrome» в мастере. Не отправляй токен в чат.","Start the services in Setup. For browser control install the official extension in your Chrome profile. In Manage clients, copy PLAYWRIGHT_MCP_EXTENSION_TOKEN to the secure field in the Chrome step, not into chat."))
                CLVNLanguage.extensionLink()
                block(L("4. Подключи инструменты в ChatGPT","4. Connect in ChatGPT"),L("Открой плагины ChatGPT и добавь пользовательский сервер MCP. Выбери «Туннель», укажи нужный Tunnel ID и подтверди подключение. Для терминала и браузера создай отдельные подключения.","Open ChatGPT plugins and add a custom MCP server. Choose Tunnel, then select or paste the matching ID. Create separate connections for Terminal and Playwright. Confirm each connection and select the tool in chat."))
                block(L("5. Проверь связь из чата","5. Verify from chat"),L("Скопируй один пример и отправь его в чат. Проверь, что чат действительно вызвал инструмент. Для терминала ожидай точный ответ CLVN OK, для браузера — Example Domain.","Copy a test below into chat. Confirm an actual tool call ran. Expect CLVN OK from Terminal and Example Domain from Playwright."))
                example("t",L("Через терминал выполни только echo 'CLVN OK' и покажи результат.","Use Terminal to run only echo 'CLVN OK' and show the result."))
                example("b",L("Через Playwright открой https://example.com в новой вкладке и назови заголовок страницы.","Use Playwright to open https://example.com in a new tab and report the page title."))
                Divider()
                block(L("Как читать карту","Reading the map"),L("Верхняя ветка отвечает за команды, нижняя за браузер. Нажми на кружок, чтобы увидеть подробности справа. Зелёный означает готовность на Mac, жёлтый требует проверки, серый означает отсутствие данных. Готовность на Mac не гарантирует, что чат уже подключён.","Commands run along the upper path, browser requests along the lower one. Select a node for details. Green means locally ready, amber needs attention, gray means unknown. Local readiness does not confirm chat access."))
                block(L("Если связь пропала","Connection lost?"),L("Сначала нажми «Проверить». Выбери жёлтый узел и посмотри события справа. Если служба остановлена, внизу нажми «Управление» и «Запустить». Перезапуск прервёт задачи выбранного канала. Если нужна авторизация, открой «Туннели». Не создавай новые туннели из-за разового сбоя.","Select Check. Inspect the amber node and recent events. If stopped, choose Manage and Start. Restart interrupts active tasks on that channel. For authorization issues, check Tunnels. Do not recreate tunnels after a single timeout."))
                block(L("Что можно оставить на потом","Optional features"),L("«Агенты» передают сообщения между подключёнными чатами. «Расписание» отправляет текст в выбранный чат по таймеру. «Навыки» дают инструкции, которые можно скопировать в чат. Для первой команды эти разделы не нужны.","Agents exchange messages between connected chats. Schedule sends prompts at set times. Skills are instructions you can copy into chat. None is needed for your first command."))
                Text(L("Команды выполняются с твоими правами на Mac. Проверяй действия с файлами и сайтами перед подтверждением.","Commands run with your Mac account privileges. Review file and browser actions before approving them.")).foregroundStyle(Palette.accent)
            }.font(.system(size:14)).frame(maxWidth:730,alignment:.leading).padding(32).frame(maxWidth:.infinity)
        }
    }
}

private struct DashboardView: View {
    @AppStorage("clvn.language") private var language="ru"
    @EnvironmentObject private var model: HubModel
    @StateObject private var bus = AgentBus()
    @State private var section = CLVNPaths.shouldShowOnboarding ? "guide" : "overview"

    private var terminalOn: Bool {
        guard let t=model.state?.terminal else {return false}
        return t.oneshot.running && t.tunnel.running && model.state?.recovery?.terminal?.status == "CONNECTED"
    }
    private var browserOn: Bool {
        guard let p=model.state?.playwright else {return false}
        return p.configured && model.state?.recovery?.playwright?.status == "CONNECTED" && p.browser.running && p.backend && p.proxy.running && p.proxyReady && (p.mcpReady == true) && p.tunnel.running
    }
    private var activeCount: Int { (terminalOn ? 1 : 0) + (browserOn ? 1 : 0) }
    private func recoveryTitle(_ channel: RecoveryChannelState?) -> String? {
        guard let channel else { return nil }
        if !channel.desired { return L("выключено","off") }
        let prefix=L("Автовосстановление: ","Recovery: ")
        switch channel.status {
        case "CONNECTED": return prefix + L("локальный туннель готов","local tunnel ready")
        case "RECOVERING": return prefix + L("переподключение","reconnecting")
        case "DEGRADED": return prefix + L("проверка соединения","checking connection")
        case "AUTH_REQUIRED": return prefix + L("требуется авторизация","authorization required")
        case "NEEDS_ATTENTION": return prefix + L("требуется проверка","needs attention")
        case "UNMONITORED": return prefix + L("нужен перезапуск туннеля","tunnel restart required")
        case "OFFLINE": return prefix + L("локальная служба недоступна","local service unavailable")
        default: return prefix + L("проверка","checking")
        }
    }
    @State private var inspector=""
    var body: some View {
        VStack(spacing:0){
            TabBar(section:$section)
            Divider()
            Group {
                switch section {
                case "guide": FirstSteps(section:$section)
                case "onboarding": OnboardingView()
                case "messages": MessagingView().environmentObject(bus)
                case "settings": TunnelSettingsView().environmentObject(model)
                case "skills": SkillsView()
                case "autosend": ScheduledMessagesView()
                default: overview
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.background(Palette.background).foregroundStyle(Palette.ink).tint(Palette.accent).environment(\.locale,Locale(identifier:language))
        .sheet(isPresented:Binding(get:{!inspector.isEmpty},set:{if !$0 {inspector=""}})){
            VStack(alignment:.leading,spacing:18){
                Text(inspector).font(.title2.bold())
                let terminal = inspector != "Playwright"
                let group = terminal ? "terminal":"playwright"
                let ready = terminal ? terminalOn:browserOn
                Text(L("Остановка и перезапуск прервут активные задачи этого канала. Второй канал останется включён.","Stopping or restarting interrupts active tasks on this channel. The other channel stays connected.")).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
                HStack{
                    Button(L("Запустить","Start")){dispatch("start",group)}.disabled(ready)
                    Button(L("Остановить","Stop"),role:.destructive){dispatch("stop",group)}
                    Button(L("Перезапустить","Restart")){dispatch("restart",group)}
                }.disabled(model.busy || model.state?.busy != false)
                Divider()
                HStack{
                    Button(L("Первое подключение","Setup")){inspector="";section="onboarding"}
                    Spacer()
                    Button(L("Готово","Done")){inspector=""}.keyboardShortcut(.defaultAction)
                }
            }.padding(26).frame(width:450).background(Palette.panel)
        }
    }
    private func dispatch(_ action:String,_ group:String){
        inspector=""
        Task {await model.perform(action,group:group)}
    }

    @State private var selected="mac"
    private var nodes:[Station] {
        let t=model.state?.terminal,p=model.state?.playwright
        let a=model.state?.recovery?.terminal,b=model.state?.recovery?.playwright
        func node(_ id:String,_ name:String,_ icon:String,_ ok:Bool,_ status:String,_ note:String)->Station {
            Station(id:id,title:name,icon:icon,detail:model.state==nil ? L("Нет данных","No data"):status,note:note,ok:model.state==nil ? nil:ok)
        }
        let terminal=t?.oneshot.running==true, chrome=p?.browser.running==true && p?.backend==true
        let proxy=p?.proxy.running==true && p?.proxyReady==true && p?.mcpReady==true
        let first=t?.tunnel.running==true && a?.status=="CONNECTED"
        let second=p?.configured==true && p?.tunnel.running==true && b?.status=="CONNECTED"
        return [
            node("mac",L("Этот Mac","This Mac"),"laptopcomputer",true,L("На связи","Online"),L("Сверху команды на Mac, снизу работа с сайтами. Нажми на кружок, чтобы узнать подробности.","Commands run on the upper path, browser requests on the lower one. Select a node for details.")),
            node("term",L("Терминал","Terminal"),"terminal",terminal,terminal ? L("Запущен","Running"):L("Остановлен","Stopped"),L("Выполняет команды и фоновые задачи на Mac. Установленный MCP: v","Runs commands and background jobs on this Mac. Installed MCP: v")+(model.state?.mcpVersions?.terminal ?? L("не определена","unknown"))+"."),
            node("tt",L("Туннель терминала","Terminal tunnel"),"lock.shield",first,first ? L("Готов","Ready"):L("Не готов","Not ready"),recoveryTitle(a) ?? L("Нет данных о восстановлении","Recovery status unavailable")),
            node("web","Chrome","globe",chrome,chrome ? L("Порт 8931 открыт","Port 8931 open"):L("Недоступен","Unavailable"),L("Playwright управляет вкладками Chrome. Порт 8931. Установленный MCP: v","Playwright controls Chrome tabs. Port 8931. Installed MCP: v") + (model.state?.mcpVersions?.playwright ?? "—")),
            node("proxy",L("Прокси","Proxy"),"arrow.triangle.branch",proxy,proxy ? L("MCP отвечает","MCP responding"):L("Нет ответа","No response"),L("Передаёт запросы браузеру через порт 8940. Проверяются процесс, готовность прокси и ответ MCP.","Relays requests on port 8940. Checks the proxy process and MCP response.")),
            node("bt",L("Туннель браузера","Browser tunnel"),"lock.shield",second,second ? L("Готов","Ready"):p?.configured==false ? L("Не настроен","Not configured"):L("Не готов","Not ready"),recoveryTitle(b) ?? L("Нет данных о восстановлении","Recovery status unavailable"))
        ]
    }
    private func channel(_ title:String,_ ready:Bool,_ terminal:Bool)->some View {
            HStack{
                Text(title).font(.system(size:14,weight:.semibold))
                Spacer()
                Text(model.state==nil ? L("Нет данных","No data"):ready ? L("Готов","Ready"):L("Не готов","Not ready")).font(.system(size:12)).foregroundStyle(model.state==nil ? Palette.quiet:ready ? Palette.online:Palette.warning)
                Button(L("Управление","Manage")){inspector=title}.controlSize(.regular).padding(.leading,8)
            }
    }
    var overview:some View {
        let list=nodes
        let item=list.first{$0.id==selected} ?? list[0]
        return VStack(spacing:0){
            HStack(spacing:0){
                VStack(alignment:.leading,spacing:0){
                    HStack{
                        Text(L("Карта подключений","Connection map")).font(.system(size:21,weight:.semibold))
                        Spacer()
                        if model.busy {ProgressView().controlSize(.small)}
                        Button{Task{await model.refresh()}}label:{Label(L("Проверить","Check"),systemImage:"arrow.triangle.2.circlepath")}.disabled(model.busy)
                    }.padding(.horizontal,24).padding(.vertical,17)
                    PatchBay(nodes:list,selected:$selected,live:model.state != nil).frame(minHeight:308)
                    HStack(spacing:26){
                        channel(L("Терминал","Terminal"),terminalOn,true)
                        Divider().frame(height:26)
                        channel("Playwright",browserOn,false)
                    }.padding(.horizontal,24).padding(.vertical,15)
                }
                Divider()
                VStack(alignment:.leading,spacing:15){
                    Label(item.title,systemImage:item.icon).font(.system(size:18,weight:.semibold))
                    Text(item.detail).foregroundStyle(item.color).font(.system(size:13,weight:.medium))
                    Text(model.error ?? item.note).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
                    if selected=="web" || selected=="proxy" {CLVNLanguage.extensionLink()}
                    if selected != "mac" {
                        Button(["tt","term"].contains(selected) ? L("Управление терминалом","Manage Terminal"):L("Управление Playwright","Manage Playwright")){inspector=["tt","term"].contains(selected) ? L("Терминал","Terminal"):"Playwright"}
                    }
                    Divider()
                    Text(L("События сеанса","Session events")).font(.system(size:14,weight:.semibold))
                    ScrollView{
                        VStack(alignment:.leading,spacing:12){
                            ForEach(model.events){ event in
                                VStack(alignment:.leading,spacing:3){
                                    Text(event.date.formatted(date:.omitted,time:.standard)).monospacedDigit().foregroundStyle(Palette.quiet).font(.caption)
                                    Text(event.text).font(.system(size:12.5)).fixedSize(horizontal:false,vertical:true)
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }
                        }
                    }
                    Divider()
                    Button{section="onboarding"}label:{Label(L("Первое подключение","Setup"),systemImage:"wand.and.stars")}.buttonStyle(.plain)
                    Button{model.openLogs()}label:{Label(L("Открыть журналы","Open logs"),systemImage:"doc.text")}.buttonStyle(.plain)
                }.padding(21).frame(width:268).frame(maxHeight:.infinity).background(Palette.inner)
            }
            Divider()
            HStack{
                Circle().fill(model.state==nil ? Palette.quiet:activeCount==2 ? Palette.online:Palette.warning).frame(width:7,height:7)
                Text(model.state==nil ? L("Нет данных","No data"):L("Локально готовы: \(activeCount) из 2","Locally ready: \(activeCount) of 2"))
                Spacer()
                if let e=model.actionError{Text(e).foregroundStyle(Palette.red).lineLimit(2).help(e)}
                else if model.busy {Text(L("Выполняю команду…","Running command…"))}
                else if let date=model.updated {Text(L("Проверка каждые 4 с    ·    ","Checks every 4 s    ·    ")+date.formatted(date:.omitted,time:.standard)).monospacedDigit()}
            }.padding(.horizontal,20).frame(minHeight:32).font(.system(size:11.5)).foregroundStyle(Palette.muted)
        }
    }
}

@main struct CLVNApp:App {
    @StateObject private var model=HubModel()
    var body:some Scene {
        Window("MCP CLVN",id:"clvn"){
            DashboardView().environmentObject(model).preferredColorScheme(.dark)
                .frame(minWidth:1050,minHeight:690)
                .onAppear{NSApp.appearance=NSAppearance(named:.darkAqua)}
        }.defaultSize(width:1170,height:735).windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(after:.appInfo){Button(L("Обновить состояние","Refresh status")){Task{await model.refresh()}}.keyboardShortcut("r",modifiers:[.command])} }
    }
}
