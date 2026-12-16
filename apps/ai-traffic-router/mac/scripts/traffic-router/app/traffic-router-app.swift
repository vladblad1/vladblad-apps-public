// AI Traffic Router — окно защиты «нейросети только через Happ» (Влад, 07.10.2026).
// Показывает Happ, службы, выключатели, нейросети, профиль браузеров, правила Happ
// и журнал. Данные и действия — state.py (лежит в Resources программы). Собирает build.sh.
// Щит в строке меню у часов (Влад, 07.10.2026): зелёный — всё хорошо, оранжевый —
// выключатель выключен или Happ лежит, красный — служба не работает. Программа живёт
// в строке меню и после закрытия окна; при входе в систему её запускает
// com.lifeos.traffic-router.menubar с ключом --background (без окна).

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Данные

struct Payload: Decodable {
    let generated: String
    let level: String
    let summary: String
    let happ: Happ
    let service: Service
    let switches: [Switch]
    let apps: [AppRow]
    let build_approval: BuildApproval?
    let browser: BrowserState
    let routes: Routes
    let journal: [LogLine]
}

struct Happ: Decodable {
    let up: Bool
    let iface: String
    let address: String
    let proxy: Bool
    let proxy_note: String?   // почему связь через Happ не проходит (state.py с 12.11.2026)
    let auth: HappAuth?       // пароль Happ для программ (state.py с 12.11.2026)
    let profile: String
    let rest: String
}

struct HappAuth: Decodable {
    let ok: Bool
    let text: String
    let count: Int
}

struct Service: Decodable {
    let installed: Bool
    let old_installed: Bool
    let running: Bool
    let age: Int?
    let gate: String
    let pf_enabled: Bool
    let rule: String
    let ifaces: [String]
    let guard_running: Bool
}

struct Switch: Decodable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let on: Bool
    let admin: Bool
    let available: Bool
}

struct Protection: Decodable, Identifiable {
    let id: String
    let title: String
    let on: Bool
}

struct AppRow: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let installed: Bool
    let running: Bool
    let direct: Bool
    let protections: [Protection]
}

struct BuildApproval: Decodable, Equatable {
    let version: String?
    let fingerprint: String?
    let approvalToken: String?
    let state: String
    let detail: String

    var canApprove: Bool {
        state == "pending" && !(version ?? "").isEmpty && !(fingerprint ?? "").isEmpty && !(approvalToken ?? "").isEmpty
    }

    var canImport: Bool {
        ["pending", "approved", "empty"].contains(state)
    }
}

struct BrowserRow: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let profile: Bool
    let installed: Bool
    var note: String? = nil
}

struct BrowserState: Decodable {
    let browsers: [BrowserRow]
    let domains: [String]
}

struct Tag: Decodable, Identifiable {
    var id: String { tag }
    let tag: String
    let text: String
}

struct RouteGroup: Decodable, Identifiable {
    let id: String
    let title: String
    let items: [Tag]
}

struct Routes: Decodable {
    let profile: String
    let found: Bool
    let rest: String?
    let updated: String?
    let groups: [RouteGroup]
}

struct LogLine: Decodable, Identifiable {
    var id: String { time + who + text }
    let time: String
    let who: String
    let text: String
}

struct TestRow: Decodable, Identifiable {
    var id: String { title }
    let title: String
    let expect: String
    let passed: Bool
    let good: Bool
}

struct ActionResult: Decodable {
    let ok: Bool
    let message: String
    let rows: [TestRow]?
}

struct Banner: Equatable {
    let text: String
    let ok: Bool
}

// MARK: - Модель

@MainActor
final class Model: ObservableObject {
    @Published var data: Payload?
    @Published var loadError: String?
    @Published var busy: Set<String> = []
    @Published var banner: Banner?
    // Состояние окна живёт здесь, а не в @State: в CommandLineTools нет модуля макросов SwiftUI.
    @Published var confirmOff: Switch?
    @Published var testRows: [TestRow] = []
    @Published var testAt = ""
    @Published var showDomains = false
    @Published var showJournal = false
    @Published var windowOpen = false

