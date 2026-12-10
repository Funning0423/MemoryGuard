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

    @Published var apiBaseURL: String = UserDefaults.standard.string(forKey: "mg_ai_base_url") ?? "https://api.openai.com/v1" {
        didSet { UserDefaults.standard.set(apiBaseURL, forKey: "mg_ai_base_url") }
    }
    @Published var apiModel: String = UserDefaults.standard.string(forKey: "mg_ai_model") ?? "gpt-4o-mini" {
        didSet { UserDefaults.standard.set(apiModel, forKey: "mg_ai_model") }
    }
    @Published var apiKey: String = UserDefaults.standard.string(forKey: "mg_ai_api_key") ?? "" {
        didSet { UserDefaults.standard.set(apiKey, forKey: "mg_ai_api_key") }
    }

    func inspectApp(_ app: RunningAppMemoryItem) {
        inspect(name: app.name, pid: app.primaryPid, bytes: app.footprintBytes, hint: app.roleSubtitle)
    }

    func inspectSubProcess(_ sub: SubProcessItem, parentName: String) {
        inspect(name: "\(sub.title) [所属: \(parentName)]", pid: sub.pid, bytes: sub.footprintBytes, hint: sub.detail)
    }

    func inspect(name: String, pid: pid_t, bytes: Int64, hint: String) {
        let memStr = ByteFmt.compact(bytes)
        let forensics = Self.collectSanitizedForensics(pid: pid, hint: hint)
        let builtIn = Self.evaluateBuiltInKnowledge(name: name, pid: pid, memStr: memStr, forensics: forensics)
        activeReport = builtIn
        aiStreamingReply = nil
        aiErrorNote = nil

        if !apiKey.trimmingCharacters(in: .whitespaces).isEmpty || apiBaseURL.contains("127.0.0.1") || apiBaseURL.contains("localhost") {
            queryLiveLLM(for: builtIn)
        }
    }

    func queryLiveLLM(for report: ProcessDiagnosisReport) {
        guard !isQueryingAI else { return }
        let trimmedBase = apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmedBase)/chat/completions") else {
            aiErrorNote = "API Base URL 格式无效"
            return
        }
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

        let prompt = """
        你是 macOS 系统与进程架构专家。用户正在使用「内存守护 (Memory Guard)」查看一个高内存进程，请用极其简明通俗的中文（总字数不超过 160 字，分三行：1. 作用；2. 关闭影响；3. 建议）回答该进程是什么、现在关掉会有什么后果：
        进程名：\(report.targetName)
        内存占用：\(report.memoryText)
        脱敏运行取证：\(report.sanitizedContext)
        """
        let body: [String: Any] = [
            "model": apiModel.isEmpty ? "gpt-4o-mini" : apiModel,
            "temperature": 0.2,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                self?.isQueryingAI = false
                if let err = err {
                    self?.aiErrorNote = "AI 接口连接失败：\(err.localizedDescription)"
                    return
                }
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = obj["choices"] as? [[String: Any]],
                      let msg = choices.first?["message"] as? [String: Any],
                      let content = msg["content"] as? String else {
                    self?.aiErrorNote = "未能解析 AI 响应（请检查设置中的 API Key 与模型名称）"
                    return
                }
                self?.aiStreamingReply = content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }.resume()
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
                parentInfo = "父进程: \(pName) (PID \(ppid))"
            }
        }
        let redactedHint = redactSecrets(in: hint)
        return "PID \(pid) | 路径: \(path) | \(parentInfo) | 摘要: \(redactedHint)"
    }

    static func redactSecrets(in text: String) -> String {
        var out = text
        let patterns = [
            #"(--?(?:secret|token|key|password|api-key|feishu-app-secret|-s)\s+)([^\s]+)"#,
            #"((?:secret|token|apikey|password)=)([^\s&]+)"#
        ]
        for pat in patterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1***REDACTED***")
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
                safetyLevel: "caution", safetyTitle: "按需关闭 · 插件子进程",
                roleExplanation: "这是由 AI 宿主（如 Hermes / Claude / Codex）拉起的「飞书 / Lark 开放平台 MCP 工具服务」，负责替 AI 读写飞书云文档、多维表格或收发飞书消息。",
                quitImpact: "关闭该子进程不会导致宿主主程序崩溃；但在当前会话中若 AI 任务尝试调用飞书文档/表格接口会报错断开（重启宿主或重新触发会话可恢复）。注意：若同时挂了 lark-mcp 和 feishu-mcp 属于重复加载，可安全关掉多余项。",
                recommendation: "当前没有在跑飞书自动化任务时可放心结束以释放内存；长期优化建议在 MCP 配置中只保留一套飞书插件。",
                sanitizedContext: forensics
            )
        }
        if low.contains("hermes 核心服务") || low.contains("hermes_cli") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution", safetyTitle: "谨慎关闭 · 自动化主网关",
                roleExplanation: "Hermes 本地 AI 自动化主运行时进程，负责调度后台定时排班、企微续登巡检及挂载下属 MCP 工具链。",
                quitImpact: "关闭后 Hermes 的定时自动化任务与机器人消息响应将暂停（若配置了 LaunchAgent 守护，系统可能会自动重新拉起）。",
                recommendation: "若仅想释放部分膨胀内存，建议优先展开并结束下属闲置的 MCP / 浏览器子进程，而非直接杀掉核心主进程。",
                sanitizedContext: forensics
            )
        }
        if low.contains("chatgpt") || low.contains("codex framework") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "safe", safetyTitle: "闲置可安全关闭",
                roleExplanation: "OpenAI ChatGPT 桌面端（内部捆绑了完整的 Codex Chromium 渲染器、常驻 app-server 与 node_repl 沙盒）。",
                quitImpact: "即使没有在跑编程任务，挂在后台也会常驻约 1.8～2.2 GB 内存。正常关闭后历史对话均保存在本地与云端，不会丢失数据。",
                recommendation: "当前不使用 ChatGPT / Codex 桌面窗口时，可直接关闭以立刻回收近 2 GB 内存。",
                sanitizedContext: forensics
            )
        }
        if low.contains("renderer") || low.contains("webcontent") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution", safetyTitle: "按需结束 · 页面渲染进程",
                roleExplanation: "负责渲染应用内的某一个标签页、对话窗口或内嵌网页视图（Electron / WebKit 多进程隔离架构）。",
                quitImpact: "单独结束该渲染子进程通常不会让整个软件退出，但对应的那个页面/子面板会白屏或自动刷新重载（未保存的输入框内容可能丢失）。",
                recommendation: "当某个单页内存泄漏暴涨时可单独结束它；结束前请确认该窗口没有未保存的草稿。",
                sanitizedContext: forensics
            )
        }
        if low.contains("language_server") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "caution", safetyTitle: "开发辅助 · 会自动重启",
                roleExplanation: "代码编辑器（如 Antigravity / Cursor / VS Code）的后台语法分析、类型检查与代码补全引擎。",
                quitImpact: "强制结束后，代码跳转与智能提示会短暂中断几秒，随后 IDE 通常会自动重新拉起一个新的语言服务进程（适合在索引卡死占满内存时用来重置释放）。",
                recommendation: "若正在写代码无需关闭；若发现它内存泄漏卡死，可点击结束让 IDE 干净重启它。",
                sanitizedContext: forensics
            )
        }
        if low.contains("windowserver") || low.contains("finder") || low.contains("vtdecoder") || low.contains("/system/library/") {
            return ProcessDiagnosisReport(
                targetName: name, pid: pid, memoryText: memStr,
                safetyLevel: "core", safetyTitle: "系统核心服务 · 请勿关闭",
                roleExplanation: "macOS 原生图形合成、桌面管理或硬件视频解码系统服务，由苹果系统内核按需调度。",
                quitImpact: "强行终止可能导致屏幕黑屏注销、桌面闪退或正在播放的视频画面卡住。",
                recommendation: "属于系统级基础设施，请保持运行（若占用偏高，关闭正在播放视频或开着大量窗口的第三方应用即可自然回落）。",
                sanitizedContext: forensics
            )
        }
        return ProcessDiagnosisReport(
            targetName: name, pid: pid, memoryText: memStr,
            safetyLevel: "safe", safetyTitle: "用户态进程 · 可按需关闭",
            roleExplanation: "运行在当前用户权限下的应用或后台工具进程（\(forensics)）。",
            quitImpact: "关闭后该应用或命令行任务将停止运行并立即释放其占用的物理内存与交换空间；已保存的文件不受影响。",
            recommendation: "若当前未在使用该软件或后台任务，可安全关闭；也可点击下方「AI 深度解读」获取针对该进程参数的进一步分析。",
            sanitizedContext: forensics
        )
    }
}

