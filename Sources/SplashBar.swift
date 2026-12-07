// SplashBar — 菜单栏控制本地 Splash 推理引擎
import SwiftUI
import AppKit
import ServiceManagement
import IOKit.pwr_mgt

// 推理配方目录 (splash.conf / logs / 启动脚本所在处)；可用环境变量 SPLASH_ROOT 覆盖
let ROOT = ProcessInfo.processInfo.environment["SPLASH_ROOT"] ?? (NSHomeDirectory() + "/models/qwen4-mac-recipes")
let CONF_PATH = ROOT + "/splash.conf"
let RUNNING_CONF_PATH = ROOT + "/logs/running.conf"
let LOG_PATH = ROOT + "/logs/splash.log"
let UPGRADE_LOG_PATH = ROOT + "/logs/upgrade.log"
let LABEL = "com.ray.qwen4-splash"
let PLIST_PATH = NSHomeDirectory() + "/Library/LaunchAgents/com.ray.qwen4-splash.plist"
let MODEL_ID = "local/Qwen4-35B-A3B-Hybrid-MLX"
let BREW = "/opt/homebrew/bin/brew"
let SPLASH_BIN = "/opt/homebrew/bin/splash"
let ENGRAM_RESIDENT_MAX_CONTEXT = 57_329

// MARK: - 配置

struct SplashConfig: Equatable {
    var engine = "official"
    var model = "gguf-uncensored"
    var context = "128K"
    var kv = "int8"
    var engram = false
    var concurrent = 1
    var memory = "auto"
    var port = 8000
    var gguf = NSHomeDirectory() + "/models/qwen4-gguf/Qwen4-35B-A3B-Uncensored-Q4_K_M.gguf"
    var mmproj = NSHomeDirectory() + "/models/qwen4-gguf/mmproj-Qwen4-35B-A3B-Uncensored-BF16.gguf"

    static func load(_ path: String) -> SplashConfig? {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var c = SplashConfig()
        for raw in s.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let v = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            switch parts[0] {
            case "ENGINE": c.engine = v
            case "MODEL": c.model = v
            case "CONTEXT": c.context = v
            case "KV_FORMAT": c.kv = v
            case "ENGRAM_RESIDENT": c.engram = (v == "1")
            case "CONCURRENT": c.concurrent = Int(v) ?? 1
            case "MEMORY": c.memory = v
            case "PORT": c.port = Int(v) ?? 8000
            case "GGUF": c.gguf = v
            case "MMPROJ": c.mmproj = v
            default: break
            }
        }
        return c
    }

    var fileText: String {
        """
        # Splash 启动参数（SplashBar 会改写本文件，也可手动编辑）
        ENGINE=\(engine)
        MODEL=\(model)
        CONTEXT=\(context)
        KV_FORMAT=\(kv)
        ENGRAM_RESIDENT=\(engram ? 1 : 0)
        CONCURRENT=\(concurrent)
        MEMORY=\(memory)
        PORT=\(port)
        GGUF=\(gguf)
        MMPROJ=\(mmproj)

        """
    }

    func sameRuntime(_ o: SplashConfig) -> Bool {
        engine == o.engine && model == o.model && context == o.context && kv == o.kv &&
        engram == o.engram && concurrent == o.concurrent && memory == o.memory && port == o.port
    }

    var engineName: String { engine == "recipe" ? "文章版" : "官方版" }
    var modelName: String {
        switch model {
        case "gguf-uncensored": return "无审查 GGUF"
        case "standard": return "MLX 原版"
        default: return "MLX 无审查"
        }
    }

    mutating func normalize() {
        if engine == "recipe" && model == "gguf-uncensored" { model = "openuncensored" }
        if engine == "official" && kv == "nvfp4" { kv = "int8" }
    }

    var contextTokens: Int {
        let t = context.uppercased()
        if t.hasSuffix("K"), let n = Int(t.dropLast()) { return n * 1024 }
        if t.hasSuffix("M"), let n = Int(t.dropLast()) { return n * 1024 * 1024 }
        return Int(t) ?? 0
    }
}

