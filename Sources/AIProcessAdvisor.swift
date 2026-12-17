import AppKit
import Darwin
import Foundation
import SwiftUI

struct ProcessDiagnosisReport: Identifiable {
    let id = UUID()
    let targetName: String
    let pid: pid_t
    let memoryText: String
    let safetyLevel: String // safe | caution | core
    let safetyTitle: String
    let roleExplanation: String
    let quitImpact: String
    let recommendation: String
    let sanitizedContext: String
}

final class AIProcessAdvisor: ObservableObject {
    static let shared = AIProcessAdvisor()

    @Published var activeReport: ProcessDiagnosisReport? = nil
    @Published var aiStreamingReply: String? = nil
    @Published var isQueryingAI: Bool = false
    @Published var aiErrorNote: String? = nil

    private var activeTask: URLSessionDataTask?

    @Published var apiBaseURL: String = UserDefaults.standard.string(forKey: "mg_ai_base_url") ?? "https://api.openai.com/v1" {
        didSet { UserDefaults.standard.set(apiBaseURL, forKey: "mg_ai_base_url") }
    }
    @Published var apiModel: String = UserDefaults.standard.string(forKey: "mg_ai_model") ?? "gpt-4o-mini" {
        didSet { UserDefaults.standard.set(apiModel, forKey: "mg_ai_model") }
    }
    @Published var apiKey: String = KeychainStore.readSecret(account: "ai_api_key", legacyDefaultsKey: "mg_ai_api_key") {
        didSet { KeychainStore.saveSecret(apiKey, account: "ai_api_key") }
    }

    func inspectApp(_ app: RunningAppMemoryItem) {
        inspect(name: app.name, pid: app.primaryPid, bytes: app.footprintBytes, hint: app.roleSubtitle)
    }

    func inspectSubProcess(_ sub: SubProcessItem, parentName: String) {
        let label = L("\(sub.title) [所属: \(parentName)]", "\(sub.title) [Parent: \(parentName)]")
        inspect(name: label, pid: sub.pid, bytes: sub.footprintBytes, hint: sub.detail)
    }

    func inspectLaunchAgent(
        title: String,
        label: String,
        pid: pid_t?,
        bytes: Int64,
        safetyLevel: String,
        safetyTitle: String,
        role: String,
        impact: String,
        recommendation: String,
        commandSummary: String
    ) {
        activeTask?.cancel()
        isQueryingAI = false
        let activePid = pid ?? 0
        let memStr = bytes > 0 ? ByteFmt.compact(bytes) : L("0 B（休眠中）", "0 B (Sleeping)")
        let sanitizedCmd = Self.redactSecrets(in: commandSummary)
        let forensics = activePid > 0
            ? Self.collectSanitizedForensics(pid: activePid, hint: "LaunchAgent \(label) | \(sanitizedCmd)")
            : "LaunchAgent: \(label) | Command: \(sanitizedCmd)"
        let report = ProcessDiagnosisReport(
            targetName: "\(title) (\(label))",
            pid: activePid,
            memoryText: memStr,
            safetyLevel: safetyLevel,
            safetyTitle: safetyTitle,
            roleExplanation: role,
            quitImpact: impact,
            recommendation: recommendation,
            sanitizedContext: forensics
        )
        activeReport = report
        aiStreamingReply = nil
        aiErrorNote = nil

        let hostLow = (URL(string: apiBaseURL)?.host ?? "").lowercased()
        let isLocalHost = (hostLow == "127.0.0.1" || hostLow == "localhost" || hostLow == "::1")
        if !apiKey.trimmingCharacters(in: .whitespaces).isEmpty || isLocalHost {
            queryLiveLLM(for: report)
        }
    }