struct ProcessDiagnosisSheetView: View {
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
                        .lineLimit(1)
                    Text("PID \(report.pid) · 当前占用 \(report.memoryText)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(report.safetyTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(badgeColor.opacity(0.13)))
            }

            Divider()

            diagSection(icon: "info.circle.fill", color: .blue, title: "进程作用 · Role", text: report.roleExplanation)
            diagSection(icon: "bolt.trianglebadge.exclamationmark.fill", color: .orange, title: "关闭后的影响 · Quit Impact", text: report.quitImpact)
            diagSection(icon: "checkmark.shield.fill", color: .green, title: "操作建议 · Recommendation", text: report.recommendation)

            if advisor.isQueryingAI || advisor.aiStreamingReply != nil || advisor.aiErrorNote != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Color.accentColor)
                        Text("AI 实时深度解读").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                        if advisor.isQueryingAI { ProgressView().controlSize(.mini) }
                    }
                    if let reply = advisor.aiStreamingReply {
                        Text(reply).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    } else if let err = advisor.aiErrorNote {
                        Text(err).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.07)))
            }

            HStack(spacing: 10) {
                Button(action: { advisor.queryLiveLLM(for: report) }) {
                    Label(advisor.isQueryingAI ? "正在询问 AI…" : "调用 AI 深度分析", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                }
                .disabled(advisor.isQueryingAI)

                Button("配置 AI 模型…") {
                    onClose()
                    onOpenAISettings()
                }
                .font(.system(size: 12))

                Button("复制诊断提问") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("请分析 macOS 进程 \(report.targetName) (\(report.sanitizedContext)) 的作用以及现在结束它会有什么影响？", forType: .string)
                }
                .font(.system(size: 12))

                Spacer()
                Button("完成", action: onClose)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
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