// MARK: - 工具

@discardableResult
func sh(_ path: String, _ args: [String], env: [String: String]? = nil, logTo: String? = nil) -> (code: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    if let env {
        var e = ProcessInfo.processInfo.environment
        for (k, v) in env { e[k] = v }
        p.environment = e
    }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let out = String(data: data, encoding: .utf8) ?? ""
    if let logTo, let fh = FileHandle(forWritingAtPath: logTo) ?? {
        FileManager.default.createFile(atPath: logTo, contents: nil); return FileHandle(forWritingAtPath: logTo)
    }() {
        fh.seekToEndOfFile()
        fh.write(("$ " + ([path] + args).joined(separator: " ") + "\n" + out + "\n").data(using: .utf8)!)
        try? fh.close()
    }
    return (p.terminationStatus, out)
}

let domain = "gui/\(getuid())"
let brewEnv = ["PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOMEBREW_NO_ENV_HINTS": "1"]

func launchdInfo() -> (loaded: Bool, pid: Int?) {
    let r = sh("/bin/launchctl", ["print", "\(domain)/\(LABEL)"])
    guard r.code == 0 else { return (false, nil) }
    for line in r.out.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("pid = "), let n = Int(t.dropFirst(6)) { return (true, n) }
    }
    return (true, nil)
}

func tailLog(_ bytes: Int = 32_768) -> String {
    guard let fh = FileHandle(forReadingAtPath: LOG_PATH) else { return "" }
    defer { try? fh.close() }
    let size = (try? fh.seekToEnd()) ?? 0
    try? fh.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
    return String(decoding: (try? fh.readToEnd()) ?? Data(), as: UTF8.self)
}

func dig(_ obj: Any?, _ path: String...) -> Any? {
    var cur = obj
    for k in path { cur = (cur as? [String: Any])?[k] }
    return cur
}
func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

func versionLess(_ a: String, _ b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p < q }
    }
    return false
}

// MARK: - 状态

enum EngineState { case stopped, starting, ready, busy }
enum UpdateState: Equatable { case idle, checking, upgrading, failed(String) }

struct Stats {
    var engineGB = 0.0, kvGB = 0.0, contextTokens = 0
    var pressure = "", active = 0, completed = 0
    var avgDecode = 0.0, acceptance = 0.0
    var lastTPS = 0.0, lastSummary = ""
}

@MainActor
final class Engine: ObservableObject {
    @Published var state: EngineState = .stopped
    @Published var stats = Stats()
    @Published var progress = ""
    @Published var config: SplashConfig
    @Published var running: SplashConfig? = nil
    @Published var autostart = false
    @Published var loginItem = false
    @Published var working = false
    @Published var message = ""
    @Published var splashVersion = ""
    @Published var latestVersion = ""
    @Published var updateState: UpdateState = .idle
    @Published var preventSleep: Bool {
        didSet { UserDefaults.standard.set(preventSleep, forKey: "preventSleep"); updateAssertion() }
    }

    private var timer: Timer?
    private var updateTimer: Timer?
    private var assertion: IOPMAssertionID = 0