    func inspect(name: String, pid: pid_t, bytes: Int64, hint: String) {
        activeTask?.cancel()
        isQueryingAI = false
        let memStr = ByteFmt.compact(bytes)
        let forensics = Self.collectSanitizedForensics(pid: pid, hint: hint)
        let builtIn = Self.evaluateBuiltInKnowledge(name: name, pid: pid, memStr: memStr, forensics: forensics)
        activeReport = builtIn
        aiStreamingReply = nil
        aiErrorNote = nil

        let hostLow = (URL(string: apiBaseURL)?.host ?? "").lowercased()
        let isLocalHost = (hostLow == "127.0.0.1" || hostLow == "localhost" || hostLow == "::1")
        if !apiKey.trimmingCharacters(in: .whitespaces).isEmpty || isLocalHost {
            queryLiveLLM(for: builtIn)
        }
    }

    func queryLiveLLM(for report: ProcessDiagnosisReport) {
        activeTask?.cancel()
        let trimmedBase = apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmedBase)/chat/completions"),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            aiErrorNote = L("API 接口地址格式无效", "Invalid API Base URL format")
            return
        }
        let isLoopback = (host == "127.0.0.1" || host == "localhost" || host == "::1")
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            aiErrorNote = L("安全拦截：非本机 AI 接口必须使用 https:// 加密传输", "Security block: Remote AI endpoints must use https://")
            return
        }

        let targetReportId = report.id
        isQueryingAI = true
        aiErrorNote = nil

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let prompt: String
        if AppLanguageManager.shared.isEnglish {
            prompt = """
            You are a macOS kernel and process expert. The user is inspecting a high-memory process in Memory Guard. Reply in plain, concise English (under 90 words, 3 lines: 1. Role; 2. Quit Impact; 3. Recommendation):
            Process: \(report.targetName)
            Memory: \(report.memoryText)
            Sanitized Context: \(report.sanitizedContext)
            """
        } else {
            prompt = """
            你是 macOS 系统与进程架构专家。用户正在使用「内存守护 (Memory Guard)」查看一个高内存进程，请用极其简明通俗的中文（总字数不超过 160 字，分三行：1. 作用；2. 关闭影响；3. 建议）回答该进程是什么、现在关掉会有什么后果：
            进程名：\(report.targetName)
            内存占用：\(report.memoryText)
            脱敏运行取证：\(report.sanitizedContext)
            """
        }
        let body: [String: Any] = [
            "model": apiModel.isEmpty ? "gpt-4o-mini" : apiModel,
            "temperature": 0.2,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let task = URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            DispatchQueue.main.async {
                guard let self = self, self.activeReport?.id == targetReportId else { return }
                self.isQueryingAI = false
                if let nsErr = err as NSError?, nsErr.code == NSURLErrorCancelled { return }
                if let err = err {
                    self.aiErrorNote = L("AI 接口连接失败：\(err.localizedDescription)", "AI connection failed: \(err.localizedDescription)")
                    return
                }
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = obj["choices"] as? [[String: Any]],
                      let msg = choices.first?["message"] as? [String: Any],
                      let content = msg["content"] as? String else {
                    self.aiErrorNote = L("未能解析 AI 响应（请检查设置中的 API Key 与模型名称）", "Could not parse AI response (verify API Key & Model in Settings)")
                    return
                }
                self.aiStreamingReply = content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        activeTask = task
        task.resume()
    }

    static func collectSanitizedForensics(pid: pid_t, hint: String) -> String {
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let path = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 ? String(cString: pathBuf) : "unknown"
        var bsd = proc_bsdinfo()
        var parentInfo = ""
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size {
            let ppid = pid_t(bsd.pbi_ppid)
            var pBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            if ppid > 0, proc_pidpath(ppid, &pBuf, UInt32(pBuf.count)) > 0 {
                let pName = URL(fileURLWithPath: String(cString: pBuf)).lastPathComponent
                parentInfo = L("父进程: \(pName) (PID \(ppid))", "Parent: \(pName) (PID \(ppid))")
            }
        }
        let redactedHint = redactSecrets(in: hint)
        return L("PID \(pid) | 路径: \(path) | \(parentInfo) | 摘要: \(redactedHint)",
                 "PID \(pid) | Path: \(path) | \(parentInfo) | Info: \(redactedHint)")
    }

    static func redactSecrets(in text: String) -> String {
        var out = text
        let kvPatterns = [
            #"(--?(?:[a-z0-9_-]*?(?:secret|token|key|password|passwd|pwd|auth)|s)\s+)([^\s"']+)"#,
            #"([a-z0-9_.-]*?(?:secret|token|apikey|api_key|password|passwd|pwd|auth)\s*[=:]\s*)([^\s&"']+)"#,
            #"(Bearer\s+)([A-Za-z0-9._~+/=-]+)"#,
            #"(https?://[^/\s:@]+:)([^/\s@]+)(@)"#
        ]
        for (idx, pat) in kvPatterns.enumerated() {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                let tpl = (idx == 3) ? "$1***REDACTED***$3" : "$1***REDACTED***"
                out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: tpl)
            }
        }
        let tokenPatterns = [
            #"\bsk-[A-Za-z0-9_-]{16,}\b"#,
            #"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#,
            #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#,
            #"\bxox[baprs]-[A-Za-z0-9-]{12,}\b"#,
            #"\bAIza[0-9A-Za-z_-]{20,}\b"#
        ]
        for pat in tokenPatterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: []) {
                out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "***REDACTED***")
            }
        }
        return out
    }
}