    private let backend = Bundle.main.path(forResource: "state", ofType: "py") ?? ""
    private var refreshing = false
    private var lastRefresh = Date.distantPast

    // Опрос сам по себе: при открытом окне раз в 5 с, без окна — раз в 30 с
    // (state.py list идёт ~4 с: проверяет связь через Happ).
    init() {
        Task { [weak self] in
            while let self {
                if Date().timeIntervalSince(self.lastRefresh) >= (self.windowOpen ? 5 : 30) {
                    await self.refresh()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func refresh() async {
        if refreshing { return }
        refreshing = true
        lastRefresh = Date()
        defer { refreshing = false }
        let (out, err) = await Self.run([backend, "list"])
        do {
            data = try JSONDecoder().decode(Payload.self, from: out)
            loadError = nil
        } catch {
            loadError = "Не удалось прочитать состояние: " + (err.isEmpty ? "\(error)" : err)
        }
    }

    func toggle(_ s: Switch, to on: Bool) {
        if on { Task { await apply(s, on: true) } } else { confirmOff = s }
    }

    func approveBuild(_ displayed: BuildApproval) async {
        guard loadError == nil, data?.build_approval == displayed, displayed.canApprove,
              let token = displayed.approvalToken else { return }
        await buildAction("approve-build", value: token)
    }

    func importBuild() async {
        guard loadError == nil, data?.build_approval?.canImport == true,
              !busy.contains("build-action") else { return }
        let panel = NSOpenPanel()
        panel.title = "Выбери установочный образ Antigravity"
        panel.prompt = "Принять обновление"
        panel.allowedContentTypes = [UTType(filenameExtension: "dmg") ?? .diskImage]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL else { return }
        await buildAction("stage-build", value: url.path)
    }

    private func buildAction(_ command: String, value: String) async {
        guard busy.insert("build-action").inserted else { return }
        defer { busy.remove("build-action") }
        let (out, err) = await Self.run([backend, command, value])
        if let result = try? JSONDecoder().decode(ActionResult.self, from: out) {
            show(result.message, ok: result.ok)
        } else {
            show(err.isEmpty ? "Не удалось проверить разрешение этой сборки." : err, ok: false)
        }
        // Результат опроса, начатого до нажатия, может ещё содержать старое состояние.
        while refreshing {
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
        }
        await refresh()
    }

    func apply(_ s: Switch, on: Bool) async {
        busy.insert(s.id)
        let args = s.id == "guard" ? [backend, "guard", on ? "on" : "off"]
                                   : [backend, "set", s.id, on ? "on" : "off"]
        let (out, err) = await Self.run(args)
        if let r = try? JSONDecoder().decode(ActionResult.self, from: out) {
            show(r.message, ok: r.ok)
        } else {
            show(err.isEmpty ? "Команда не ответила" : err, ok: false)
        }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        busy.remove(s.id)
        await refresh()
    }

    func test() async {
        busy.insert("test")
        let (out, err) = await Self.run([backend, "test"])
        busy.remove("test")
        if let r = try? JSONDecoder().decode(ActionResult.self, from: out) {
            testRows = r.rows ?? []
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            testAt = f.string(from: Date())
            show(r.message, ok: r.ok)
        } else {
            show(err.isEmpty ? "Проверка не ответила" : err, ok: false)
        }
    }

    func show(_ text: String, ok: Bool) {
        let b = Banner(text: text, ok: ok)
        banner = b
        Task {
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            if banner == b { banner = nil }
        }
    }

    nonisolated static func run(_ args: [String]) async -> (Data, String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PYTHONIOENCODING"] = "utf-8"
                env["PYTHONUTF8"] = "1"
                env["LANG"] = "en_US.UTF-8"
                p.environment = env
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    cont.resume(returning: (Data(), "\(error)"))
                    return
                }
                let d = out.fileHandleForReading.readDataToEndOfFile()
                let e = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let es = String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: (d, es))
            }
        }
    }
}