    init() {
        config = SplashConfig.load(CONF_PATH) ?? SplashConfig()
        preventSleep = UserDefaults.standard.bool(forKey: "preventSleep")
        autostart = (NSDictionary(contentsOfFile: PLIST_PATH)?["RunAtLoad"] as? Bool) ?? false
        loginItem = SMAppService.mainApp.status == .enabled
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkUpdates() }
        }
        Task { await refresh(); await checkUpdates() }
    }

    var icon: String {
        switch state {
        case .stopped: return "bolt.slash"
        case .starting: return "hourglass"
        case .ready: return "bolt.fill"
        case .busy: return "bolt.horizontal.fill"
        }
    }
    var statusText: String {
        switch state {
        case .stopped: return "已停止"
        case .starting: return "加载中"
        case .ready: return "就绪"
        case .busy: return "生成中"
        }
    }
    var statusColor: Color {
        switch state {
        case .stopped: return .secondary
        case .starting: return .orange
        case .ready: return .green
        case .busy: return .blue
        }
    }
    var isOn: Bool { state != .stopped }
    var portInUse: Int { running?.port ?? config.port }
    var pendingChanges: Bool {
        guard let r = running, state != .stopped else { return false }
        return !r.sameRuntime(config)
    }
    var updateAvailable: Bool {
        !splashVersion.isEmpty && !latestVersion.isEmpty && versionLess(splashVersion, latestVersion)
    }

    // MARK: 轮询

    func refresh() async {
        let info = await Task.detached { launchdInfo() }.value
        running = SplashConfig.load(RUNNING_CONF_PATH)

        var json: [String: Any]? = nil
        if info.pid != nil, let url = URL(string: "http://127.0.0.1:\(portInUse)/status") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 2
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        let lines = await Task.detached { tailLog() }.value.split(separator: "\n").map(String.init)

        if let j = json {
            var s = Stats()
            s.engineGB = num(dig(j, "memory_actual", "current_bytes")) / 1e9
            s.kvGB = num(dig(j, "kv", "allocated_bytes")) / 1e9
            s.contextTokens = Int(num(j["maximum_context_tokens"]))
            s.pressure = (j["memory_pressure"] as? String) ?? ""
            s.completed = Int(num(dig(j, "requests", "completed")))
            s.active = (j["active_requests"] as? [Any])?.count ?? 0
            s.avgDecode = num(dig(j, "metrics", "decode_tokens_per_second"))
            s.acceptance = num(dig(j, "metrics", "draft_acceptance_rate"))
            if let done = lines.last(where: { $0.contains("Done · request") }) {
                (s.lastTPS, s.lastSummary) = Engine.parseDone(done)
            }
            stats = s
            let ready = (j["ready"] as? Bool) ?? true
            state = !ready ? .starting : (s.active > 0 ? .busy : .ready)
            progress = ""
        } else if info.pid != nil {
            state = .starting
            let last = lines.last(where: { !$0.isEmpty && !$0.hasPrefix("[") }) ?? ""
            progress = last.replacingOccurrences(of: #"^\d\d:\d\d:\d\d "#, with: "", options: .regularExpression)
        } else {
            state = .stopped
            progress = ""
        }
        updateAssertion()
    }

    static func parseDone(_ line: String) -> (Double, String) {
        let parts = line.components(separatedBy: " · ")
        let tpsPart = parts.first { $0.hasSuffix("tok/s") } ?? ""
        let tps = Double(tpsPart.replacingOccurrences(of: " tok/s", with: "")) ?? 0
        func field(_ p: String, _ zh: String) -> String? {
            parts.first { $0.hasPrefix(p) }.map { $0.replacingOccurrences(of: p, with: zh) }
        }
        let time = String(line.prefix(5))
        let summary = [time, field("input ", "输入 "), field("output ", "输出 "), field("TTFT ", "首字 ")]
            .compactMap { $0 }.joined(separator: " · ")
        return (tps, summary)
    }

    // MARK: 控制

    private func perform(_ note: String, _ work: @escaping @Sendable () -> String?) {
        working = true
        message = note
        Task {
            let err = await Task.detached { work() }.value
            message = err ?? ""
            working = false
            try? await Task.sleep(nanoseconds: 800_000_000)
            await refresh()
        }
    }

    func saveConfig() {
        config.normalize()
        try? config.fileText.write(toFile: CONF_PATH, atomically: true, encoding: .utf8)
    }

    func toggle() { isOn ? stop() : start() }

    func start() {
        saveConfig()
        perform("正在启动…") {
            if !launchdInfo().loaded {
                let r = sh("/bin/launchctl", ["bootstrap", domain, PLIST_PATH])
                if r.code != 0 && !r.out.contains("already") { return "启动失败：\(r.out.trimmingCharacters(in: .whitespacesAndNewlines))" }
            }
            let k = sh("/bin/launchctl", ["kickstart", "\(domain)/\(LABEL)"])
            return k.code == 0 ? nil : "启动失败：\(k.out)"
        }
    }

    func stop() {
        perform("正在停止…") {
            let r = sh("/bin/launchctl", ["bootout", "\(domain)/\(LABEL)"])
            return (r.code == 0 || r.code == 3 || r.code == 113) ? nil : "停止失败：\(r.out)"
        }
    }

    func restart() {
        saveConfig()
        perform("正在重启…") {
            if launchdInfo().loaded {
                let r = sh("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(LABEL)"])
                return r.code == 0 ? nil : "重启失败：\(r.out)"
            }
            let b = sh("/bin/launchctl", ["bootstrap", domain, PLIST_PATH])
            if b.code != 0 { return "启动失败：\(b.out)" }
            _ = sh("/bin/launchctl", ["kickstart", "\(domain)/\(LABEL)"])
            return nil
        }
    }

    func revertConfig() {
        let saved = SplashConfig.load(CONF_PATH) ?? SplashConfig()
        guard var r = running else { config = saved; return }
        r.gguf = saved.gguf
        r.mmproj = saved.mmproj
        config = r
    }

    // MARK: 更新

    func checkUpdates() async {
        updateState = .checking
        let installed = await Task.detached { () -> String in
            let r = sh(SPLASH_BIN, ["--version"])
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "Splash ", with: "")
        }.value
        splashVersion = installed
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/incoai/splash/releases/latest")!)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let (data, _) = try? await URLSession.shared.data(for: req),
           let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tag = j["tag_name"] as? String {
            latestVersion = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            updateState = .idle
        } else {
            updateState = .failed("无法连接 GitHub 检查更新")
        }
    }

    func upgrade() {
        updateState = .upgrading
        let restartEngine = isOn && (running?.engine ?? config.engine) == "official"
        Task {
            let result = await Task.detached { () -> String? in
                try? "".write(toFile: UPGRADE_LOG_PATH, atomically: true, encoding: .utf8)
                _ = sh(BREW, ["update"], env: brewEnv, logTo: UPGRADE_LOG_PATH)
                let r = sh(BREW, ["upgrade", "incoai/tap/splash"], env: brewEnv.merging(["HOMEBREW_NO_AUTO_UPDATE": "1"]) { $1 }, logTo: UPGRADE_LOG_PATH)
                if r.code != 0 { return "升级失败，详见 logs/upgrade.log" }
                if restartEngine { _ = sh("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(LABEL)"]) }
                return nil
            }.value
            if let result { updateState = .failed(result) } else { updateState = .idle }
            await checkUpdates()
            if result == nil { message = "已升级到 Splash \(splashVersion)" + (restartEngine ? "，引擎已重启" : "") }
        }
    }

    // MARK: 开关

    func setAutostart(_ on: Bool) {
        guard let d = NSMutableDictionary(contentsOfFile: PLIST_PATH) else { message = "找不到 launchd 配置"; return }
        d["RunAtLoad"] = on
        if d.write(toFile: PLIST_PATH, atomically: true) { autostart = on }
    }

    func setLoginItem(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { message = "登录项设置失败：\(error.localizedDescription)" }
        loginItem = SMAppService.mainApp.status == .enabled
        if on && SMAppService.mainApp.status == .requiresApproval {
            message = "请在 系统设置 › 通用 › 登录项 中允许 SplashBar"
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    private func updateAssertion() {
        let want = preventSleep && state != .stopped
        if want && assertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Splash 推理引擎运行中" as CFString, &assertion)
        } else if !want && assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }
}