extension AIProcessAdvisor {
    static func evaluateBuiltInKnowledge(name: String, pid: pid_t, memStr: String, forensics: String) -> ProcessDiagnosisReport {
        let low = (name + " " + forensics).lowercased()

        if low.contains("lark-mcp") || low.contains("feishu-mcp") || low.contains("feishu-user-plugin") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution",
                safetyTitle: L("按需关闭 · 插件子进程", "Close on Demand · Plugin Worker"),
                roleExplanation: L("由 AI 宿主（如 Hermes / Claude / Codex）拉起的「飞书 / Lark 开放平台 MCP 工具服务」，负责替 AI 读写飞书云文档、多维表格或收发飞书消息。",
                                   "Feishu/Lark MCP tool server spawned by an AI host (Hermes/Claude/Codex) to read/write Feishu docs, sheets, and messages."),
                quitImpact: L("关闭该子进程不会导致宿主主程序崩溃；但当前会话调用飞书接口时会中断（重启会话可恢复）。若同时挂载 lark-mcp 和 feishu-mcp 属于重复加载，可安全关闭多余项。",
                              "Closing it will not crash the host app, though active Feishu tool calls in the current session will pause until restarted. Duplicate MCP servers can be safely closed."),
                recommendation: L("当前没有运行飞书自动化任务时可放心结束释放内存；建议在 MCP 配置中只保留一套插件。",
                                  "Safe to terminate when no Feishu automation is running."),
                sanitizedContext: forensics
            )
        }
        if low.contains("hermes 核心服务") || low.contains("hermes core service") || low.contains("hermes_cli") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution",
                safetyTitle: L("谨慎关闭 · 自动化主网关", "Caution · Automation Gateway"),
                roleExplanation: L("Hermes 本地 AI 自动化主运行时进程，负责调度后台定时任务及挂载下属 MCP 工具链。",
                                   "Primary Hermes local AI automation runtime responsible for scheduled workflows and MCP tool orchestration."),
                quitImpact: L("关闭后 Hermes 定时自动化任务与机器人消息响应将暂停（若配置了 LaunchAgent 可能会自动重新拉起）。",
                              "Stopping it pauses Hermes scheduled automations and bot responses (LaunchAgent may auto-respawn it)."),
                recommendation: L("若仅想释放部分膨胀内存，建议优先展开并结束下属闲置的 MCP / 浏览器子进程。",
                                  "Expand the process row and terminate idle child MCP or browser workers first instead of killing the gateway."),
                sanitizedContext: forensics
            )
        }
        if low.contains("chatgpt") || low.contains("codex framework") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "safe",
                safetyTitle: L("闲置可安全关闭", "Safe to Quit When Idle"),
                roleExplanation: L("OpenAI ChatGPT 桌面端（内部捆绑了完整的 Codex Chromium 渲染器与常驻沙盒引擎）。",
                                   "OpenAI ChatGPT desktop app (bundles Chromium renderers and background Codex app-server workers)."),
                quitImpact: L("挂在后台也会常驻约 1.8～2.2 GB 内存。正常关闭后历史对话均保存在本地与云端，不会丢失数据。",
                              "Occupies ~1.8–2.2 GB RAM even while idle. Quitting preserves all local and cloud chat history."),
                recommendation: L("当前不使用 ChatGPT / Codex 桌面窗口时，可直接关闭以立刻回收近 2 GB 内存。",
                                  "Quit safely whenever you are not actively using the ChatGPT desktop window."),
                sanitizedContext: forensics
            )
        }
        if low.contains("renderer") || low.contains("webcontent") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution",
                safetyTitle: L("按需结束 · 页面渲染进程", "Close on Demand · Page Renderer"),
                roleExplanation: L("负责渲染应用内的某一个标签页、对话窗口或内嵌网页视图（Electron / WebKit 多进程隔离架构）。",
                                   "Renders an isolated tab, panel, or embedded web view inside an Electron or WebKit host app."),
                quitImpact: L("单独结束该渲染子进程不会让整个软件退出，但对应页面会白屏或自动刷新重载（未保存的输入框草稿可能丢失）。",
                              "Terminating a renderer keeps the main app running and logged in, while reloading that specific embedded web view."),
                recommendation: L("当某个单页内存泄漏暴涨时可单独结束它；结束前请确认该窗口没有未保存的草稿。",
                                  "Ideal for reclaiming bloated web memory without quitting the main app; check for unsaved form drafts first."),
                sanitizedContext: forensics
            )
        }
        if low.contains("language_server") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution",
                safetyTitle: L("开发辅助 · 会自动重启", "IDE Helper · Auto-Restarts"),
                roleExplanation: L("代码编辑器（如 Antigravity / Cursor / VS Code）的后台语法分析、类型检查与代码补全引擎。",
                                   "Background syntax analysis, type-checking, and code completion engine for your code editor."),
                quitImpact: L("结束后代码跳转与智能提示会短暂中断几秒，随后 IDE 通常会自动拉起新的语言服务进程。",
                              "Code navigation pauses briefly for a few seconds before the IDE automatically spawns a fresh language server."),
                recommendation: L("若正在写代码无需关闭；若发现它索引卡死占满内存，可点击结束让 IDE 干净重启它。",
                                  "Leave running while coding; terminate to force a clean restart if indexing leaks memory."),
                sanitizedContext: forensics
            )
        }
        if low.contains("windowserver") || low.contains("finder") || low.contains("访达") || low.contains("vtdecoder") || low.contains("/system/library/") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "core",
                safetyTitle: L("系统核心服务 · 请勿关闭", "macOS Core Service · Do Not Quit"),
                roleExplanation: L("macOS 原生图形合成、桌面管理或硬件视频解码系统服务，由系统内核按需调度。",
                                   "Core macOS graphics compositor, desktop manager, or hardware media decoder managed by XNU."),
                quitImpact: L("强行终止可能导致屏幕黑屏注销、桌面闪退或正在播放的视频画面卡住。",
                              "Force-killing may log out your user session, blank the display, or freeze active video playback."),
                recommendation: L("属于系统级基础设施，请保持运行（关闭开着大量窗口或视频的第三方应用即可自然回落）。",
                                  "Keep running; closing heavy third-party windows or media players naturally reduces its footprint."),
                sanitizedContext: forensics
            )
        }
        return ProcessDiagnosisReport(
            targetName: name, pid: pid, memoryText: memStr,
            safetyLevel: "safe",
            safetyTitle: L("用户态进程 · 可按需关闭", "User Process · Safe When Idle"),
            roleExplanation: L("运行在当前用户权限下的应用或后台工具进程（\(forensics)）。",
                               "User-space application or background utility running under your account (\(forensics))."),
            quitImpact: L("关闭后该应用或命令行任务将停止运行并立即释放其占用的物理内存与交换空间；已保存的文件不受影响。",
                          "Quitting stops the app or task and frees its physical RAM and swap; saved files remain intact."),
            recommendation: L("若当前未在使用该软件或后台任务，可安全关闭；也可点击下方调用 AI 获取针对该进程参数的进一步分析。",
                              "Safe to close if idle, or click Ask AI below for deeper parameter-level analysis."),
            sanitizedContext: forensics
        )
    }
}