// MARK: - Мелкие части

struct Dot: View {
    let on: Bool
    var warn = false
    var body: some View {
        Circle().fill(on ? Color.green : (warn ? Color.orange : Color.red)).frame(width: 9, height: 9)
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}

struct Flow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > w, x > 0 { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing
            line = max(line, s.height)
        }
        return CGSize(width: w, height: y + line)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}

// MARK: - Окно

struct ContentView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        Form {
            if let d = model.data { header(d) }
            RouterUpdateSection()
            if let d = model.data {
                    happSection(d)
                    switchSection(d)
                    appsSection(d)
                    browserSection(d)
                    routesSection(d)
                    testSection()
                    journalSection(d)
            } else if let e = model.loadError {
                ContentUnavailableView("Нет данных", systemImage: "exclamationmark.triangle", description: Text(e))
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 640, minHeight: 560)
        .navigationTitle("AI Traffic Router")
        .navigationSubtitle(model.data.map { "обновлено в \($0.generated)" } ?? "")
        .toolbar {
            ToolbarItem {
                Button { Task { await model.refresh() } } label: {
                    Label("Обновить данные", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r")
                .help("Обновить данные о защите (⌘R). Данные обновляются каждые 5 секунд.")
            }
        }
        .alert(model.confirmOff.map { "Выключить «\($0.title)»?" } ?? "",
               isPresented: Binding(get: { model.confirmOff != nil }, set: { if !$0 { model.confirmOff = nil } }),
               presenting: model.confirmOff) { s in
            Button("Выключить", role: .destructive) { Task { await model.apply(s, on: false) } }
            Button("Отмена", role: .cancel) {}
        } message: { s in
            Text(s.detail + (s.admin ? "\n\nМак спросит пароль." : ""))
        }
        .overlay(alignment: .bottom) {
            if let b = model.banner {
                Label(b.text, systemImage: b.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(b.ok ? Color.primary : Color.red)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.banner)
    }

    func levelColor(_ l: String) -> Color {
        l == "ok" ? .green : (l == "warn" ? .orange : .red)
    }

    @ViewBuilder func header(_ d: Payload) -> some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: d.level == "ok" ? "checkmark.shield.fill"
                      : (d.level == "warn" ? "exclamationmark.shield.fill" : "xmark.shield.fill"))
                    .font(.system(size: 34))
                    .foregroundStyle(levelColor(d.level))
                VStack(alignment: .leading, spacing: 3) {
                    Text(d.summary).font(.title3.weight(.semibold))
                    if d.service.old_installed || !d.service.installed {
                        Text("Установка: двойной щелчок по install.command в папке scripts/traffic-router, затем пароль от Мака.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder func happSection(_ d: Payload) -> some View {
        Section("Happ") {
            LabeledContent("Туннель") {
                HStack(spacing: 6) {
                    Dot(on: d.happ.up)
                    Text(d.happ.up ? "подключён" : "не подключён")
                }
            }
            LabeledContent("Интернет идёт через", value: d.happ.iface.isEmpty ? "нет сети"
                           : "\(d.happ.iface) (\(d.happ.address))" + (d.happ.up ? "" : " — мимо VPN"))
            LabeledContent("Проверка связи через Happ") {
                HStack(spacing: 6) {
                    Dot(on: d.happ.proxy)
                    Text(d.happ.proxy ? "Anthropic отвечает" : "не проходит: " + (d.happ.proxy_note ?? "причина неизвестна"))
                }
            }
            if let a = d.happ.auth {
                LabeledContent("Пароль Happ для программ") {
                    HStack(spacing: 6) {
                        Dot(on: a.ok)
                        Text(a.text + (a.count > 0 ? " (возвращал раз: \(a.count))" : ""))
                    }
                }
            }
            if !d.happ.profile.isEmpty {
                LabeledContent("Профиль маршрутов", value: "\(d.happ.profile) · \(d.happ.rest)")
            }
        }
    }

    @ViewBuilder func switchSection(_ d: Payload) -> some View {
        Section {
            ForEach(d.switches) { s in
                Toggle(isOn: Binding(get: { s.on }, set: { model.toggle(s, to: $0) })) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(s.title).font(.body.weight(.medium))
                            if s.admin {
                                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                    .help("Нужен пароль от Мака")
                            }
                            if model.busy.contains(s.id) { ProgressView().controlSize(.small) }
                        }
                        Text(s.detail).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!s.available || model.busy.contains(s.id))
            }
        } header: {
            Text("Выключатели")
        } footer: {
            if d.service.installed {
                Text(d.service.running
                     ? "Служба работает; правило файрвола накрывает карты: \(d.service.ifaces.joined(separator: ", "))."
                     : "Служба не отвечает" + (d.service.age.map { " \($0) с" } ?? "") + ".")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func appsSection(_ d: Payload) -> some View {
        Section("Нейросети") {
            ForEach(d.apps) { a in
                HStack(spacing: 8) {
                    Text(a.name).foregroundStyle(a.installed ? .primary : .secondary)
                    if a.running { Chip(text: "открыта", color: .blue) }
                    if !a.installed { Chip(text: "не установлена", color: .gray) }
                    Spacer()
                    if a.direct {
                        Chip(text: "напрямую, мимо VPN — твоё решение", color: .gray)
                    } else {
                        ForEach(a.protections) { p in
                            Chip(text: p.title, color: p.on ? .green : .orange)
                        }
                    }
                }
                if a.name == "Antigravity", let approval = d.build_approval {
                    buildApprovalRow(approval)
                }
            }
        }
    }

    @ViewBuilder func buildApprovalRow(_ approval: BuildApproval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let version = approval.version, !version.isEmpty {
                Text("Antigravity " + version).font(.body.weight(.medium))
            }
            if let fingerprint = approval.fingerprint, !fingerprint.isEmpty {
                Text("Отпечаток сборки " + fingerprint.prefix(12))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .help(fingerprint)
            }
            if model.loadError != nil {
                Text("Не удалось обновить состояние защиты этой сборки.").foregroundStyle(.orange)
            } else {
                Text(approval.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Для обновления импортируй готовый образ .dmg. Изменения внеси до импорта. После импорта содержимое защищено от изменений. Кнопка разрешает запуск этой копии в «Программах».")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Импортировать .dmg…") {
                    Task { await model.importBuild() }
                }
                .disabled(!approval.canImport)
                Link("Скачать у Google", destination: URL(string: "https://antigravity.google/download")!)
            }
            .disabled(model.loadError != nil || model.busy.contains("build-action"))
            HStack {
                if approval.state != "approved" {
                    Button("Я применил патч · Разрешить эту сборку") {
                        Task { await model.approveBuild(approval) }
                    }
                    .disabled(!approval.canApprove)
                }
                if model.busy.contains("build-action") { ProgressView().controlSize(.small) }
            }
            .disabled(model.loadError != nil || model.busy.contains("build-action"))
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder func browserSection(_ d: Payload) -> some View {
        Section {
            ForEach(d.browser.browsers) { b in
                HStack(spacing: 8) {
                    Dot(on: b.profile, warn: !b.installed || !(b.note ?? "").isEmpty)
                    Text(b.name)
                    Spacer()
                    Text(b.profile ? "сайты нейросетей — только через Happ" : ((b.note ?? "").isEmpty ? "профиль не установлен" : b.note!))
                        .foregroundStyle(.secondary)
                }
            }
            DisclosureGroup("Сайты из профиля: \(d.browser.domains.count)", isExpanded: $model.showDomains) {
                Flow { ForEach(d.browser.domains, id: \.self) { Chip(text: $0, color: .indigo) } }
                    .padding(.vertical, 4)
            }
            Button("Открыть «Профили» в Системных настройках") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")!)
            }
        } header: {
            Text("Браузеры")
        } footer: {
            Text("Happ выключен — эти сайты в браузерах не открываются, остальные работают как обычно.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder func routesSection(_ d: Payload) -> some View {
        Section {
            if !d.routes.found {
                Text("Профиль маршрутов Happ не найден.").foregroundStyle(.secondary)
            }
            ForEach(d.routes.groups) { g in
                VStack(alignment: .leading, spacing: 6) {
                    Text(g.title).font(.body.weight(.medium))
                    Flow {
                        ForEach(g.items) { t in
                            Chip(text: t.text, color: g.id == "proxy" ? .blue : (g.id == "block" ? .red : .gray))
                                .help(t.tag)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            if let rest = d.routes.rest {
                Text(rest).font(.body.weight(.medium))
            }
        } header: {
            Text("Правила Happ" + (d.routes.profile.isEmpty ? "" : " · профиль \(d.routes.profile)"))
        } footer: {
            if let u = d.routes.updated, !u.isEmpty {
                Text("Списки сайтов обновлены \(u). Меняются в самом Happ.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func testSection() -> some View {
        Section {
            HStack {
                Button {
                    Task { await model.test() }
                } label: {
                    Label("Проверить обход", systemImage: "checklist")
                }
                .disabled(model.busy.contains("test"))
                if model.busy.contains("test") { ProgressView().controlSize(.small) }
                Spacer()
                if !model.testAt.isEmpty { Text("проверено в \(model.testAt)").foregroundStyle(.secondary) }
            }
            ForEach(model.testRows) { r in
                HStack(spacing: 8) {
                    Image(systemName: r.good ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(r.good ? .green : .red)
                    Text(r.title)
                    Spacer()
                    Text((r.passed ? "прошёл" : "не прошёл") + " · должен \(r.expect)").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Проверка")
        } footer: {
            Text("Шлёт запросы к Anthropic и ElevenLabs через каждую сетевую карту мимо Happ — они не должны пройти — и через Happ — они должны пройти.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder func journalSection(_ d: Payload) -> some View {
        Section("Журнал") {
            if d.journal.isEmpty {
                Text("Пока пусто.").foregroundStyle(.secondary)
            } else {
                // свёрнуто: события видны по щелчку, а не всплывают уведомлениями (слово Влада 12.11.2026)
                DisclosureGroup("Последние события: \(min(d.journal.count, 40)), последнее в \(String(d.journal[0].time.dropFirst(11).prefix(5)))",
                                isExpanded: $model.showJournal) {
                    ForEach(d.journal.prefix(40)) { l in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(String(l.time.dropFirst(5))).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            Chip(text: l.who, color: l.who == "служба" ? .purple : .teal)
                            Text(l.text).font(.callout).textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Программа

// MARK: - Строка меню

enum Opener {
    @MainActor static var open: (() -> Void)?
}

struct StatusLabel: View {
    let updateAvailable: Bool
    let level: String?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: updateAvailable ? Self.marked(Self.icon(level)) : Self.icon(level))
            .accessibilityLabel(updateAvailable ? "AI Traffic Router. Доступно обновление" : "AI Traffic Router")
            .onAppear { Opener.open = { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) } }
    }

    // Цветной щит: обычная картинка строки меню одноцветная, поэтому isTemplate = false.
    static func icon(_ level: String?) -> NSImage {
        let name: String, color: NSColor
        switch level {
        case "ok": (name, color) = ("checkmark.shield.fill", .systemGreen)
        case "warn": (name, color) = ("exclamationmark.shield.fill", .systemOrange)
        case "bad": (name, color) = ("xmark.shield.fill", .systemRed)
        default: (name, color) = ("shield", .secondaryLabelColor)
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "AI Traffic Router")?
            .withSymbolConfiguration(cfg) ?? NSImage()
        img.isTemplate = false
        return img
    }
}

struct StatusMenu: View {
    @EnvironmentObject var updates: RouterUpdates
    @EnvironmentObject var model: Model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let d = model.data {
            Text(d.summary)
            Text("обновлено в \(d.generated)")
        } else {
            Text(model.loadError ?? "Читаю состояние…")
        }
        Divider()
        Button("Открыть AI Traffic Router") { show() }
        if let release = updates.offer {
            Button("Доступна версия \(release.version)") { show() }
        }
        Button("Проверить обновления") {
            show()
            Task { await updates.perform(.check) }
        }
        .disabled(updates.action != nil)
        Button("Проверить обход") {
            show()
            Task { await model.test() }
        }
        .disabled(model.busy.contains("test"))
        Divider()
        Button("Убрать значок до следующего входа") { NSApp.terminate(nil) }
    }

    func show() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Программа

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Окно закрыли — щит остаётся в строке меню.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Двойной щелчок по программе, когда она уже живёт в строке меню, — открыть окно.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let open = Opener.open { open(); return false }
        return true
    }
}

@main
struct TrafficRouterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    @StateObject private var updates = RouterUpdates()
    private static let background = CommandLine.arguments.contains("--background")

    // Новый значок macOS ставит левее всех — за стрелку Hidden Bar, где его не видно.
    // Первый раз ставим щит у «РУ» (260 точек от правого края); перетащит Влад — запомнится его место.
    init() {
        let key = "NSStatusItem Preferred Position Item-0"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(260, forKey: key) }
    }

    var body: some Scene {
        Window("AI Traffic Router", id: "main") {
            ContentView()
                .environmentObject(updates)
                .environmentObject(model)
                // Значок в Dock — только пока открыто окно (в Info.plist LSUIElement).
                .onAppear {
                    model.windowOpen = true
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await model.refresh() }
                }
                .onDisappear {
                    model.windowOpen = false
                    NSApp.setActivationPolicy(.accessory)
                }
        }
        .defaultSize(width: 760, height: 900)
        .defaultLaunchBehavior(Self.background ? .suppressed : .presented)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra {
            StatusMenu().environmentObject(model).environmentObject(updates)
        } label: {
            StatusLabel(updateAvailable: updates.offer != nil, level: model.data?.level)
        }
    }
}

// MARK: - Обновления AI Traffic Router

// Проверка на GitHub, срок напоминания и запуск установки остаются в update.py.
// Короткий ответ без описания выпуска допустим при ошибке и при отсутствии обновлений.
struct RouterUpdate: Decodable {
    let token: String?
    let current: String?
    let available: Bool?
    let version: String?
    let changes: String?
    let fixes: String?
    let admin: Bool?
    let interruption: Bool?
    let deferred: Bool?
    let message: String?
    let ok: Bool?
}

struct RouterRelease: Equatable {
    let version: String
    let token: String
    let changes: String
    let fixes: String
    let admin: Bool
    let interruption: Bool

    init?(_ result: RouterUpdate) {
        guard result.available == true, result.deferred == false,
              let version = result.version, !version.isEmpty,
              let token = result.token, token.count == 64,
              let changes = result.changes, let fixes = result.fixes,
              let admin = result.admin, let interruption = result.interruption else { return nil }
        self.version = version
        self.token = token
        self.changes = changes
        self.fixes = fixes
        self.admin = admin
        self.interruption = interruption
    }
}

@MainActor
final class RouterUpdates: ObservableObject {
    enum Action: String {
        case status, check, later, install

        var progress: String {
            switch self {
            case .status, .check: return "Проверяю обновления…"
            case .later: return "Откладываю напоминание…"
            case .install: return "Готовлю обновление…"
            }
        }
    }

    @Published private(set) var current = ""
    @Published private(set) var offer: RouterRelease?
    @Published private(set) var message = ""
    @Published private(set) var failed = false
    @Published private(set) var action: Action?

    init() {
        // При входе окно может оставаться закрытым. Срок суточной проверки знает update.py.
        Task { [weak self] in
            while self != nil {
                await self?.perform(.status)
                do { try await Task.sleep(nanoseconds: 900_000_000_000) } catch { return }
            }
        }
    }

    func perform(_ request: Action, displayed: RouterRelease? = nil) async {
        guard action == nil else { return }
        let script = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ai-traffic-router/update.py")
        var args = ["-I", script.path, request.rawValue]
        if request == .later || request == .install {
            // Нельзя подтвердить другую версию, даже если список обновился в момент нажатия.
            guard let displayed, displayed == offer else { return }
            args.append(displayed.version)
            if request == .install { args.append(displayed.token) }
        }
        action = request
        defer { action = nil }
        let (data, _) = await Model.run(args)
        guard let result = try? JSONDecoder().decode(RouterUpdate.self, from: data),
              result.ok != nil || result.available != nil else {
            fail("Программа обновления не ответила. Нажми «Проверить обновления» ещё раз.")
            return
        }
        if let number = result.current, !number.isEmpty { current = number }
        let note = result.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard result.ok != false else {
            fail(note.isEmpty ? "Команда не выполнена. Проверь обновления ещё раз." : note)
            return
        }
        failed = false
        offer = nil
        switch request {
        case .later:
            message = note.isEmpty ? "Напомню об обновлении через сутки." : note
        case .install:
            message = note.isEmpty ? "Продолжи установку в Терминале. После обновления программа перезапустится." : note
        case .status, .check:
            if result.deferred == true {
                message = "Напоминание об обновлении отложено."
            } else if result.available == false {
                message = note.isEmpty ? "Новых версий не найдено." : note
            } else if !current.isEmpty, let release = RouterRelease(result) {
                offer = release
                message = note
            } else {
                fail("Не удалось прочитать сведения о версии. Проверь обновления ещё раз.")
            }
        }
    }

    private func fail(_ detail: String) {
        offer = nil
        failed = true
        message = detail
    }
}

struct RouterUpdateSection: View {
    @EnvironmentObject private var updates: RouterUpdates

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let release = updates.offer {
                        Label("Доступна версия \(release.version)", systemImage: "arrow.down.circle.fill")
                            .font(.headline).foregroundStyle(.tint)
                    }
                    if !updates.current.isEmpty { Text("Установлена версия \(updates.current)") }
                    if let action = updates.action {
                        Text(action.progress).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if updates.action != nil { ProgressView().controlSize(.small) }
                Button("Проверить обновления") { Task { await updates.perform(.check) } }
                    .help("Программа проверяет обновления на GitHub раз в сутки. Нажми, чтобы проверить сейчас.")
            }
            if updates.action == nil, !updates.message.isEmpty {
                Text(verbatim: updates.message)
                    .foregroundStyle(updates.failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let release = updates.offer {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Что нового").bold()
                    Text(verbatim: release.changes.isEmpty ? "Новые функции не указаны." : release.changes)
                    Text("Что исправили").bold().padding(.top, 2)
                    Text(verbatim: release.fixes.isEmpty ? "Исправления не указаны." : release.fixes)
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Откроется Терминал. После установки AI Traffic Router перезапустится.")
                    Text(release.admin ? "Понадобится пароль администратора Мака." : "Пароль администратора не нужен.")
                    Text(release.interruption ? "Во время обновления связь с интернетом может прерваться."
                                              : "Связь с интернетом сохранится.")
                    HStack {
                        Button("Обновить") { Task { await updates.perform(.install, displayed: release) } }
                            .buttonStyle(.borderedProminent)
                        Button("Напомнить позже") { Task { await updates.perform(.later, displayed: release) } }
                            .buttonStyle(.bordered)
                            .help("Напомнить об этой версии через сутки")
                    }
                    .padding(.top, 4)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Обновления AI Traffic Router")
        }
        .disabled(updates.action != nil)
    }
}

extension StatusLabel {
    // MenuBarExtra получает готовую картинку. Цвет щита по-прежнему показывает состояние защиты.
    static func marked(_ shield: NSImage) -> NSImage {
        let size = NSSize(width: shield.size.width + 3, height: max(18, shield.size.height))
        let image = NSImage(size: size, flipped: false) { rect in
            let origin = NSPoint(x: 0, y: (rect.height - shield.size.height) / 2)
            shield.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            let dot = NSRect(x: rect.maxX - 8, y: rect.maxY - 8, width: 8, height: 8)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: dot).fill()
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