// MARK: - 界面组件

struct MetricCard: View {
    let title: String
    let value: String
    let unit: String
    let caption: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                Text(unit).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
            Text(caption).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .onHover { hover = $0 }
    }
}

struct PowerButton: View {
    @EnvironmentObject var engine: Engine
    var body: some View {
        Button { engine.toggle() } label: {
            Image(systemName: "power")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(engine.isOn ? .white : .secondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(engine.isOn ? Color.green : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .disabled(engine.working)
        .help(engine.isOn ? "停止引擎" : "启动引擎")
    }
}

// MARK: - 主页

struct MainPage: View {
    @EnvironmentObject var engine: Engine
    @Binding var showSettings: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            content
            if engine.updateAvailable || engine.updateState == .upgrading { updateBanner }
            if !engine.message.isEmpty {
                Text(engine.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider().opacity(0.6)
            footer
        }
    }

    var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Qwen4 · Splash").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(engine.statusColor).frame(width: 6, height: 6)
                    Text(engine.statusText)
                    if let r = engine.running, engine.isOn {
                        Text("· \(r.engineName) · \(r.modelName)").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11))
            }
            Spacer()
            PowerButton()
        }
    }

    @ViewBuilder var content: some View {
        switch engine.state {
        case .ready, .busy:
            let s = engine.stats
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    MetricCard(title: "输出速度",
                               value: s.lastTPS > 0 ? String(format: "%.0f", s.lastTPS) : "—", unit: "tok/s",
                               caption: s.avgDecode > 0 ? String(format: "平均 %.0f", s.avgDecode) : "暂无请求")
                    MetricCard(title: "内存", value: String(format: "%.1f", s.engineGB), unit: "GB",
                               caption: s.pressure == "normal" ? "压力正常" : "压力 \(s.pressure)")
                    MetricCard(title: "上下文", value: s.contextTokens > 0 ? "\(s.contextTokens / 1024)" : "—", unit: "K",
                               caption: String(format: "KV %.2f GB", s.kvGB))
                }
                if !s.lastSummary.isEmpty {
                    Text("最近  \(s.lastSummary)").font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        case .starting:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(engine.progress.isEmpty ? "正在加载模型…" : engine.progress)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        case .stopped:
            VStack(spacing: 6) {
                Image(systemName: "moon.zzz").font(.system(size: 22)).foregroundStyle(.tertiary)
                Text("引擎未运行，点击右上角电源键启动").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        }
    }

    var updateBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
            if engine.updateState == .upgrading {
                Text("正在升级 Splash…").font(.caption)
                Spacer()
                ProgressView().controlSize(.small)
            } else {
                Text("Splash \(engine.latestVersion) 可更新").font(.caption)
                Text("当前 \(engine.splashVersion)").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("更新") { engine.upgrade() }.controlSize(.small).buttonStyle(.borderedProminent)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.blue.opacity(0.08)))
    }

    var footer: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "arrow.clockwise", help: "重启引擎") { engine.restart() }
                .disabled(!engine.isOn || engine.working)
            IconButton(symbol: "doc.on.doc", help: "复制 API 地址") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("http://127.0.0.1:\(engine.portInUse)/v1", forType: .string)
                engine.message = "已复制 http://127.0.0.1:\(engine.portInUse)/v1"
            }
            IconButton(symbol: "text.alignleft", help: "查看日志") { NSWorkspace.shared.open(URL(fileURLWithPath: LOG_PATH)) }
            IconButton(symbol: "bubble.left", help: "打开网页聊天") {
                NSWorkspace.shared.open(URL(string: "http://127.0.0.1:\(engine.portInUse)")!)
            }
            .disabled(!engine.isOn)
            Spacer()
            IconButton(symbol: "gearshape", help: "设置") { withAnimation(.easeInOut(duration: 0.18)) { showSettings = true } }
            IconButton(symbol: "xmark.circle", help: "退出 SplashBar") { NSApp.terminate(nil) }
        }
    }
}