struct ProcessDiagnosisSheetView: View {
    @ObservedObject private var lang = AppLanguageManager.shared
    @ObservedObject var advisor = AIProcessAdvisor.shared
    let report: ProcessDiagnosisReport
    let onOpenAISettings: () -> Void
    let onClose: () -> Void

    private var badgeColor: Color {
        switch report.safetyLevel {
        case "safe": return .green
        case "core": return .red
        default: return .orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.targetName)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                    Text(report.pid > 0
                         ? L("PID \(String(report.pid)) · 当前占用 \(report.memoryText)", "PID \(String(report.pid)) · Footprint \(report.memoryText)")
                         : L("自启动守护项 · 当前状态 \(report.memoryText)", "Launch Item · Status \(report.memoryText)"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(report.safetyTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(badgeColor.opacity(0.13)))
                    .fixedSize()
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    diagSection(icon: "info.circle.fill", color: .blue, title: L("进程作用", "Role"), text: report.roleExplanation)
                    diagSection(icon: "bolt.trianglebadge.exclamationmark.fill", color: .orange, title: L("关闭 / 停用影响", "Stop / Disable Impact"), text: report.quitImpact)
                    diagSection(icon: "checkmark.shield.fill", color: .green, title: L("操作建议", "Recommendation"), text: report.recommendation)

                    if advisor.isQueryingAI || advisor.aiStreamingReply != nil || advisor.aiErrorNote != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Color.accentColor)
                                Text(L("AI 实时深度解读", "Live AI Deep Analysis")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                                if advisor.isQueryingAI { ProgressView().controlSize(.mini) }
                            }
                            if let reply = advisor.aiStreamingReply {
                                Text(reply).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                            } else if let err = advisor.aiErrorNote {
                                Text(err).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.07)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 190, maxHeight: 370)

            HStack(spacing: 10) {
                Button(action: { advisor.queryLiveLLM(for: report) }) {
                    Label(advisor.isQueryingAI ? L("正在询问 AI…", "Querying AI…") : L("调用 AI 深度分析", "Ask AI Analysis"), systemImage: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                }
                .disabled(advisor.isQueryingAI)

                Button(L("配置 AI 模型…", "AI Settings…")) {
                    onClose()
                    onOpenAISettings()
                }
                .font(.system(size: 12))

                Button(L("复制提问", "Copy Prompt")) {
                    NSPasteboard.general.clearContents()
                    let q = L("请分析 macOS 进程 \(report.targetName) (\(report.sanitizedContext)) 的作用以及现在结束它会有什么影响？",
                              "Explain the role of macOS process \(report.targetName) (\(report.sanitizedContext)) and the impact of terminating it.")
                    NSPasteboard.general.setString(q, forType: .string)
                }
                .font(.system(size: 12))

                Spacer()
                Button(L("完成", "Done"), action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 556, idealWidth: 564)
    }

    private func diagSection(icon: String, color: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(color)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Text(text).font(.system(size: 12.5)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