// MARK: - 设置页

struct SettingsPage: View {
    @EnvironmentObject var engine: Engine
    @Binding var showSettings: Bool
    @State private var advanced = false

    let contexts = ["32K", "64K", "128K", "256K", "512K", "1M"]
    let memories = ["auto", "24G", "28G", "32G", "36G"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { withAnimation(.easeInOut(duration: 0.18)) { showSettings = false } } label: {
                    Label("返回", systemImage: "chevron.left").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                Text("设置").font(.system(size: 13, weight: .semibold))
                Spacer()
                Color.clear.frame(width: 44, height: 1)
            }

            Form {
                Section("模型") {
                    Picker("引擎", selection: $engine.config.engine) {
                        Text("官方 Splash").tag("official")
                        Text("文章版 Splash").tag("recipe")
                    }
                    .onChange(of: engine.config.engine) { _, _ in engine.config.normalize() }
                    Picker("权重", selection: $engine.config.model) {
                        if engine.config.engine == "official" { Text("无审查 GGUF").tag("gguf-uncensored") }
                        Text("MLX 无审查").tag("openuncensored")
                        Text("MLX 原版").tag("standard")
                    }
                }
                Section("性能") {
                    Picker("上下文", selection: $engine.config.context) {
                        ForEach(contexts, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("KV 格式", selection: $engine.config.kv) {
                        Text("int8").tag("int8")
                        if engine.config.engine == "recipe" { Text("nvfp4").tag("nvfp4") }
                    }
                    Picker("内存上限", selection: $engine.config.memory) {
                        ForEach(memories, id: \.self) { Text($0 == "auto" ? "自动" : $0).tag($0) }
                    }
                    DisclosureGroup("高级", isExpanded: $advanced) {
                        Picker("并发请求", selection: $engine.config.concurrent) {
                            Text("1").tag(1); Text("2").tag(2)
                        }
                        Toggle("Engram 全表常驻", isOn: $engine.config.engram)
                        if engine.config.engram && engine.config.contextTokens > ENGRAM_RESIDENT_MAX_CONTEXT {
                            Text("全表常驻时上下文最多约 57K").font(.caption).foregroundStyle(.orange)
                        }
                        LabeledContent("端口") {
                            TextField("", value: $engine.config.port, format: .number.grouping(.never))
                                .frame(width: 64).multilineTextAlignment(.trailing)
                        }
                    }
                }
                Section("系统") {
                    Toggle("开机自动启动引擎", isOn: Binding(get: { engine.autostart }, set: { engine.setAutostart($0) }))
                    Toggle("登录时打开 SplashBar", isOn: Binding(get: { engine.loginItem }, set: { engine.setLoginItem($0) }))
                    Toggle("运行时阻止空闲睡眠", isOn: $engine.preventSleep)
                }
                Section("版本") {
                    LabeledContent("Splash") {
                        HStack(spacing: 6) {
                            Text(engine.splashVersion.isEmpty ? "—" : engine.splashVersion).foregroundStyle(.secondary)
                            switch engine.updateState {
                            case .checking, .upgrading:
                                ProgressView().controlSize(.mini)
                            default:
                                if engine.updateAvailable {
                                    Button("更新到 \(engine.latestVersion)") { engine.upgrade() }
                                        .controlSize(.small).buttonStyle(.borderedProminent)
                                } else {
                                    Button("检查更新") { Task { await engine.checkUpdates() } }.controlSize(.small)
                                }
                            }
                        }
                    }
                    if case .failed(let why) = engine.updateState {
                        Text(why).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(height: 420)

            applyBar
        }
    }

    @ViewBuilder var applyBar: some View {
        HStack(spacing: 8) {
            if engine.pendingChanges {
                Text("修改需重启引擎生效").font(.caption).foregroundStyle(.orange)
                Spacer()
                Button("还原") { engine.revertConfig() }.controlSize(.small)
                Button("应用并重启") { engine.restart() }.controlSize(.small).buttonStyle(.borderedProminent)
            } else if engine.state == .stopped {
                Text("下次启动时生效").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("保存") { engine.saveConfig(); engine.message = "已保存" }.controlSize(.small)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                Text("与运行中的配置一致").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .disabled(engine.working)
    }
}

// MARK: - 根视图

struct PanelView: View {
    @EnvironmentObject var engine: Engine
    @State private var showSettings = false
    var body: some View {
        ZStack {
            if showSettings {
                SettingsPage(showSettings: $showSettings).transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                MainPage(showSettings: $showSettings).transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .padding(14)
        .frame(width: 330)
    }
}

@main
struct SplashBarApp: App {
    @StateObject private var engine = Engine()
    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(engine)
        } label: {
            Image(systemName: engine.icon)
        }
        .menuBarExtraStyle(.window)
    }
}
