import AppKit
import QuartzCore
import SwiftUI
import Foundation
import Combine
import SQLite3
import ImageIO

// The public beta uses a dedicated runtime. All optional access is opt-in.
func integrationEnabled(_ name:String)->Bool {
    let url=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AgentOrb-runtime/"+name)
    guard let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),v.isRegularFile==true,v.isSymbolicLink != true else{return false}
    return true
}

struct Job: Decodable, Identifiable {
    let id: String
    let name: String
    let status: String
    let model: String?
    let stage: Int?
    var approval: String? = nil
    var pendingQuestions: Int? = nil
    var agentId:String? = nil
    var tokens:Int? = nil
    var inputTokens:Int? = nil
    var outputTokens:Int? = nil
    var duration:String? = nil
    var createdAt:String? = nil
    var reviewVerdict:String? = nil
    var source: String {
        if model?.hasPrefix("antigravity:") == true || model?.hasPrefix("gemini:") == true { return "Gemini" }
        if model?.hasPrefix("codex:") == true { return "GPT" }
        return "Agent"
    }
}
// Retain only the explicit verdict of our own known review role, not its draft/output.
private func explicitReviewVerdict(_ text:String)->String? {
    let t=String(text.prefix(160)).trimmingCharacters(in:.whitespacesAndNewlines)
    let p=t.drop(while:{ $0.isWhitespace || "*#>".contains($0) })
    if p.hasPrefix("REPAIR_REQUIRED"),p.dropFirst(15).first.map({!$0.isLetter && !$0.isNumber && $0 != "_"}) ?? true{return "REPAIR_REQUIRED"}
    if p.hasPrefix("PASS"),p.dropFirst(4).first.map({!$0.isLetter && !$0.isNumber && $0 != "_"}) ?? true{return "PASS"}
    return nil
}
extension Job {
    private enum Keys:String,CodingKey {case id,name,status,model,stage,approval,pendingQuestions,agentId,tokens,inputTokens,outputTokens,duration,createdAt,output}
    init(from decoder:Decoder)throws {
        let c=try decoder.container(keyedBy:Keys.self)
        let agent=try c.decodeIfPresent(String.self,forKey:.agentId),status=try c.decode(String.self,forKey:.status)
        var verdict:String?=nil
        if status=="completed",["mcp-antigravity-reviewer","mcp-gpt-reviewer"].contains(agent ?? ""),let raw=try? c.decode(String.self,forKey:.output){verdict=explicitReviewVerdict(raw)}
        self.init(id:try c.decode(String.self,forKey:.id),name:try c.decode(String.self,forKey:.name),status:status,model:try c.decodeIfPresent(String.self,forKey:.model),stage:try c.decodeIfPresent(Int.self,forKey:.stage),approval:try c.decodeIfPresent(String.self,forKey:.approval),pendingQuestions:try c.decodeIfPresent(Int.self,forKey:.pendingQuestions),agentId:agent,tokens:try c.decodeIfPresent(Int.self,forKey:.tokens),inputTokens:try c.decodeIfPresent(Int.self,forKey:.inputTokens),outputTokens:try c.decodeIfPresent(Int.self,forKey:.outputTokens),duration:try c.decodeIfPresent(String.self,forKey:.duration),createdAt:try c.decodeIfPresent(String.self,forKey:.createdAt),reviewVerdict:verdict)
    }
}
struct Pipeline: Decodable, Identifiable {
    let id: String
    let name: String
    let status: String
    let created: String?
    let tasks: [Job]
    var description:String? = nil
    // A real one-review MCP pipeline has a known role and narrow workflow contract.
    var isActive:Bool {["running","awaiting_approval","queued"].contains(status)}
    var isExecuting:Bool {["running","awaiting_approval"].contains(status)}
    var canOfferApproval:Bool {isExecuting}
    var mcpProducer:Job? {
        guard description=="原主导者 → 制作执行 → 原主导者验收",tasks.count==1,let task=tasks.first else{return nil}
        guard (task.agentId=="mcp-antigravity-producer-v1" && task.source=="Gemini") || (task.agentId=="mcp-gpt-producer-v1" && task.source=="GPT") else{return nil}
        return task
    }
    var mcpHandoff:Job? { mcpReviewer ?? mcpProducer }
    var mcpReviewer:Job? {
        guard description=="原执行者 → 独立审核 → 原执行者处理反馈",tasks.count==1,let task=tasks.first else{return nil}
        guard (task.agentId=="mcp-antigravity-reviewer" && task.source=="Gemini") || (task.agentId=="mcp-gpt-reviewer" && task.source=="GPT") else{return nil}
        return task
    }
}
struct IndependentStatus: Decodable, Identifiable {
    let id: String
    let provider: String
    let status: String
    let timestamp: Double
    var source: String? = nil
}
func discoverWorkReportDirectories() -> [URL] {
    let fm=FileManager.default
    let base=fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Codex",isDirectory:true)
    let dates=(try? fm.contentsOfDirectory(at:base,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])) ?? []
    var dirs=[URL]()
    for date in dates {
        guard date.lastPathComponent.range(of:"^[0-9]{4}-[0-9]{2}-[0-9]{2}$",options:.regularExpression) != nil,
              let v=try? date.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),v.isDirectory==true,v.isSymbolicLink != true else {continue}
        for project in (try? fm.contentsOfDirectory(at:date,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])) ?? [] {
            guard let p=try? project.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),p.isDirectory==true,p.isSymbolicLink != true else {continue}
            let marker=project.appendingPathComponent(".agentflow-work-status",isDirectory:true)
            if let m=try? marker.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),m.isDirectory==true,m.isSymbolicLink != true { dirs.append(marker) }
        }
    }
    return dirs
}
func readIndependentStatuses(workDirs:[URL]=[]) -> [IndependentStatus] {
    let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AgentOrb-runtime/widget/events")
    let now=Date().timeIntervalSince1970
    let fm=FileManager.default
    let files=([dir]+workDirs).flatMap { (try? fm.contentsOfDirectory(at:$0,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])) ?? [] }
    return files.filter{$0.pathExtension=="json"}.compactMap { url in
        guard let file=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]), file.isRegularFile==true,file.isSymbolicLink != true,(file.fileSize ?? 1024)<1024,
              let data=try? Data(contentsOf:url), data.count<1024,
              let e=try? JSONDecoder().decode(IndependentStatus.self,from:data),
              ["GPT","Gemini"].contains(e.provider), e.id==url.deletingPathExtension().lastPathComponent,
              now-e.timestamp<86400, e.timestamp<=now+10,
              url.deletingLastPathComponent().lastPathComponent != ".agentflow-work-status" || (e.provider=="GPT" && e.source=="work-report" && e.id.range(of:"^GPT-work-[0-9a-f]{32}$",options:.regularExpression) != nil) else {return nil}
        if e.status=="running" && now-e.timestamp>(e.source=="work-report" ? 1800:7200) {
            return IndependentStatus(id:e.id,provider:e.provider,status:"unknown",timestamp:e.timestamp,source:e.source)
        }
        return e
    }.sorted{$0.timestamp>$1.timestamp}
}
struct HandoffState: Decodable, Identifiable {
    let id: String
    let phase: String
    let timestamp: Double
    var transferAt: Double? = nil
    var transferDirection: String? = nil
    var producer: String? = nil
    var pipeline: String? = nil
    var recovered: Bool? = nil
    var running: Bool { ["gemini_working","to_gpt","gpt_reviewing","to_gemini","gemini_repairing","to_gpt_final","gpt_final_review","production_auditing"].contains(phase) }
    var transfer: Bool { ["to_gpt","to_gemini","to_gpt_final"].contains(phase) || (running && (transferAt.map{Date().timeIntervalSince1970-$0<8} ?? false)) }
    var reverse: Bool { phase=="to_gemini" || transferDirection=="up" }
    var caption: String {
        switch phase {
        case "production_recovered_ready": return "成果待审"
        case "production_auditing": return "审核"
        case "production_pass": return "通过"
        case "production_repair_requested": return "待返修"
        case "production_rejected": return "未通过"
        case "gemini_working": return "制作"
        case "to_gpt","to_gpt_final": return "交接 ↓"
        case "gpt_reviewing","gpt_final_review": return "审核"
        case "to_gemini": return "返修 ↑"
        case "gemini_repairing": return "返修"
        case "completed": return "通过"
        case "blocked": return "受阻"
        case "repair_required": return "待返修"
    case "rejected": return "未通过"
        default: return "未知"
        }
    }
    func state(_ provider: String) -> String {
        switch phase {
        case "production_recovered_ready": return provider==producer ? "artifact_ready":"queued"
        case "production_auditing": return provider==producer ? (recovered==true ? "artifact_ready":"completed"):"running"
        case "production_pass": return "completed"
        case "production_repair_requested":return provider==producer ? "queued":"repair_required"
        case "production_rejected": return provider==producer ? "queued":"rejected"
        case "gemini_working","gemini_repairing": return provider=="Gemini" ? "running":"queued"
        case "to_gpt","to_gpt_final": return provider=="Gemini" ? "completed":"queued"
        case "gpt_reviewing","gpt_final_review": return provider=="GPT" ? "running":"completed"
        case "to_gemini": return provider=="GPT" ? "rejected":"queued"
        case "completed": return "completed"
        case "rejected": return provider=="GPT" ? "rejected":"completed"
        case "blocked": return "blocked"
        default: return "unknown"
        }
    }
}
func readHandoffStates(includePastRecovery:Bool=false) -> [HandoffState] {
    let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AgentOrb-runtime/widget/handoffs")
    let now=Date().timeIntervalSince1970
    let urls=(try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:[.skipsHiddenFiles])) ?? []
    return urls.filter{$0.pathExtension=="json"}.compactMap { url in
        guard let file=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),file.isRegularFile==true,file.isSymbolicLink != true,(file.fileSize ?? 1024)<1024,
              let data=try? Data(contentsOf:url),data.count<1024,
              let e=try? JSONDecoder().decode(HandoffState.self,from:data),
              e.timestamp<=now+10, (e.phase=="production_recovered_ready" || (includePastRecovery && e.recovered==true) || now-e.timestamp < (e.phase=="production_auditing" ? 600 : (e.running ? 7200 : 600))),
              e.caption != "未知" else { return nil }
        return e
    }.sorted { $0.timestamp>$1.timestamp }
}
func handoffKey(_ h:HandoffState)->String { h.phase+"|"+String(h.timestamp) }
func newHandoffCompletions(_ before:[String:String],_ after:[HandoffState],now:Double)->Set<String> {
    Set(after.filter{["completed","production_pass"].contains($0.phase) && now-$0.timestamp>=0 && now-$0.timestamp<=90 && before[$0.id] != handoffKey($0)}.map{$0.producer=="GPT" ? "Gemini":"GPT"})
}
let endpoint = URL(string: "http://127.0.0.1:32130/api/pipelines")!
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
func localSession() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 4
    c.timeoutIntervalForResource = 6
    c.httpShouldSetCookies = false
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.connectionProxyDictionary = [kCFNetworkProxiesHTTPEnable as String: 0, kCFNetworkProxiesHTTPSEnable as String: 0, kCFNetworkProxiesSOCKSEnable as String: 0, kCFNetworkProxiesProxyAutoConfigEnable as String: 0]
    return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
}
func newIndependentCompletions(_ before: [IndependentStatus], _ after: [IndependentStatus], now: Double) -> Set<String> {
    let previous=Dictionary(before.map { ($0.id,$0.timestamp) },uniquingKeysWith:max)
    return Set(after.filter { $0.status == "completed" && now-$0.timestamp >= 0 && now-$0.timestamp < 20 && $0.timestamp > (previous[$0.id] ?? 0) }.map(\.provider))
}
func localProviderStatus(_ events: [IndependentStatus], _ name: String, now: Double) -> (String,String)? {
    let local = events.filter { $0.provider == name }
    let working = local.filter { $0.status == "running" && now-$0.timestamp < 7200 }
    if !working.isEmpty {
        let report=working.contains{$0.source=="work-report"}
        return ("running",report ? "GPT Work 主动报告 · 正在工作" : "独立本地会话 · 正在工作 \(working.count) 个")
    }
    if local.contains(where:{$0.status=="unknown" && $0.source=="work-report"}) { return ("unknown","上次 Work 报告过期，未收到结束事件") }
    guard let e=local.first, now-e.timestamp < 90 else { return nil }
    return (e.status,e.source=="work-report" ? "GPT Work 主动报告 · "+label(e.status) : e.status == "completed" ? "独立本地会话已结束（非质量验收）" : "独立本地会话状态")
}
func completionKindFor(_ pipe:Pipeline,_ job:Job)->CompletionKind {
    if pipe.mcpReviewer?.id==job.id{return job.reviewVerdict=="REPAIR_REQUIRED" ? .needsRepair:.handoff}
    if pipe.mcpProducer?.id==job.id || Set(pipe.tasks.filter{["Gemini","GPT"].contains($0.source)}.map(\.source)).count>1{return .handoff}
    return .execution
}
private func recentCreatedAt(_ value:String?,now:Date)->Bool {guard let value=value else{return false};let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime,.withFractionalSeconds];let d=f.date(from:value) ?? ISO8601DateFormatter().date(from:value);guard let d=d else{return false};let age=now.timeIntervalSince(d);return age>=0 && age<=90}
func newStageCompletions(_ before:[Pipeline],_ after:[Pipeline],now:Date=Date())->[String:CompletionKind] {
    let old=Dictionary(before.flatMap(\.tasks).map{($0.id,$0.status)},uniquingKeysWith:{first,_ in first})
    var results=[String:CompletionKind]()
    for p in after{for j in p.tasks where j.status=="completed" && old[j.id] != "completed" && ["Gemini","GPT"].contains(j.source){
        if old[j.id]==nil && !recentCreatedAt(j.createdAt ?? p.created,now:now){continue}
        let next=completionKindFor(p,j)
        if results[j.source]==nil || next.priority>(results[j.source]?.priority ?? -1){results[j.source]=next}
    }}
    return results
}
func newCompletions(_ before: [Pipeline], _ after: [Pipeline]) -> Set<String> {
    let old = Dictionary(before.flatMap(\.tasks).map { ($0.id,$0.status) },uniquingKeysWith:{first,_ in first})
    return Set(after.flatMap(\.tasks).filter { $0.status=="completed" && old[$0.id] != "completed" }.map(\.source))
}
// A direction is emitted only upon observing a new running stage whose preceding
// cross-provider stage is actually completed in the same pipeline.
func pipelineTransfer(_ before: [Pipeline], _ after: [Pipeline]) -> Bool? {
    for pipe in after where pipe.status=="running" {
        guard let previous=before.first(where:{$0.id==pipe.id}),
              let active=pipe.tasks.first(where:{$0.status=="running"}),
              let stage=active.stage,let oldTask=previous.tasks.first(where:{$0.id==active.id}),
              oldTask.status != "running" else {continue}
        let earlier=pipe.tasks.filter{($0.stage ?? Int.max)<stage && $0.status=="completed"}.sorted{($0.stage ?? -1)>($1.stage ?? -1)}
        guard let predecessor=earlier.first, predecessor.source != active.source,
              ["GPT","Gemini"].contains(predecessor.source),["GPT","Gemini"].contains(active.source) else {continue}
        return active.source=="Gemini"
    }
    return nil
}
func pipelineStageCaption(_ pipe: Pipeline?) -> String? {
    guard let pipe=pipe,!pipe.tasks.isEmpty else {return nil}
    if let job=pipe.tasks.first(where:{$0.status=="running"}),pipe.status=="running" {
        if pipe.mcpReviewer != nil {return "审核"}
        if pipe.mcpProducer != nil {return job.name.contains("返修") ? "返修":"制作"}
        if job.source=="GPT" {return "审核"}
        if job.source=="Gemini" {return (job.stage ?? 0)>0 ? "返修":"制作"}
        return "协作中"
    }
    if ["awaiting_approval","blocked","failed","paused","rate_limited"].contains(pipe.status) {return label(pipe.status)}
    return nil
}
// Read local status columns only; never read prompts, tool payloads or permissions.
struct AGActivity {
    let running:Int
    let available:Bool
    let partial:Bool
    var waiting:Set<String> = []
}
// Observed native permission card: CORTEX_STEP_TYPE_GENERIC (132),
// STEP_STATUS_WAITING (9); after user answers, status becomes RUNNING or DONE.
// This is a waiting-tool indicator, not authorization or the exact approval text.
func nativeWaitingStep(_ root:URL,id:String,stepCount:Int)->Bool? {
    guard UUID(uuidString:id) != nil,stepCount>0 else{return nil}
    let fm=FileManager.default
    let dir=root.appendingPathComponent("conversations",isDirectory:true)
    let url=dir.appendingPathComponent(id+".db")
    func regular(_ u:URL)->Bool {
        guard let v=try? u.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else{return false}
        return v.isRegularFile==true && v.isSymbolicLink != true
    }
    guard let d=try? dir.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),d.isDirectory==true,d.isSymbolicLink != true,regular(url) else{return nil}
    let wal=URL(fileURLWithPath:url.path+"-wal"),shm=URL(fileURLWithPath:url.path+"-shm")
    let hasWal=fm.fileExists(atPath:wal.path)
    if hasWal && (!regular(wal) || !regular(shm)){return nil}
    let uri=url.absoluteString+"?mode=ro"+(hasWal ? "":"&immutable=1")
    var db:OpaquePointer?
    guard sqlite3_open_v2(uri,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_URI|SQLITE_OPEN_NOMUTEX,nil)==SQLITE_OK,let db=db else{
        if let db=db{sqlite3_close(db)};return nil
    }
    defer{sqlite3_close(db)}
    sqlite3_busy_timeout(db,15)
    var stmt:OpaquePointer?
    let sql="SELECT idx,step_type,status FROM steps ORDER BY idx DESC LIMIT 1"
    guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt=stmt else{return nil}
    defer{sqlite3_finalize(stmt)}
    guard sqlite3_step(stmt)==SQLITE_ROW,Int(sqlite3_column_int(stmt,0))+1==stepCount else{return nil}
    return sqlite3_column_int(stmt,1)==132 && sqlite3_column_int(stmt,2)==9
}
func recentAGTime(_ raw:String,now:Double)->Bool {
    let normalized=raw.replacingOccurrences(of:" ",with:"T")
    let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    let f2=ISO8601DateFormatter()
    guard let d=f.date(from:normalized) ?? f2.date(from:normalized) else{return false}
    let age=now-d.timeIntervalSince1970
    return age>=(-5) && age<=300
}
func readAGActivity(previousWaiting:Set<String>=[])->AGActivity {
    let fm=FileManager.default
    let base=fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
    var runs=[String:String]()
    var waiting=Set<String>()
    var checked=0
    var available=false,partial=false
    let now=Date().timeIntervalSince1970
    for name in ["antigravity","antigravity-cli"] {
        let root=base.appendingPathComponent(name,isDirectory:true)
        let url=root.appendingPathComponent("conversation_summaries.db")
        guard fm.fileExists(atPath:url.path) else{continue}
        guard let file=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),file.isRegularFile==true,file.isSymbolicLink != true,
              let dir=try? root.resourceValues(forKeys:[.isSymbolicLinkKey]),dir.isSymbolicLink != true else{partial=true;continue}
        let wal=URL(fileURLWithPath:url.path+"-wal"),shm=URL(fileURLWithPath:url.path+"-shm")
        let hasWal=fm.fileExists(atPath:wal.path)
        if hasWal {
            guard let w=try? wal.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),w.isRegularFile==true,w.isSymbolicLink != true,
                  let h=try? shm.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),h.isRegularFile==true,h.isSymbolicLink != true else{partial=true;continue}
        }
        let uri=url.absoluteString+"?mode=ro"+(hasWal ? "":"&immutable=1")
        var db:OpaquePointer?
        guard sqlite3_open_v2(uri,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_URI|SQLITE_OPEN_NOMUTEX,nil)==SQLITE_OK,let db=db else{
            if let db=db{sqlite3_close(db)};partial=true;continue
        }
        defer{sqlite3_close(db)}
        sqlite3_busy_timeout(db,20)
        var stmt:OpaquePointer?
        let sql="SELECT conversation_id,status,killed,last_modified_time,not_fully_idle,step_count FROM conversation_summaries WHERE status <> '' ORDER BY (status='CASCADE_RUN_STATUS_RUNNING') DESC,last_modified_time DESC LIMIT 512"
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt=stmt else{partial=true;continue}
        defer{sqlite3_finalize(stmt)}
        var result=sqlite3_step(stmt)
        while result==SQLITE_ROW {
            if let id=sqlite3_column_text(stmt,0),let st=sqlite3_column_text(stmt,1) {
                let key=String(cString:id),status=String(cString:st)
                // A mirrored CLI record supersedes the desktop record for the same run.
                runs.removeValue(forKey:key)
                waiting.remove(key)
                let alive=sqlite3_column_int(stmt,2)==0 && sqlite3_column_int(stmt,4)==1
                if status=="CASCADE_RUN_STATUS_RUNNING" && sqlite3_column_int(stmt,2)==0 {
                    if let t=sqlite3_column_text(stmt,3){
                        let stamp=String(cString:t);runs[key]=stamp
                        if alive,checked<16,(recentAGTime(stamp,now:now) || previousWaiting.contains(key)) {
                            checked+=1
                            if nativeWaitingStep(root,id:key,stepCount:Int(sqlite3_column_int(stmt,5)))==true {waiting.insert(key)}
                        }
                    }else{partial=true}
                }
            }
            result=sqlite3_step(stmt)
        }
        if result==SQLITE_DONE{available=true}else{partial=true}
    }
    let fresh=runs.values.filter{recentAGTime($0,now:now)}.count
    if fresh<runs.count{partial=true}
    return AGActivity(running:fresh,available:available,partial:partial,waiting:waiting)
}
struct QuotaWindow:Codable {
    let remaining:Int
    let resetAt:Double?
}
struct QuotaSample:Codable {
    let readAt:Double
    let fiveHour:QuotaWindow?
    let weekly:QuotaWindow?
    var weeklyOnly:Bool? = nil
    var stale:Bool? = nil
    var isStale:Bool {stale == true}
    var lastReadLabel:String {Date(timeIntervalSince1970:readAt).formatted(.dateTime.hour().minute())}
    var singleWeekly:Bool { weeklyOnly == true && fiveHour == nil && nebulaRemaining(weekly) != nil }
    var lower:Int? {
        [fiveHour?.remaining,weekly?.remaining].compactMap{$0}.filter{(0...100).contains($0)}.min()
    }
    var tooltip:String {
        func show(_ w:QuotaWindow?)->String {
            guard let w=w,(0...100).contains(w.remaining) else{return "未知"}
            var text="\(w.remaining)%"
            if let reset=w.resetAt {
                let date=Date(timeIntervalSince1970:reset)
                text += "（"+date.formatted(.dateTime.month().day().hour().minute())+" 重置）"
            }
            return text
        }
        let note=isStale ? "（上次读取 "+lastReadLabel+"，待刷新）":""
        if singleWeekly {return "周："+show(weekly)+"；整环显示周额度"+note}
        return "5小时："+show(fiveHour)+"；周："+show(weekly)+"；环显示两者较小值"+note
    }
}
private let quotaCacheKey="AgentFlowVerifiedQuotaCacheV1"
private func cachedQuotas()->[String:QuotaSample] {
    guard let data=UserDefaults.standard.data(forKey:quotaCacheKey),
          let samples=try? JSONDecoder().decode([String:QuotaSample].self,from:data) else{return [:]}
    return samples.filter{["Gemini","GPT"].contains($0.key) && quotaForDisplay($0.value,now:Date().timeIntervalSince1970,failed:true) != nil}
}
private func quotaForDisplay(_ sample:QuotaSample?,now:Double,failed:Bool)->QuotaSample? {
    guard var q=sample,q.lower != nil,q.readAt<=now+5 else{return nil}
    let age=max(0,now-q.readAt)
    if failed || age>=600 {
        // Cached percentages must never survive a reset or be presented as current.
        guard age<1800,![q.fiveHour?.resetAt,q.weekly?.resetAt].compactMap({$0}).contains(where:{$0<=now}) else{return nil}
        q.stale=true
    } else {q.stale=false}
    return q
}
private func quotaRetryDelay(_ failures:Int)->Double {
    failures==0 ? 300:failures==1 ? 75:failures==2 ? 150:300
}
func readQuotaStatus(_ provider:String?=nil)->[String:QuotaSample] {
    guard integrationEnabled("quota-enabled") else{return [:]}
    let p=Process(), out=Pipe()
    p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
    p.arguments=[FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AgentOrb-runtime/widget/quota-status.py").path]+(provider.map{[$0]} ?? [])
    p.currentDirectoryURL=URL(fileURLWithPath:"/tmp")
    p.standardOutput=out;p.standardError=FileHandle.nullDevice
    do {
        try p.run()
        let bytes=out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus==0,bytes.count<16384 else{return [:]}
        return (try? JSONDecoder().decode([String:QuotaSample].self,from:bytes)) ?? [:]
    }catch{return [:]}
}
// Completion notifications are separate from the actual task status. A
// dismissed/expired badge must never hide a real pending approval or task.
enum CompletionKind:String,Equatable {
    case execution,handoff,needsRepair,verified
    var title:String{switch self{case .execution:return "执行结束";case .handoff:return "阶段完成 · 待验收";case .needsRepair:return "审核需返修";case .verified:return "验收通过"}}
    var priority:Int{switch self{case .execution:return 0;case .handoff:return 1;case .needsRepair:return 2;case .verified:return 3}}
    var color:Color{switch self{case .execution:return Color(red:79/255,green:143/255,blue:247/255);case .handoff:return Color(red:139/255,green:92/255,blue:246/255);case .needsRepair:return Color(red:245/255,green:158/255,blue:11/255);case .verified:return Color(red:16/255,green:185/255,blue:129/255)}}
    var symbol:String{switch self{case .execution:return "checkmark";case .handoff:return "clock";case .needsRepair:return "arrow.uturn.left";case .verified:return "checkmark"}}
}
private struct CompletionNotice {
    let id=UUID()
    let started:Date
    var kind:CompletionKind = .execution
    var viewed:Date?=nil
    var deadline:Date {min(started.addingTimeInterval(90),viewed?.addingTimeInterval(3) ?? .distantFuture)}
    func visible(at now:Date)->Bool {now<deadline}
    mutating func acknowledge(at now:Date) {
        guard viewed==nil,visible(at:now) else{return}
        viewed=now
    }
}
struct OrbSettings:Equatable {
    static let supported=["Gemini","GPT"]
    static let allowedSizes=[90,100,110]
    var order:[String]=OrbSettings.supported
    var dual=true
    var single="Gemini"
    var size=100
    var dockLeft=false
    var showHistory=false
    var tri=true
    var nebula=true
    mutating func normalize(){
        var seen=Set<String>();order=(order+Self.supported).filter{Self.supported.contains($0) && seen.insert($0).inserted}
        if !Self.supported.contains(single){single="Gemini"}
        if !Self.allowedSizes.contains(size){size=100}
    }
    var visible:[String]{dual ? order:[single]}
    mutating func setVisible(_ name:String,_ show:Bool){
        guard Self.supported.contains(name) else{return}
        if show && !visible.contains(name){dual=true}
        else if !show && dual{dual=false;single=order.first{$0 != name} ?? "Gemini"}
        normalize()
    }
    mutating func reverseOrder(){order.reverse();normalize()}
    var scale:CGFloat{CGFloat(Self.allowedSizes.contains(size) ? size:100)/100}
    static func load(_ defaults:UserDefaults)->OrbSettings {
        var s=OrbSettings(order:defaults.stringArray(forKey:"AgentOrbOrder") ?? supported,dual:defaults.object(forKey:"AgentFlowDualDisplay")==nil ? true:defaults.bool(forKey:"AgentFlowDualDisplay"),single:defaults.string(forKey:"AgentOrbSingleProvider") ?? "Gemini",size:defaults.object(forKey:"AgentOrbSizePercent")==nil ? 100:defaults.integer(forKey:"AgentOrbSizePercent"),dockLeft:defaults.bool(forKey:"AgentFlowDockLeft"),showHistory:defaults.bool(forKey:"AgentOrbHistoryExpanded"),tri:!defaults.bool(forKey:"AgentFlowLegacyDesign"),nebula:!defaults.bool(forKey:"AgentFlowPreferEffect16"));s.normalize();return s
    }
    func save(_ d:UserDefaults){
        var v=self;v.normalize();d.set(v.order,forKey:"AgentOrbOrder");d.set(v.dual,forKey:"AgentFlowDualDisplay");d.set(v.single,forKey:"AgentOrbSingleProvider");d.set(v.size,forKey:"AgentOrbSizePercent");d.set(v.dockLeft,forKey:"AgentFlowDockLeft");d.set(v.showHistory,forKey:"AgentOrbHistoryExpanded");d.set(!v.tri,forKey:"AgentFlowLegacyDesign");d.set(!v.nebula,forKey:"AgentFlowPreferEffect16")
    }
}
@MainActor final class Monitor: ObservableObject {
    @Published var pipelines = [Pipeline]()
    @Published var updated: Date?
    @Published var connected = false
    @Published var completedPulse = Set<String>()
    @Published var completionStarts = [String:Date]()
    @Published private var completionNotices=[String:CompletionNotice]()
    @Published var localEvents = [IndependentStatus]()
    @Published var handoff: HandoffState?
    @Published var dualDisplay = OrbSettings.load(.standard).dual
    @Published var agentOrder = OrbSettings.load(.standard).order
    @Published var singleProvider = OrbSettings.load(.standard).single
    @Published var orbSizePercent = OrbSettings.load(.standard).size
    @Published var showHistoryStats = OrbSettings.load(.standard).showHistory
    @Published var triStyle = !UserDefaults.standard.bool(forKey:"AgentFlowLegacyDesign")
    @Published var nebulaStyle = !UserDefaults.standard.bool(forKey:"AgentFlowPreferEffect16")
    @Published var highlightedAgent:String? = nil
    @Published var panelMotionOpen=true
    @Published var dockLeft=UserDefaults.standard.bool(forKey:"AgentFlowDockLeft")
    @Published var quotas=cachedQuotas()
    @Published private var quotaUnavailable:Set<String>=["Gemini","GPT"]
    @Published var agActivity=AGActivity(running:0,available:false,partial:true)
    private var lastAGCheck=Date.distantPast
    private var quotaBusy=Set<String>()
    private var lastQuotaAttempt=[String:Date]()
    private var quotaFailures=[String:Int]()
    var currentSettings:OrbSettings {
        var s=OrbSettings(order:agentOrder,dual:dualDisplay,single:singleProvider,size:orbSizePercent,dockLeft:dockLeft,showHistory:showHistoryStats,tri:triStyle,nebula:nebulaStyle);s.normalize();return s
    }
    var visibleProviders:[String]{currentSettings.visible}
    var orbScale:CGFloat{currentSettings.scale}
    func applySettings(_ value:OrbSettings){
        var v=value;v.normalize();agentOrder=v.order;dualDisplay=v.dual;singleProvider=v.single;orbSizePercent=v.size;dockLeft=v.dockLeft;showHistoryStats=v.showHistory;triStyle=v.tri;nebulaStyle=v.nebula;v.save(.standard)
    }
    func toggleHistory(){showHistoryStats.toggle();UserDefaults.standard.set(showHistoryStats,forKey:"AgentOrbHistoryExpanded")}
    func connectionEvidence(_ name:String)->String {
        if providerStatus(name).0=="auth_required"{return "需要在原应用登录"}
        if name=="Gemini" && agActivity.available && !agActivity.partial{return "本地状态可读"}
        if let q=freshQuota(name),q.lower != nil,q.isStale != true{return name=="GPT" ? "账户额度可读 · 云任务状态按报告":"账户额度可读"}
        return "连接或状态尚未核实"
    }
    func freshQuota(_ provider:String)->QuotaSample? {
        quotaForDisplay(quotas[provider],now:Date().timeIntervalSince1970,failed:quotaUnavailable.contains(provider))
    }
    func refreshQuota(force:Bool=false) {
        guard integrationEnabled("quota-enabled") else{quotas=[:];quotaUnavailable=["Gemini","GPT"];return}
        guard triStyle else{return}
        for provider in ["Gemini","GPT"] {
            let delay=quotaRetryDelay(quotaFailures[provider] ?? 0)
            guard !quotaBusy.contains(provider),force || Date().timeIntervalSince(lastQuotaAttempt[provider] ?? .distantPast)>=delay else{continue}
            quotaBusy.insert(provider);lastQuotaAttempt[provider]=Date()
            Task {
                let next=await Task.detached(priority:.utility) {readQuotaStatus(provider)}.value
                if var q=next[provider],q.lower != nil {
                    q.stale=nil;quotas[provider]=q
                    quotaUnavailable.remove(provider);quotaFailures[provider]=0
                    if let bytes=try? JSONEncoder().encode(quotas){UserDefaults.standard.set(bytes,forKey:quotaCacheKey)}
                } else {
                    quotaUnavailable.insert(provider)
                    quotaFailures[provider]=min(3,(quotaFailures[provider] ?? 0)+1)
                }
                quotaBusy.remove(provider)
            }
        }
    }
    @Published var recoveredPipelineIDs=Set<String>()
    @Published var pipelineTransferUntil=Date.distantPast
    @Published var pipelineTransferReverse=false
    @Published var pipelineCompletedUntil=Date.distantPast
    private var localInitialized = false
    private var seenHandoffs=[String:String]()
    private var pulseGeneration = [String:UUID]()
    private var busy = false
    private var lastRemoteAttempt = Date.distantPast
    private var lastReportScan=Date.distantPast
    private var reportDirectories=[URL]()
    private let session = localSession()
    func refresh() {
        refreshQuota()
        if Date().timeIntervalSince(lastAGCheck)>=2 {
            agActivity=integrationEnabled("ag-status-enabled") ? readAGActivity(previousWaiting:agActivity.waiting):AGActivity(running:0,available:false,partial:true)
            lastAGCheck=Date()
        }
        if Date().timeIntervalSince(lastReportScan)>=15 {
            reportDirectories=integrationEnabled("work-marker-scan-enabled") ? discoverWorkReportDirectories():[]
            lastReportScan=Date()
        }
        let observed=readIndependentStatuses(workDirs:reportDirectories)
        let states=integrationEnabled("collaboration-enabled") ? readHandoffStates(includePastRecovery:true):[]
        let recovered=Set(states.compactMap{h -> String? in
            guard h.recovered==true,h.id.hasPrefix("production-"),let p=h.pipeline,p.range(of:"^p_[A-Za-z0-9_]+$",options:.regularExpression) != nil,["production_recovered_ready","production_auditing","production_pass","production_repair_requested","production_rejected"].contains(h.phase) else{return nil}
            return p
        })
        if recovered != recoveredPipelineIDs {recoveredPipelineIDs=recovered}
        let nextHandoff=states.first(where:{h in h.phase=="production_recovered_ready" || Date().timeIntervalSince1970-h.timestamp < (h.phase=="production_auditing" ? 600 : (h.running ? 7200 : 600))})
        let nowHandoff=Date().timeIntervalSince1970
        if localInitialized {
            for source in newHandoffCompletions(seenHandoffs,states,now:nowHandoff) {flash(source,kind:.verified)}
            for h in states where h.phase=="production_repair_requested" && nowHandoff-h.timestamp>=0 && nowHandoff-h.timestamp<=90 && seenHandoffs[h.id] != handoffKey(h){flash(h.producer=="GPT" ? "Gemini":"GPT",kind:.needsRepair)}
            if let n=nextHandoff,seenHandoffs[n.id] != handoffKey(n),n.recovered != true,
               nowHandoff-n.timestamp<8, (["to_gpt","to_gpt_final"].contains(n.phase) || n.transferDirection=="down") {flash("Gemini",kind:.handoff)}
        }
        seenHandoffs=Dictionary(states.map{($0.id,handoffKey($0))},uniquingKeysWith:{first,_ in first})
        handoff=nextHandoff
        if localInitialized {
            for source in newIndependentCompletions(localEvents,observed,now:Date().timeIntervalSince1970) { flash(source) }
        }
        localEvents=observed
        localInitialized=true
        guard integrationEnabled("collaboration-enabled") else { connected=false; pipelines=[]; updated=nil; return }
        guard !busy, Date().timeIntervalSince(lastRemoteAttempt)>=4 else { return }
        lastRemoteAttempt=Date()
        busy = true
        Task {
            defer { busy = false }
            do {
                let (data, response) = try await session.data(from: endpoint)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
                let next = try JSONDecoder().decode([Pipeline].self, from: data)
                if updated != nil {
                    for (source,kind) in newStageCompletions(pipelines,next) {flash(source,kind:kind)}
                    if let reverse=pipelineTransfer(pipelines,next) {
                        pipelineTransferReverse=reverse
                        pipelineTransferUntil=Date().addingTimeInterval(8)
                    }
                    if next.contains(where:{p in p.status=="completed" && pipelines.contains(where:{$0.id==p.id && $0.status != "completed"})}) {
                        pipelineCompletedUntil=Date().addingTimeInterval(12)
                    }
                }
                pipelines = next
                connected = true
                updated = Date()
            } catch {
                connected = false
            }
        }
    }
    func completionKind(_ source:String)->CompletionKind? {guard let n=completionNotices[source],n.visible(at:Date()) else{return nil};return n.kind}
    func showsCompletion(_ source:String)->Bool {
        completionNotices[source]?.visible(at:Date()) == true
    }
    func acknowledgeCompletion(_ source:String) {
        guard var n=completionNotices[source],n.viewed==nil,n.visible(at:Date()) else{return}
        n.acknowledge(at:Date());completionNotices[source]=n
        scheduleNoticeExpiry(source,n)
    }
    private func scheduleNoticeExpiry(_ source:String,_ notice:CompletionNotice) {
        let delay=max(0,notice.deadline.timeIntervalSinceNow)
        Task {
            try? await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))
            guard let current=completionNotices[source],current.id==notice.id,!current.visible(at:Date()) else{return}
            withAnimation(.easeOut(duration:0.35)){completionNotices.removeValue(forKey:source)}
        }
    }
    private func flash(_ source:String,kind:CompletionKind = .execution) {
        let now=Date()
        // Multiple sources can report the same transition; a lower-priority raw event
        // must not replace a fresh actual review or final verdict.
        if let old=completionNotices[source],now.timeIntervalSince(old.started)<8,old.kind.priority>kind.priority{return}
        let notice=CompletionNotice(started:now,kind:kind)
        completionNotices[source]=notice;scheduleNoticeExpiry(source,notice)
        if highlightedAgent==source {acknowledgeCompletion(source)}
        if kind != .verified {completedPulse.remove(source);completionStarts.removeValue(forKey:source);pulseGeneration.removeValue(forKey:source);return}
        let token=UUID();pulseGeneration[source]=token
        completedPulse.insert(source);completionStarts[source]=now
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if pulseGeneration[source]==token {completedPulse.remove(source);completionStarts.removeValue(forKey:source);pulseGeneration.removeValue(forKey:source)}
        }
    }
    // Remote view is fresh only for a bounded interval. In-memory tests may supply no timestamp.
    var flowFresh:Bool {connected && (updated.map{Date().timeIntervalSince($0)<15} ?? true)}
    var activeHandoffCount:Int {
        guard flowFresh else{return 0}
        return pipelines.filter{p in p.isExecuting && (p.mcpHandoff != nil || Set(p.tasks.filter{["Gemini","GPT"].contains($0.source)}.map(\.source)).count==2)}.count
    }
    func workload(_ name:String)->(running:Int,waiting:Int,queued:Int) {
        guard flowFresh else{return (0,0,0)}
        let jobs=pipelines.filter{$0.isActive}.flatMap(\.tasks).filter{$0.source==name}
        return (jobs.filter{$0.status=="running"}.count,jobs.filter{$0.status=="awaiting_approval" || (["running","queued"].contains($0.status) && ($0.pendingQuestions ?? 0)>0)}.count,jobs.filter{$0.status=="queued" && ($0.pendingQuestions ?? 0)==0}.count)
    }
    func recentTaskMetric(_ name:String)->String? {
        guard flowFresh else{return nil}
        let jobs=pipelines.sorted{($0.created ?? "")>($1.created ?? "")}.flatMap{p in p.tasks.reversed().filter{$0.source==name && ["completed","failed"].contains($0.status)}}
        guard let j=jobs.first else{return nil}
        var items=[String]()
        if let duration=j.duration,duration.range(of:"^[0-9.]+[smh]( [0-9.]+[smh])?$",options:.regularExpression) != nil {items.append(duration)}
        if let tokens=j.tokens,tokens>0 {items.append(tokens.formatted()+" Token")}
        if items.isEmpty{return "最近任务 · 用量未报告"}
        return (j.status=="failed" ? "最近失败任务报告 · ":"最近任务报告 · ")+items.joined(separator:" / ")
    }
    func providerStatus(_ name:String) -> (String,String) {
        let jobs=(self.active?.tasks ?? []).filter{$0.source==name}.sorted{($0.stage ?? 0)<($1.stage ?? 0)}
        let local=localProviderStatus(self.localEvents,name,now:Date().timeIntervalSince1970)
        if self.flowFresh,let j=self.pipelines.filter({$0.isExecuting}).flatMap(\.tasks).first(where:{$0.source==name && ($0.status=="awaiting_approval" || (["running","queued"].contains($0.status) && ($0.pendingQuestions ?? 0)>0))}) {
            return ("awaiting_approval",j.name)
        }
        if name=="Gemini",!self.agActivity.waiting.isEmpty {
            return ("awaiting_approval","Antigravity 检测到等待中的工具步骤 · \(self.agActivity.waiting.count) 个；请在原应用确认")
        }
        if name=="Gemini",self.agActivity.running>0 {
            return ("running","Antigravity 本地运行状态 · \(self.agActivity.running) 个活跃任务")
        }
        if self.flowFresh,let j=self.pipelines.filter({["running","awaiting_approval"].contains($0.status)}).flatMap(\.tasks).first(where:{$0.source==name && $0.status=="running"}) {return ("running",j.name)}
        if let local=local,local.0=="running" {return local}
        if let h=self.handoff,h.phase=="production_auditing",h.state(name)=="running",Date().timeIntervalSince1970-h.timestamp<600 {return ("running","已报告的协作阶段 · "+h.caption)}
        if let h=self.handoff,h.phase=="production_recovered_ready",!["running","awaiting_approval","blocked","failed"].contains(self.active?.status ?? "") {return (h.state(name),"已有成果，原执行超时 · 待独立审核")}
        if let h=self.handoff, h.running,self.active?.status != "running" {
            return (h.state(name),"已报告的协作阶段 · "+h.caption)
        }
        if let local=local, local.0=="running" { return local }
        if let h=self.handoff,h.phase=="production_pass",Date().timeIntervalSince1970-h.timestamp<90,h.timestamp >= (self.localEvents.filter{$0.provider==name}.map(\.timestamp).max() ?? 0) {return ("completed","已报告的协作阶段 · 上一交付审核通过")}
        if self.flowFresh,let p=self.active,let reviewer=p.mcpHandoff,
           ["running","awaiting_approval"].contains(p.status),reviewer.source != name {
            return ("queued","已交接给 "+(reviewer.source=="Gemini" ? "Antigravity":"GPT")+(p.mcpProducer != nil ? " 制作 · 等待成果":" 独立审核 · 等待结果"))
        }
        if self.flowFresh,self.active?.status=="paused",!jobs.isEmpty {return ("paused",self.active?.name ?? "已停止")}
        if self.flowFresh,let j=jobs.first(where:{["running","awaiting_approval","blocked","failed","auth_required","rate_limited"].contains($0.status)}) { return (j.status,j.name) }
        if let h=self.handoff, !h.running, Date().timeIntervalSince1970-h.timestamp<90, h.timestamp >= (self.localEvents.filter{$0.provider==name}.map(\.timestamp).max() ?? 0), (self.active?.status != "running" || h.phase=="production_pass") {
            return (h.state(name),"已报告的协作阶段 · "+h.caption)
        }
        if let local=local { return local }
        if name=="Gemini",self.agActivity.available && !self.agActivity.partial {
            return ("queued","Antigravity 本地状态已核验；暂无运行中任务")
        }
        if !self.flowFresh { return ("unknown","AgentFlow 状态不可用或已过期") }
        if self.active?.status=="completed" { return ("unobserved","未收到新的状态事件；不代表云端任务没有运行") }
        if let j=jobs.last(where:{$0.status=="completed"}) { return (j.status,j.name) }
        if let j=jobs.first(where:{$0.status=="queued"}) { return (j.status,j.name) }
        return (jobs.last?.status ?? "queued",jobs.last?.name ?? "等待任务")
    }
    var collaborationMode:CrescentFlow {
        if flowFresh,activeHandoffCount>1 {return .none}
        if let h=handoff,h.phase=="production_auditing",Date().timeIntervalSince1970-h.timestamp<600 {
            let age=Date().timeIntervalSince1970-(h.transferAt ?? h.timestamp)
            return h.transfer && age>=(-5) && age<8 ? (h.reverse ? .up:.down):.resting
        }
        let cross=flowFresh ? pipelines.first(where:{p in
            ["running","awaiting_approval"].contains(p.status) &&
            Set(p.tasks.filter{["Gemini","GPT"].contains($0.source)}.map(\.source)).count==2
        }):nil
        if let cross=cross {
            let workers=Set(cross.tasks.filter{$0.status=="running"}.map(\.source))
            if workers.contains("GPT") && workers.contains("Gemini"){return .both}
            if Date()<pipelineTransferUntil{return pipelineTransferReverse ? .up:.down}
            return .resting
        }
        if flowFresh,let review=pipelines.first(where:{p in
            ["running","awaiting_approval"].contains(p.status) && p.mcpHandoff != nil
        }),let reviewer=review.mcpHandoff {
            // Pulse the direction of an ongoing, verified handoff. The sender is waiting,
            // not falsely marked as another running model. No pulse for independent jobs.
            if reviewer.status=="running" {return reviewer.source=="Gemini" ? .up:.down}
            return .resting
        }
        if let h=handoff,h.running {
            let age=Date().timeIntervalSince1970-(h.transferAt ?? h.timestamp)
            return h.transfer && age>=(-5) && age<8 ? (h.reverse ? .up:.down):.resting
        }
        return .none
    }
    var active: Pipeline? {
        let priority = ["running":0,"awaiting_approval":1,"blocked":2,"paused":3,"queued":4,"failed":5,"completed":6]
        // Archived tasks are omitted by the official list API. Empty historical pipelines cannot be active work.
        return pipelines.filter{!$0.tasks.isEmpty && !(recoveredPipelineIDs.contains($0.id) && ["blocked","failed"].contains($0.status))}.sorted {
            let a = priority[$0.status] ?? 9
            let b = priority[$1.status] ?? 9
            if a != b { return a < b }
            return ($0.created ?? "") > ($1.created ?? "")
        }.first
    }
}
func label(_ status: String) -> String {
    switch status {
    case "running": return "进行中"
    case "thinking": return "思考中"
    case "completed": return "完成"
    case "skipped": return "跳过"
    case "artifact_ready": return "成果待审"
    case "queued": return "待执行"
    case "awaiting_approval": return "待确认"
    case "auth_required": return "待登录"
    case "rate_limited": return "额度用完"
    case "blocked": return "受阻"
    case "failed": return "失败"
    case "rejected": return "未通过"
    case "paused": return "已停止"
    case "unknown": return "状态未知"
    case "unobserved": return "未报告"
    default: return status
    }
}
private enum StatusHue {case neutral,working,success,attention,error}
private func statusHue(_ s:String)->StatusHue {
 if ["running","thinking"].contains(s){return .working}
 if s=="completed"{return .success}
 if ["failed","rejected"].contains(s){return .error}
 if ["blocked","auth_required","artifact_ready","awaiting_approval","rate_limited","repair_required"].contains(s){return .attention}
 return .neutral
}
func tone(_ s:String)->Color {
 switch statusHue(s){
 case .working:return .cyan
 case .success:return Color(red:16/255,green:185/255,blue:129/255)
 case .attention:return Color(red:245/255,green:158/255,blue:11/255)
 case .error:return Color(red:239/255,green:68/255,blue:68/255)
 case .neutral:return .secondary
 }
}
private func readableTone(_ s:String,scheme:ColorScheme)->Color {
 guard scheme == .light else{return tone(s)}
 switch statusHue(s){
 case .attention:return Color(red:0.66,green:0.33,blue:0.02)
 case .error:return Color(red:0.70,green:0.10,blue:0.10)
 case .success:return Color(red:0.02,green:0.45,blue:0.29)
 default:return tone(s)
 }
}
private struct ApprovalDetail:Decodable,Equatable {
    let id:String
    let name:String
    let status:String
    let model:String?
    let approval:String?
    let pendingQuestions:Int?
    let input:String?
    var canApprove:Bool {
        status=="awaiting_approval" && approval=="manual" && pendingQuestions==0 && input != nil &&
        id.range(of:"^[A-Za-z0-9_-]{1,128}$",options:.regularExpression) != nil
    }
}
private struct ApprovalPipelineIdentity:Decodable {let id:String;let status:String;var canOfferApproval:Bool{["running","awaiting_approval"].contains(status)}}
private struct ApprovalCandidate:Identifiable {
    let pipeline:Pipeline
    let job:Job
    var id:String {job.id}
}
@MainActor private extension Monitor {
    var pendingApprovals:[ApprovalCandidate] {
        guard connected,let u=updated,Date().timeIntervalSince(u)<15 else{return []}
        return pipelines.filter{$0.canOfferApproval}.flatMap{p in p.tasks.filter{$0.status=="awaiting_approval"}.map{ApprovalCandidate(pipeline:p,job:$0)}}
    }
    func fetchApproval(_ candidate:ApprovalCandidate) async throws -> ApprovalDetail {
        guard integrationEnabled("collaboration-enabled"),flowFresh,pipelines.contains(where:{$0.id==candidate.pipeline.id && $0.canOfferApproval && $0.tasks.contains(where:{$0.id==candidate.job.id && $0.status=="awaiting_approval"})}), candidate.pipeline.id.range(of:"^[A-Za-z0-9_-]{1,128}$",options:.regularExpression) != nil,
              candidate.job.id.range(of:"^[A-Za-z0-9_-]{1,128}$",options:.regularExpression) != nil else{throw URLError(.badURL)}
        let pipelineURL=endpoint.appendingPathComponent(candidate.pipeline.id)
        let (pipeData,pipeResponse)=try await session.data(from:pipelineURL)
        guard let http=pipeResponse as? HTTPURLResponse,http.statusCode==200,pipeData.count<16_000_000,
              let p=try? JSONDecoder().decode(ApprovalPipelineIdentity.self,from:pipeData),p.id==candidate.pipeline.id,p.canOfferApproval else{throw URLError(.resourceUnavailable)}
        let url=pipelineURL.appendingPathComponent("tasks")
        let (data,res)=try await session.data(from:url)
        guard let http=res as? HTTPURLResponse,http.statusCode==200,data.count<16_000_000,
              let detail=try JSONDecoder().decode([ApprovalDetail].self,from:data).first(where:{$0.id==candidate.job.id}),detail.canApprove,
              detail.name==candidate.job.name,detail.model==candidate.job.model else {throw URLError(.resourceUnavailable)}
        return detail
    }
    func sendApproval(_ candidate:ApprovalCandidate,reviewed:ApprovalDetail) async throws {
        // Recheck exact identity, scope, state and pending permissions immediately before the only POST.
        guard reviewed.canApprove,try await fetchApproval(candidate)==reviewed else{throw URLError(.resourceUnavailable)}
        let url=URL(string:"http://127.0.0.1:32130/api/tasks")!.appendingPathComponent(reviewed.id).appendingPathComponent("approve")
        var req=URLRequest(url:url);req.httpMethod="POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type");req.httpBody=Data("{}".utf8)
        let (data,res)=try await session.data(for:req)
        guard let http=res as? HTTPURLResponse,(200..<300).contains(http.statusCode),
              let reply=try? JSONDecoder().decode(ApprovalDetail.self,from:data),reply.id==reviewed.id,
              reply.status != "awaiting_approval" else{throw URLError(.badServerResponse)}
    }
}
struct StatusCard: View {
    let job: Job
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(job.source == "Gemini" ? Color.purple : Color.green).frame(width: 7,height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.source).font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                Text(job.name).font(.system(size: 12,weight:.medium)).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 5)
            if job.status == "running" {
                ProgressView().controlSize(.small).scaleEffect(0.65).frame(width: 15,height: 15)
            }
            Text(label(job.status))
                .font(.system(size: 11,weight:.medium))
                .foregroundColor(tone(job.status))
                .lineLimit(1)
        }
        .padding(.horizontal,9)
        .padding(.vertical,7)
        .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:8))
    }
}
private final class PanelReviewState:ObservableObject {
    @Published var review:ApprovalDetail?
    @Published var selected:ApprovalCandidate?
    @Published var working=false
    @Published var feedback=""
    var requestID:UUID?
    var submitting=false
    func dismiss(){requestID=nil;review=nil;selected=nil;feedback="";if !submitting{working=false}}
}
@MainActor private struct MonitorView: View {
    @ObservedObject var model: Monitor
    let close:()->Void
    var pointerInside:((Bool)->Void)? = nil
    var holdOpen:((Bool)->Void)? = nil
    var cardHover:((String,Bool)->Void)? = nil
    var openSettings:(()->Void)? = nil
    var preview:Bool=false
    @ObservedObject var state=PanelReviewState()
    private var review:ApprovalDetail? {get {state.review} nonmutating set{state.review=newValue}}
    private var selected:ApprovalCandidate? {get {state.selected} nonmutating set{state.selected=newValue}}
    private var working:Bool {get {state.working} nonmutating set{state.working=newValue}}
    private var feedback:String {get {state.feedback} nonmutating set{state.feedback=newValue}}
    @Environment(\.colorScheme) private var scheme
    private let panelWidth:CGFloat=336
    private func brand(_ name:String)->Color {
        name=="Gemini" ? Color(red:79/255,green:143/255,blue:247/255):Color(red:16/255,green:185/255,blue:129/255)
    }
    private func weekly(_ name:String)->Color {
        name=="Gemini" ? Color(red:139/255,green:92/255,blue:246/255):Color(red:52/255,green:211/255,blue:153/255)
    }
    private func resetLabel(_ w:QuotaWindow?)->String {
        guard let t=w?.resetAt else{return "重置未知"}
        let date=Date(timeIntervalSince1970:t)
        return date.formatted(.dateTime.month().day().hour().minute())+" 重置"
    }
    private func quotaRow(_ title:String,_ w:QuotaWindow?,_ color:Color,_ height:CGFloat)->some View {
        let n=nebulaRemaining(w)
        let tint=(n.map{$0<=10} ?? false) ? Color.red:((n.map{$0<=20} ?? false) ? Color.orange:color)
        return VStack(spacing:4) {
            HStack{
                Text(title).font(.system(size:11))
                Spacer()
                Text(resetLabel(w)).font(.system(size:10)).foregroundStyle(.secondary)
                Text(n.map{"\($0)%"} ?? "未知").font(.system(size:12,weight:.bold,design:.monospaced)).foregroundStyle(n==nil ? Color.secondary:tint)
            }
            GeometryReader{g in
                ZStack(alignment:.leading){
                    Capsule().fill(Color.secondary.opacity(0.22))
                    Capsule().fill(n==nil ? Color.clear:tint).frame(width:g.size.width*CGFloat(n ?? 0)/100)
                        .animation(.easeInOut(duration:0.4),value:n)
                }
            }.frame(height:height)
        }
    }
    private func openDashboard(){guard integrationEnabled("collaboration-enabled") else{return};NSWorkspace.shared.open(URL(string:"http://127.0.0.1:32130/")!)}
    private func request(_ c:ApprovalCandidate) {
        guard !working,!preview else{return}
        holdOpen?(true)
        let ticket=UUID();state.requestID=ticket;working=true;feedback=""
        Task {
            defer{if state.requestID==ticket {working=false}}
            do {
                let d=try await model.fetchApproval(c)
                guard state.requestID==ticket else{return}
                selected=c;review=d
            } catch {
                guard state.requestID==ticket else{return}
                feedback="审批已变化或需要在原面板处理，请打开完整面板。";model.refresh();holdOpen?(false)
            }
        }
    }
    private func submit() {
        guard let c=selected,let d=review,!working,!preview else{return}
        let ticket=UUID();state.requestID=ticket;state.submitting=true;working=true;review=nil;selected=nil
        holdOpen?(true)
        Task {
            defer{state.submitting=false;working=false;holdOpen?(false);model.refresh()}
            do {
                try await model.sendApproval(c,reviewed:d)
                if state.requestID==ticket {feedback="AgentFlow 已接受批准，等待真实状态更新。"}
            } catch {
                if state.requestID==ticket {feedback="未能确认批准结果。请先查看完整面板，勿重复点击。"}
            }
        }
    }
    private func cancelReview(){state.dismiss();holdOpen?(false)}
    private func card(_ name:String)->some View {
        let status=model.providerStatus(name),q=model.freshQuota(name)
        let c=brand(name),w=weekly(name)
        let highlighted=model.highlightedAgent==name
        let pending=model.pendingApprovals.filter{$0.job.source==name}
        let toolPending=model.flowFresh && model.pipelines.filter{$0.isExecuting}.flatMap(\.tasks).contains{$0.source==name && ["running","queued","awaiting_approval"].contains($0.status) && ($0.pendingQuestions ?? 0)>0}
        let workload=model.workload(name)
        let notice:[String]=["running","thinking","awaiting_approval","failed","blocked","auth_required","rate_limited","rejected","repair_required"].contains(status.0) ? [] : (model.completionKind(name).map{[$0.title]} ?? [])
        let statusColor=status.0=="running" || status.0=="thinking" ? c:(!notice.isEmpty ? (model.completionKind(name)?.color ?? .secondary):readableTone(status.0,scheme:scheme))
        return ZStack {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:7) {
                ZStack{Circle().fill(c.opacity(0.19));Circle().strokeBorder(c.opacity(0.45),lineWidth:0.75);NebulaGlyph(gemini:name=="Gemini")}
                    .frame(width:22,height:22)
                Text(name=="Gemini" ? "Antigravity":name).font(.system(size:13,weight:.semibold))
                Spacer()
                Circle().fill(statusColor).frame(width:6,height:6)
                Text(notice.first ?? label(status.0)).font(.system(size:11,weight:.medium)).foregroundStyle(statusColor).lineLimit(1)
            }
            Text(notice.isEmpty ? status.1 : (model.completionKind(name) == .verified ? "已收到最终验收通过的实际记录" : model.completionKind(name) == .needsRepair ? "审核意见已返回，仍需返修" : "本阶段已结束，不代表最终验收通过")).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail)
            if workload.running+workload.waiting+workload.queued>1 || workload.queued>0 {Text("AgentFlow · \(workload.running) 执行 / \(workload.waiting) 待确认 / \(workload.queued) 排队").font(.system(size:10)).foregroundStyle(.secondary)}
            if let q=q,q.isStale {
                Text("上次读取 "+q.lastReadLabel+" · 待刷新").font(.system(size:10)).foregroundStyle(.orange)
            } else if q==nil {
                Text(integrationEnabled("quota-enabled") ? "额度暂不可读 · 自动重试":"额度未连接").font(.system(size:10)).foregroundStyle(.secondary)
            }
            if q?.singleWeekly != true {quotaRow("5h 剩余额度",q?.fiveHour,c,5).opacity(q?.isStale == true ? 0.58:1)}
            quotaRow("周剩余额度",q?.weekly,w,4).opacity(q?.isStale == true ? 0.58:1)
            ForEach(pending){item in
                if item.job.approval=="manual",item.job.pendingQuestions==0 {
                    Button {request(item)} label:{
                        HStack(spacing:5){Image(systemName:"checkmark.shield");Text("批准继续 · "+item.job.name).lineLimit(1)}
                            .font(.system(size:11,weight:.semibold)).padding(.vertical,5).padding(.horizontal,8)
                    }.buttonStyle(.plain).background(Color.orange,in:RoundedRectangle(cornerRadius:7)).foregroundStyle(.black).disabled(working || preview)
                } else {
                    Button("前往原面板查看审批") {openDashboard()}.buttonStyle(.borderless).foregroundStyle(.orange).disabled(preview)
                }
            }
            if toolPending {
                Text("请在原 Agent 应用查看权限请求。").font(.system(size:10)).foregroundStyle(.orange)
            }
            if status.0=="awaiting_approval" && pending.isEmpty && !toolPending {
                Text("请在发起请求的原应用确认。").font(.system(size:10)).foregroundStyle(.orange)
            }
        }
        .padding(9)
        .background(highlighted ? c.opacity(0.14):Color.secondary.opacity(0.075),in:RoundedRectangle(cornerRadius:11))
        .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(highlighted ? c.opacity(0.95):Color.secondary.opacity(0.17),lineWidth:highlighted ? 1.1:0.8))
        .offset(x:highlighted ? (model.dockLeft ? 3:-3):0)
        .animation(.easeInOut(duration:0.20),value:highlighted)
        }
        .contentShape(Rectangle())
        .onHover {entered in if !preview {cardHover?(name,entered)}}
    }
    private var cardStack:some View {
        VStack(spacing:8) {
            if model.activeHandoffCount>1 {Text("多个协作任务 · 不混合连线").font(.system(size:10,weight:.semibold)).foregroundStyle(.orange)}
            if model.collaborationMode != .none {
                HStack(spacing:6){
                    Circle().fill(LinearGradient(colors:[.purple,.white,.mint],startPoint:.topLeading,endPoint:.bottomTrailing)).frame(width:7,height:7)
                    Text("协作中 · Antigravity "+model.collaborationMode.symbol+" GPT").font(.system(size:10,weight:.semibold))
                    Spacer()
                }.foregroundStyle(scheme == .dark ? Color.white.opacity(0.88):Color(red:0.16,green:0.22,blue:0.35)).padding(7)
                    .background(LinearGradient(colors:[Color.indigo.opacity(0.22),Color.mint.opacity(0.12)],startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:7))
            }
            if let p=model.active,model.flowFresh,p.status != "completed" {
                HStack{Text(p.name).font(.system(size:11,weight:.medium)).lineLimit(1);Spacer();Text(label(p.status)).font(.system(size:10)).foregroundStyle(readableTone(p.status,scheme:scheme))}.padding(.horizontal,3)
            }
            ForEach(model.visibleProviders,id:\.self){name in card(name)}
            ForEach(OrbSettings.supported.filter{!model.visibleProviders.contains($0) && ["awaiting_approval","auth_required","rate_limited"].contains(model.providerStatus($0).0)},id:\.self){name in Text((name=="Gemini" ? "Antigravity":"GPT")+" 已隐藏 · "+label(model.providerStatus(name).0)+"（设置中显示）").font(.system(size:10)).foregroundStyle(readableTone(model.providerStatus(name).0,scheme:scheme)).lineLimit(2)}
            Button {model.toggleHistory()} label:{
                HStack{Text("最近任务统计").font(.system(size:11,weight:.medium));Spacer();Image(systemName:model.showHistoryStats ? "chevron.up":"chevron.down").font(.system(size:10,weight:.semibold))}
                    .padding(.vertical,4).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(preview)
            if model.showHistoryStats {
                VStack(alignment:.leading,spacing:5){
                    ForEach(model.visibleProviders,id:\.self){name in
                        Text((name=="Gemini" ? "Antigravity":"GPT")+" · "+(model.recentTaskMetric(name) ?? "暂无可靠用量记录")).font(.system(size:10,design:.monospaced)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text("任务报告 Token 不等同订阅额度扣减。").font(.system(size:10)).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(7).background(Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:7))
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:7){
                Text(model.visibleProviders.count==2 ? "协作监控 · 双额度":"协作监控 · 单 Agent").font(.system(size:13,weight:.semibold)).lineLimit(1)
                Spacer()
                Circle().fill(model.flowFresh ? Color.green:Color.orange).frame(width:6,height:6)
                Text(model.flowFresh ? "实时":(integrationEnabled("collaboration-enabled") ? "状态未知":"独立模式")).font(.system(size:10)).foregroundStyle(.secondary)
                Button {model.refreshQuota(force:true);model.refresh()} label:{Image(systemName:"arrow.clockwise").font(.system(size:11,weight:.semibold))}
                    .buttonStyle(.plain).help("刷新账户额度").disabled(preview)
                Button{openSettings?()} label:{Image(systemName:"gearshape").font(.system(size:12,weight:.semibold))}.buttonStyle(.plain).help("浮球设置").disabled(preview || working || review != nil)
                Button(action:{cancelReview();close()}){Image(systemName:"xmark").font(.system(size:10,weight:.semibold))}.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Divider()
            if let d=review {
                VStack(alignment:.leading,spacing:8) {
                    Text("确认后继续执行").font(.system(size:14,weight:.semibold)).foregroundStyle(.orange)
                    Text(d.name).font(.system(size:12,weight:.semibold))
                    if let m=d.model{Text(m).font(.system(size:10)).foregroundStyle(.secondary)}
                    ScrollView{Text(d.input ?? "").font(.system(size:11)).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)}
                        .frame(maxHeight:190)
                    Text("仅批准此 AgentFlow 任务；不批准系统权限或外部操作。").font(.system(size:10)).foregroundStyle(.secondary)
                    HStack{Button("取消"){cancelReview()};Spacer();Button("确认批准此任务"){submit()}.tint(.orange).buttonStyle(.borderedProminent).disabled(working)}
                }
            } else {
                if preview {cardStack;Spacer(minLength:0)}
                else {ScrollView{cardStack}.scrollIndicators(.hidden)}
            }
            if !feedback.isEmpty{Text(feedback).font(.system(size:10)).foregroundStyle(.orange).lineLimit(2)}
            HStack {
                Button("完整面板 ↗"){openDashboard()}.buttonStyle(.plain).font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary).disabled(preview || !integrationEnabled("collaboration-enabled"))
                Spacer()
                Text("浮球 1.3.0 · 监控不耗额").font(.system(size:10)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width:panelWidth,height:preview ? 460:368,alignment:.topLeading)
        .background((scheme == .dark ? Color(red:15/255,green:21/255,blue:36/255).opacity(0.88):Color.white.opacity(0.92)),in:RoundedRectangle(cornerRadius:16))
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
        .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.secondary.opacity(0.24),lineWidth:1))
        .scaleEffect(model.panelMotionOpen ? 1:0.96,anchor:model.dockLeft ? .leading:.trailing)
        .animation(.timingCurve(0.22,1,0.36,1,duration:0.24),value:model.panelMotionOpen)
        .contentShape(Rectangle())
        .onHover{pointerInside?($0)}
        .onAppear {if !preview{model.refresh()}}
        .onExitCommand {cancelReview();close()}
    }
}
struct LinkGlow: View {
    let active: Bool
    let reverse: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/25.0, paused: !active)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.25)/1.25
            let y = (reverse ? 1-phase : phase) * 24
            ZStack {
                Capsule()
                    .fill(LinearGradient(colors:[Color(red:0.55,green:0.38,blue:0.95).opacity(active ? 0.9 : 0.45),Color(red:0.20,green:0.82,blue:0.65).opacity(active ? 0.95 : 0.4)],startPoint:.top,endPoint:.bottom))
                    .frame(width:2,height:26)
                if active {
                    Circle().fill(.white).frame(width:5,height:5)
                        .shadow(color:.cyan.opacity(0.9),radius:4)
                        .offset(y:y-12)
                }
            }
            .frame(width:16,height:26)
        }
    }
}
// Final HTML: 50px visual arc diameter, 12px visual gap, no state-text strip.
func orbPanelSize(tri:Bool,nebula:Bool,dual:Bool)->CGSize {
    if tri && nebula {return CGSize(width:dual ? 82:66,height:dual ? 128:66)}
    return CGSize(width:tri ? 84:62,height:tri ? (dual ? 216:128):(dual ? 164:106))
}
// Horizontal docking is display-relative: flush window, compact art inset preserved.
private let orbEdgeInset:CGFloat=0
private let orbVerticalInset:CGFloat=1
private let compactOrbEdgeShift:CGFloat=3
private func dockSide(_ frame:CGRect,_ screen:CGRect,currentLeft:Bool)->Bool {
    let delta=frame.midX-screen.midX
    if abs(delta)<12{return currentLeft}
    return delta<0
}
private func dockFrame(_ frame:CGRect,_ screen:CGRect,left:Bool)->CGRect {
    let x=left ? screen.minX+orbEdgeInset:screen.maxX-frame.width-orbEdgeInset
    let y=max(screen.minY+orbVerticalInset,min(screen.maxY-frame.height-orbVerticalInset,frame.minY))
    return CGRect(origin:CGPoint(x:x,y:y),size:frame.size)
}
private struct DetailPlacement {
    let origin:CGPoint
    let onRight:Bool
    var entryX:CGFloat {origin.x+(onRight ? -10:10)}
}
private func panelPlacement(orb:CGRect,screen:CGRect,left:Bool)->DetailPlacement {
    let width:CGFloat=336,height:CGFloat=368,gap:CGFloat=12,margin:CGFloat=8
    let preferred=left ? orb.maxX+gap:orb.minX-width-gap
    let opposite=left ? orb.minX-width-gap:orb.maxX+gap
    func fits(_ x:CGFloat)->Bool{x>=screen.minX+margin && x+width<=screen.maxX-margin}
    let right=fits(preferred) ? left:fits(opposite) ? !left:left
    let raw=fits(preferred) ? preferred:fits(opposite) ? opposite:preferred
    let x=max(screen.minX+margin,min(screen.maxX-width-margin,raw))
    let y=max(screen.minY+margin,min(screen.maxY-height-margin,orb.midY-height/2))
    return DetailPlacement(origin:CGPoint(x:x,y:y),onRight:right)
}
private struct CompactTransferLink:View {
    let active:Bool
    let reverse:Bool
    var body:some View {
        ZStack{
            if active {
                TimelineView(.animation(minimumInterval:0.08)){ctx in
                    let t=ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:1.0)
                    ZStack{
                        Capsule().fill(LinearGradient(colors:[Color(red:0.55,green:0.38,blue:0.95),Color(red:0.20,green:0.82,blue:0.65)],startPoint:.top,endPoint:.bottom)).frame(width:1.6,height:10)
                        Circle().fill(.white).frame(width:3,height:3).shadow(color:.cyan.opacity(0.8),radius:2).offset(y:(reverse ? 1-t:t)*7-3.5)
                    }.frame(width:10,height:10)
                }
            }
        }.frame(width:10,height:4).allowsHitTesting(false)
    }
}
enum CrescentFlow:Equatable {
    case none,resting,down,up,both
    func ordered(_ reversed:Bool)->CrescentFlow {guard reversed else{return self};switch self{case .down:return .up;case .up:return .down;default:return self}}
    var symbol:String{switch self{case .down:return "→";case .up:return "←";default:return "⇄"}}
    var animated:Bool{[.down,.up,.both].contains(self)}
}
private func crescentPath(x:CGFloat,upper:CGFloat,lower:CGFloat,skip:Bool=false)->Path {
    Path { p in
        let y1=upper+(skip ? 5:2),y2=lower-(skip ? 5:2)
        let bow=x-(skip ? 32:18.5),off:CGFloat=skip ? 34:18
        p.move(to:CGPoint(x:x,y:y1))
        p.addCurve(to:CGPoint(x:x,y:y2),control1:CGPoint(x:bow,y:y1+off),control2:CGPoint(x:bow,y:y2-off))
    }
}
private struct CrescentLink:View {
    let mode:CrescentFlow
    var previewTime:Double?=nil
    var mirrored:Bool=false
    var reversedProviders:Bool=false
    private func arc(_ secs:Double)->some View {
        Canvas { context,size in
            let upper:CGFloat=33,lower:CGFloat=95,x:CGFloat=size.width-53.5
            let path=crescentPath(x:x,upper:upper,lower:lower)
            let violet=Color(red:139/255,green:92/255,blue:246/255),green=Color(red:52/255,green:211/255,blue:153/255)
            let purple=reversedProviders ? green:violet
            let mint=reversedProviders ? violet:green
            let mid=Color(red:226/255,green:232/255,blue:240/255)
            func shade(_ strength:Double)->GraphicsContext.Shading {
                .linearGradient(Gradient(stops:[.init(color:purple.opacity(0),location:0),.init(color:purple.opacity(0.95*strength),location:0.16),.init(color:mid.opacity(0.88*strength),location:0.5),.init(color:mint.opacity(0.95*strength),location:0.84),.init(color:mint.opacity(0),location:1)]),startPoint:CGPoint(x:0,y:upper+2),endPoint:CGPoint(x:0,y:lower-2))
            }
            var glow=context;glow.addFilter(.blur(radius:2.1))
            glow.stroke(path,with:shade(0.30),style:StrokeStyle(lineWidth:4.6,lineCap:.round))
            context.stroke(path,with:shade(0.65),style:StrokeStyle(lineWidth:1.35,lineCap:.round))
            func flow(_ reverse:Bool,_ delay:Double) {
                let dur=1.75
                let raw=(secs/dur-delay+1000).truncatingRemainder(dividingBy:1)
                let t=raw*raw*(3-2*raw)
                let fade=min(1,raw/0.15,max(0,(1-raw)/0.16))
                let end=min(1,1.26*t),start=max(0,1.26*t-0.24)
                guard end>start,fade>0 else{return}
                let a=reverse ? 1-end:start,b=reverse ? 1-start:end
                let seg=path.trimmedPath(from:a,to:b)
                glow.stroke(seg,with:shade(fade),style:StrokeStyle(lineWidth:5,lineCap:.round))
                context.stroke(seg,with:shade(0.9*fade),style:StrokeStyle(lineWidth:2.8,lineCap:.round))
                context.stroke(seg,with:.color(.white.opacity(0.95*fade)),style:StrokeStyle(lineWidth:1.65,lineCap:.round))
            }
            if mode == .down || mode == .both {flow(false,0)}
            if mode == .up || mode == .both {flow(true,mode == .both ? 0.5:0)}
        }.frame(width:82,height:128).scaleEffect(x:mirrored ? -1:1,y:1).allowsHitTesting(false)
    }
    var body:some View {
        Group{
            if mode != .none {
                if let t=previewTime{arc(t)}
                else if mode.animated{TimelineView(.animation(minimumInterval:0.05)){ctx in arc(ctx.date.timeIntervalSinceReferenceDate)}}
                else{arc(0)}
            }
        }.allowsHitTesting(false)
    }
}
private struct RelayMoment {
    let age:Double
    var center:Bool{age>=0 && age<1.4}
    var badgeAge:Double{max(0,age-1.4)}
    var corePop:Double{
        let t=min(1,max(0,age/0.36))
        return t<0.55 ? 0.76+0.34*ease(t/0.55):1.10-0.10*ease((t-0.55)/0.45)
    }
    var coreOpacity:Double{min(1,max(0,age/0.198))}
    var coreDraw:Double{ease((age-0.10)/0.42)}
    var badgeDraw:Double{ease((badgeAge-0.16)/0.34)}
    var badgeScale:Double{
        let t=min(1,badgeAge/0.46)
        if t<0.62{return 1.18*ease(t/0.62)}
        if t<0.84{return 1.18-0.25*ease((t-0.62)/0.22)}
        return 0.93+0.07*ease((t-0.84)/0.16)
    }
    var badgeOpacity:Double{min(1,badgeAge/(0.46*0.62))}
    var bloomScale:Double{
        let t=min(1,max(0,age/0.95))
        return t<0.28 ? 0.86+0.26*ease(t/0.28):1.12+0.14*ease((t-0.28)/0.72)
    }
    var bloomOpacity:Double{
        let t=min(1,max(0,age/0.95))
        return t<0.28 ? 0.88*ease(t/0.28):0.88*(1-ease((t-0.28)/0.72))
    }
    private func ease(_ v:Double)->Double{let t=min(1,max(0,v));return 1-pow(1-t,3)}
}
private struct DrawnCheck:View {
    var amount:Double=1
    var body:some View{
        GeometryReader{g in
            Path{p in
                let w=g.size.width/24,h=g.size.height/24
                p.move(to:CGPoint(x:5.2*w,y:12.8*h));p.addLine(to:CGPoint(x:10*w,y:17.4*h));p.addLine(to:CGPoint(x:18.8*w,y:7.2*h))
            }.trim(from:0,to:amount).stroke(.white,style:StrokeStyle(lineWidth:g.size.width*2.9/24,lineCap:.round,lineJoin:.round))
        }
    }
}
private func badgeOutline(_ scheme:ColorScheme)->Color {
    scheme == .light ? Color.white.opacity(0.98):Color(red:10/255,green:14/255,blue:24/255).opacity(0.9)
}
private struct RelayBadge:View {
    let moment:RelayMoment?
    var mirrored:Bool=false
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        ZStack{
            Circle().fill(LinearGradient(colors:[Color(red:52/255,green:211/255,blue:153/255),Color(red:5/255,green:150/255,blue:105/255)],startPoint:.topLeading,endPoint:.bottomTrailing))
            Circle().strokeBorder(badgeOutline(scheme),lineWidth:1.5)
            DrawnCheck(amount:moment?.badgeDraw ?? 1).frame(width:10,height:10)
        }.frame(width:16,height:16).shadow(color:.black.opacity(0.35),radius:3,x:0,y:2)
            .scaleEffect(moment?.badgeScale ?? 1).opacity(moment?.badgeOpacity ?? 1).offset(x:mirrored ? 3:-3,y:3)
    }
}
func nebulaRemaining(_ sample:QuotaWindow?) -> Int? {
    guard let n=sample?.remaining,(0...100).contains(n) else{return nil}
    return n
}
func nebulaQuotaText(_ sample:QuotaSample?,mirrored:Bool=false) -> String {
    func value(_ item:QuotaWindow?)->String { nebulaRemaining(item).map{String($0)+"%"} ?? "未知" }
    let note=sample?.isStale == true ? "（上次读取，待刷新）":""
    if sample?.singleWeekly == true {return "整环 周 "+value(sample?.weekly)+note}
    return (mirrored ? "右弧 5小时 ":"左弧 5小时 ")+value(sample?.fiveHour)+(mirrored ? " · 左弧 周 ":" · 右弧 周 ")+value(sample?.weekly)+note
}
private enum NebulaMotionState:Equatable {
    case working,thinking,attention,done,idle
    init(_ status:String,active:Bool) {
        if ["awaiting_approval","auth_required","rate_limited","blocked","repair_required"].contains(status){self = .attention}
        else if status=="thinking" {self = .thinking}
        else if active || status=="running"{self = .working}
        else if status=="completed"{self = .done}
        else {self = .idle}
    }
    var spinA:Double{switch self{case .working:return 2.0;case .thinking:return 4.0;case .attention:return 2.6;case .done:return 8.5;case .idle:return 16.0}}
    var spinB:Double{switch self{case .working:return 3.2;case .thinking:return 6.2;case .attention:return 4.0;case .done:return 12.0;case .idle:return 24.0}}
    var breath:Double{switch self{case .working:return 2.0;case .thinking:return 2.8;case .attention:return 1.3;case .done:return 3.6;case .idle:return 5.2}}
    var charge:Double?{switch self{case .working:return 1.8;case .thinking:return 3.4;default:return nil}}
    var aura:Double?{switch self{case .working:return 2.4;case .thinking:return 4.0;case .attention:return 1.6;default:return nil}}
    func interval(low:Bool)->Double{
        // Keep long-running background cosmetic motion cheap; alerts and active states remain fluid.
        switch self{case .working,.attention:return 0.05;case .thinking:return 0.08;case .done:return low ? 0.08:0.16;case .idle:return low ? 0.08:0.25}
    }
}
private struct NebulaQuotaArc:Shape {
    var left:Bool
    var fraction:Double
    var full:Bool = false
    var animatableData:Double {get{fraction} set{fraction=newValue}}
    func path(in rect:CGRect)->Path {
        let f=max(0,min(1,fraction))
        guard f>0 else{return Path()}
        let radius=min(rect.width,rect.height)*22.4/50
        return Path{p in
            if full && f >= 1 {
                p.addEllipse(in:CGRect(x:rect.midX-radius,y:rect.midY-radius,width:2*radius,height:2*radius))
            } else {
                let start=full ? -90.0:(left ? 104.0:76.0)
                let end=full ? start+360*f:(left ? start+152*f:start-152*f)
                p.addArc(center:CGPoint(x:rect.midX,y:rect.midY),radius:radius,startAngle:.degrees(start),endAngle:.degrees(end),clockwise:full ? false:!left)
            }
        }
    }
}
private struct NebulaSilhouette:Shape {
    let phase:Double
    let moving:Bool
    func path(in rect:CGRect)->Path {
        guard moving else {return Path(ellipseIn:rect)}
        // CSS border-radius: [TL,TR,BR,BL] horizontal / vertical.
        let keys:[[Double]]=[
            [0.53,0.47,0.54,0.46, 0.47,0.54,0.46,0.53],
            [0.46,0.54,0.47,0.53, 0.54,0.46,0.53,0.47],
            [0.52,0.48,0.46,0.54, 0.46,0.53,0.47,0.54],
            [0.53,0.47,0.54,0.46, 0.47,0.54,0.46,0.53]
        ]
        let pos=max(0,min(2.999999,phase*3)),i=Int(pos),u=pos-Double(i)
        let e=0.5-0.5*cos(Double.pi*u)
        let r=zip(keys[i],keys[i+1]).map{$0+($1-$0)*e}
        let w=rect.width,h=rect.height,x=rect.minX,y=rect.minY,k=0.55228475
        let rx=r[0..<4].map{$0*w},ry=r[4..<8].map{$0*h}
        // CSS radii are normalized when opposing corners overlap.
        let f=min(1,w/(rx[0]+rx[1]),w/(rx[2]+rx[3]),h/(ry[0]+ry[3]),h/(ry[1]+ry[2]))
        let a=rx.map{$0*f},b=ry.map{$0*f}
        return Path{p in
            p.move(to:CGPoint(x:x+a[0],y:y))
            p.addLine(to:CGPoint(x:x+w-a[1],y:y))
            p.addCurve(to:CGPoint(x:x+w,y:y+b[1]),control1:CGPoint(x:x+w-a[1]+k*a[1],y:y),control2:CGPoint(x:x+w,y:y+b[1]-k*b[1]))
            p.addLine(to:CGPoint(x:x+w,y:y+h-b[2]))
            p.addCurve(to:CGPoint(x:x+w-a[2],y:y+h),control1:CGPoint(x:x+w,y:y+h-b[2]+k*b[2]),control2:CGPoint(x:x+w-a[2]+k*a[2],y:y+h))
            p.addLine(to:CGPoint(x:x+a[3],y:y+h))
            p.addCurve(to:CGPoint(x:x,y:y+h-b[3]),control1:CGPoint(x:x+a[3]-k*a[3],y:y+h),control2:CGPoint(x:x,y:y+h-b[3]+k*b[3]))
            p.addLine(to:CGPoint(x:x,y:y+b[0]))
            p.addCurve(to:CGPoint(x:x+a[0],y:y),control1:CGPoint(x:x,y:y+b[0]-k*b[0]),control2:CGPoint(x:x+a[0]-k*a[0],y:y))
            p.closeSubpath()
        }
    }
}
private struct NebulaGlyph: View {
    let gemini:Bool
    var body:some View {
        Canvas{ctx,size in
            let s=size.width/24
            func q(_ x:Double,_ y:Double)->CGPoint { CGPoint(x:x*s,y:y*s) }
            if gemini {
                let p=Path{p in
                    p.move(to:q(12,2.2))
                    p.addCurve(to:q(21.8,12),control1:q(12.8,7.6),control2:q(16.4,11.2))
                    p.addCurve(to:q(12,21.8),control1:q(16.4,12.8),control2:q(12.8,16.4))
                    p.addCurve(to:q(2.2,12),control1:q(11.2,16.4),control2:q(7.6,12.8))
                    p.addCurve(to:q(12,2.2),control1:q(7.6,11.2),control2:q(11.2,7.6));p.closeSubpath()
                }
                ctx.fill(p,with:.color(.white))
            } else {
                let p=Path(ellipseIn:CGRect(x:8.8*s,y:8.8*s,width:6.4*s,height:6.4*s))
                ctx.stroke(p,with:.color(.white),lineWidth:2*s)
                let lines:[[Double]]=[[12,3.2,12,7.4],[12,16.6,12,20.8],[4.4,7.6,8,9.7],[16,14.3,19.6,16.4],[19.6,7.6,16,9.7],[8,14.3,4.4,16.4]]
                for l in lines{
                    let ray=Path{p in p.move(to:q(l[0],l[1]));p.addLine(to:q(l[2],l[3]))}
                    ctx.stroke(ray,with:.color(.white),style:StrokeStyle(lineWidth:2*s,lineCap:.round))
                }

            }
        }.frame(width:12,height:12)
    }
}
private final class NebulaHover:ObservableObject { @Published var hovered=false }

@MainActor private enum NebulaTextureCache {
    struct Layers { let base:CGImage;let a:CGImage;let b:CGImage;let top:CGImage }
    private static var cache=[String:Layers]()
    private static func render<V:View>(_ v:V,_ size:CGFloat=35)->CGImage? {
        let r=ImageRenderer(content:v.frame(width:size,height:size));r.scale=3
        return r.cgImage
    }
    static func layers(_ key:String,_ b0:Color,_ b1:Color,_ b2:Color,_ b3:Color)->Layers? {
        if let l=cache[key]{return l}
        let base=render(ZStack{
            Circle().fill(RadialGradient(colors:[b1,b0],center:UnitPoint(x:0.70,y:0.75),startRadius:0,endRadius:27))
            Circle().fill(RadialGradient(colors:[.white.opacity(0.45),.clear],center:UnitPoint(x:0.30,y:0.24),startRadius:0,endRadius:19))
        })
        // HTML v2: inset -4 px, 8 irregular color wedges, 2.6 px blur.
        let a=render(Circle().fill(AngularGradient(gradient:Gradient(stops:[
            .init(color:.clear,location:0),.init(color:b1,location:50/360),.init(color:b3,location:110/360),
            .init(color:.white.opacity(0.88),location:136/360),.init(color:b2,location:172/360),
            .init(color:.clear,location:230/360),.init(color:b1,location:295/360),.init(color:.clear,location:1)
        ]),center:.center,angle:.degrees(-90))).blur(radius:2.2),43)
        // Independent two-lobe counterflow, overscanned by 2 px.
        let b=render(ZStack{
            Circle().fill(RadialGradient(colors:[b2,.clear],center:UnitPoint(x:0.22,y:0.78),startRadius:0,endRadius:18))
            Circle().fill(RadialGradient(colors:[b3,.clear],center:UnitPoint(x:0.76,y:0.24),startRadius:0,endRadius:19))
        }.opacity(0.92).blur(radius:1.8),39)
        let top=render(ZStack{
            Circle().fill(LinearGradient(gradient:Gradient(stops:[.init(color:.clear,location:0),.init(color:.clear,location:0.66),.init(color:Color(red:4/255,green:6/255,blue:16/255).opacity(0.48),location:1)]),startPoint:.top,endPoint:.bottom))
            Ellipse().fill(b3.opacity(0.84)).frame(width:19.6,height:5.25).blur(radius:2.6).offset(y:12.6)
            Ellipse().fill(LinearGradient(colors:[.white.opacity(0.82),.white.opacity(0.04)],startPoint:.top,endPoint:.bottom))
                .frame(width:13.3,height:6.65).rotationEffect(.degrees(-26)).offset(x:-5.25,y:-11)
            Circle().strokeBorder(LinearGradient(colors:[.white.opacity(0.72),.clear,.black.opacity(0.32)],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:0.85)
        })
        guard let base=base,let a=a,let b=b,let top=top else{return nil}
        let result=Layers(base:base,a:a,b:b,top:top);cache[key]=result
        return result
    }
}

@MainActor private struct NebulaFace:View {
    let source:String
    let status:String
    let active:Bool
    let quota:QuotaSample?
    var previewTime:Double? = nil
    var hoverOverride:Bool? = nil
    var linked:Bool=false
    var relay:RelayMoment?=nil
    var mirrored:Bool=false
    @StateObject private var hover=NebulaHover()
    var hovered:Bool{hoverOverride ?? hover.hovered}
    var gemini:Bool{source=="Gemini"}
    var b0:Color {gemini ? Color(red:23/255,green:37/255,blue:84/255):Color(red:4/255,green:47/255,blue:46/255)}
    var b1:Color {gemini ? Color(red:79/255,green:143/255,blue:247/255):Color(red:16/255,green:185/255,blue:129/255)}
    var b2:Color {gemini ? Color(red:139/255,green:92/255,blue:246/255):Color(red:52/255,green:211/255,blue:153/255)}
    var b3:Color {gemini ? Color(red:232/255,green:121/255,blue:249/255):Color(red:34/255,green:211/255,blue:238/255)}
    var motionState:NebulaMotionState {NebulaMotionState(status,active:active)}
    var actionRequired:Bool {motionState == .attention}
    var low:Bool {[nebulaRemaining(quota?.fiveHour),nebulaRemaining(quota?.weekly)].compactMap{$0}.contains(where:{$0<=10})}
    var dimmed:Bool {["queued","unknown","unobserved","paused","skipped"].contains(status)}
    private func phase(_ secs:Double,_ duration:Double)->Double { secs.truncatingRemainder(dividingBy:duration)/duration }
    private func arcTint(_ value:Int,_ color:Color)->Color {
        if value<=10 {return Color(red:239/255,green:68/255,blue:68/255)}
        if value<=20 {return Color(red:245/255,green:158/255,blue:11/255)}
        return color
    }
    private func filledArc(left:Bool,_ n:Int?,_ color:Color,_ secs:Double)->some View {
        let pulse = n.map{$0<=10} == true ? 0.68+0.32*cos(2*Double.pi*phase(secs,1.15)):1
        return NebulaQuotaArc(left:left,fraction:Double(n ?? 0)/100)
            .stroke(n.map{arcTint($0,color)} ?? Color.clear,style:StrokeStyle(lineWidth:left ? 2.8:2.2,lineCap:.round))
            .opacity(pulse*(left ? 1:0.76))
            .animation(.timingCurve(0.22,1,0.36,1,duration:0.45),value:n)
    }
    private func arcs(_ secs:Double)->some View {
        ZStack{
            if quota?.singleWeekly == true {
                let n=nebulaRemaining(quota?.weekly) ?? 0
                let pulse=n<=10 ? 0.68+0.32*cos(2*Double.pi*phase(secs,1.15)):1
                let colors=n<=20 ? [arcTint(n,b2),arcTint(n,b2)]:[b2,b1,b2]
                NebulaQuotaArc(left:true,fraction:1,full:true).stroke(Color.gray.opacity(0.33),style:StrokeStyle(lineWidth:2.8,lineCap:.round))
                NebulaQuotaArc(left:true,fraction:Double(n)/100,full:true)
                    .stroke(AngularGradient(colors:colors,center:.center,startAngle:.degrees(-90),endAngle:.degrees(270)),style:StrokeStyle(lineWidth:2.8,lineCap:.round))
                    .opacity(pulse)
                    .animation(.timingCurve(0.22,1,0.36,1,duration:0.45),value:n)
            } else {
            NebulaQuotaArc(left:true,fraction:1).stroke(Color.gray.opacity(0.33),style:StrokeStyle(lineWidth:2.8,lineCap:.round))
            NebulaQuotaArc(left:false,fraction:1).stroke(Color.gray.opacity(0.33),style:StrokeStyle(lineWidth:2.2,lineCap:.round))
            filledArc(left:true,nebulaRemaining(quota?.fiveHour),b1,secs)
            filledArc(left:false,nebulaRemaining(quota?.weekly),b2,secs)
            }
        }.frame(width:50,height:50)
    }
    private func material(_ secs:Double)->some View {
        let a=phase(secs,motionState.spinA)
        let b=phase(secs,motionState.spinB)
        let pulse=0.5-0.5*cos(2*Double.pi*phase(secs,motionState.breath))
        let breath=1+0.06*pulse
        let layers=NebulaTextureCache.layers(source,b0,b1,b2,b3)
        return ZStack{
            ZStack{
                if let layers=layers {
                    Image(decorative:layers.base,scale:3,orientation:.up).resizable().frame(width:35,height:35)
                    Image(decorative:layers.a,scale:3,orientation:.up).resizable().frame(width:43,height:43).rotationEffect(.degrees(360*a))
                    Image(decorative:layers.b,scale:3,orientation:.up).resizable().frame(width:39,height:39).rotationEffect(.degrees(360-360*b))
                    Image(decorative:layers.top,scale:3,orientation:.up).resizable().frame(width:35,height:35)
                } else {
                    Circle().fill(AngularGradient(colors:[b1,b2,b3,b1],center:.center,angle:.degrees(360*a)))
                    Circle().fill(RadialGradient(colors:[.white.opacity(0.40),.clear],center:.topLeading,startRadius:0,endRadius:20))
                }
            }.frame(width:35,height:35).clipShape(Circle())
            ZStack {
                if let m=relay,m.center {
                    Circle().fill(LinearGradient(colors:[Color(red:16/255,green:185/255,blue:129/255),Color(red:5/255,green:150/255,blue:105/255)],startPoint:.topLeading,endPoint:.bottomTrailing))
                        .overlay(Circle().strokeBorder(LinearGradient(colors:[.white.opacity(0.63),.white.opacity(0.05)],startPoint:.top,endPoint:.bottom),lineWidth:0.65))
                        .shadow(color:Color(red:16/255,green:185/255,blue:129/255).opacity(0.75),radius:6)
                    DrawnCheck(amount:m.coreDraw).frame(width:13,height:13).opacity(hovered ? 0:1)
                } else {
                    Circle().fill(Color(red:8/255,green:12/255,blue:24/255).opacity(0.44))
                        .overlay(Circle().strokeBorder(.white.opacity(0.40),lineWidth:0.65))
                    NebulaGlyph(gemini:gemini).opacity(hovered ? 0:1).scaleEffect(hovered ? 0.75:1)
                }
                Text(nebulaRemaining(quota?.singleWeekly == true ? quota?.weekly:quota?.fiveHour).map{(quota?.isStale == true ? "~":"")+String($0)+"%"} ?? "—")
                    .font(.system(size:8,weight:.bold,design:.monospaced)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .opacity(hovered ? 1:0).scaleEffect(hovered ? 1:0.8)
            }.frame(width:18.2,height:18.2).animation(.easeInOut(duration:0.18),value:hovered)
                .scaleEffect(relay?.center == true ? relay!.corePop:breath)
                .opacity(relay?.center == true ? relay!.coreOpacity:0.92+0.08*pulse)
        }.frame(width:35,height:35)
            .shadow(color:b1.opacity(linked ? 0.56:0.37),radius:linked ? 9:5,x:0,y:2)
            .saturation(dimmed ? 0.45:1).opacity(dimmed ? 0.60:1)
            .animation(.easeInOut(duration:0.25),value:dimmed)
    }
    private func charge(_ secs:Double,_ duration:Double)->some View {
        let raw=phase(secs,duration)
        let t=raw*raw*(3-2*raw)
        let fade=min(1,raw/0.14,max(0,(1-raw)/0.18))
        // Transient white shimmer crosses the full track; the actual colored quota arc never changes.
        let start=max(0,-0.26+1.26*t),stop=min(1,1.26*t)
        let single=quota?.singleWeekly == true
        let n=nebulaRemaining(single ? quota?.weekly:quota?.fiveHour)
        let tint=arcTint(n ?? 100,b3)
        return Canvas{ctx,size in
            guard n != nil,stop>start,fade>0 else{return}
            var path=Path()
            let base=single ? -90.0:104.0, sweep=single ? 360.0:152.0
            path.addArc(center:CGPoint(x:25,y:25),radius:22.4,startAngle:.degrees(base+sweep*start),endAngle:.degrees(base+sweep*stop),clockwise:false)
            var glow=ctx;glow.addFilter(.blur(radius:1.4))
            glow.stroke(path,with:.color(tint.opacity(0.95*fade)),style:StrokeStyle(lineWidth:5.2,lineCap:.round))
            ctx.stroke(path,with:.color(tint.opacity(0.60*fade)),style:StrokeStyle(lineWidth:3.4,lineCap:.round))
            ctx.stroke(path,with:.color(.white.opacity((motionState == .thinking ? 0.62:0.98)*fade)),style:StrokeStyle(lineWidth:2.4,lineCap:.round))
        }.frame(width:50,height:50).allowsHitTesting(false)
    }
    private func face(_ secs:Double)->some View {
        ZStack{
            if let period=motionState.aura {
                let pulse=0.5-0.5*cos(2*Double.pi*phase(secs,period))
                let hue=actionRequired ? Color.orange:(gemini ? Color(red:99/255,green:102/255,blue:241/255):b1)
                Circle().fill(RadialGradient(colors:[hue.opacity(actionRequired ? 0.62:(gemini ? 0.38:0.34)),.clear],center:.center,startRadius:14,endRadius:29))
                    .frame(width:58,height:58)
                    .scaleEffect(actionRequired ? 0.96+0.18*pulse:0.94+0.16*pulse)
                    .opacity(actionRequired ? 0.35+0.50*pulse:0.32+0.40*pulse)
            }
            if let m=relay,m.center,m.age<0.95 {
                Circle().fill(RadialGradient(colors:[Color(red:16/255,green:185/255,blue:129/255).opacity(0.62),Color(red:52/255,green:211/255,blue:153/255).opacity(0.22),.clear],center:.center,startRadius:14,endRadius:31))
                    .frame(width:62,height:62).blur(radius:2).scaleEffect(m.bloomScale).opacity(m.bloomOpacity)
            }
            ZStack {
                arcs(secs)
                if let d=motionState.charge,quota?.isStale != true {charge(secs,d)}
            }.scaleEffect(x:mirrored ? -1:1,y:1).opacity(quota?.isStale == true ? 0.55:1)
            material(secs)
        }.frame(width:58,height:58)
    }
    var body:some View {
        Group {
            if let t=previewTime {face(t)}
            else if (motionState == .idle || motionState == .done) && !low {
                TimelineView(.periodic(from:Date(timeIntervalSinceReferenceDate:0),by:motionState.interval(low:false))) {ctx in face(ctx.date.timeIntervalSinceReferenceDate)}
            } else {
                TimelineView(.animation(minimumInterval:motionState.interval(low:low))) {ctx in face(ctx.date.timeIntervalSinceReferenceDate) }
            }
        }.frame(width:58,height:58).onHover{hover.hovered=$0}
    }

}

struct Orb: View {
    let source: String
    let status: String
    let active: Bool
    let celebrate: Bool
    let tip: String
    let quota:QuotaSample?
    let triStyle:Bool
    let nebulaStyle:Bool
    let action: () -> Void
    var onAgentHover:((Bool)->Void)? = nil
    var compact:Bool=false
    var linked:Bool=false
    var completionAt:Date?=nil
    var relayPreview:Double?=nil
    var mirrored:Bool=false
    var showCompletion:Bool?=nil
    var focused:Bool=false
    var completionKind:CompletionKind = .verified
    @Environment(\.colorScheme) private var scheme
    @StateObject private var visualHover=NebulaHover()
    private var focusHover:Bool{visualHover.hovered || focused}
    private var colors: [Color] {
        source == "Gemini"
        ? [Color(red:0.23,green:0.35,blue:0.91), Color(red:0.64,green:0.28,blue:0.91)]
        : [Color(red:0.08,green:0.40,blue:0.33),Color(red:0.07,green:0.13,blue:0.17)]
    }
    private var badge: String {
        switch status {
        case "running": return "bolt.fill"
        case "completed": return "checkmark"
        case "repair_required":return "arrow.uturn.left"
        case "failed","blocked","rejected","auth_required","rate_limited","awaiting_approval": return "exclamationmark"
        case "skipped": return "minus"
        default: return "circle.fill"
        }
    }
    @ViewBuilder private var logo: some View {
        if source == "Gemini" {
            Image(systemName:"sparkle").font(Font.system(size:22,weight:.semibold)).foregroundColor(Color.white)
        } else {
            VStack(spacing:1) {
                Image(systemName:"hexagon").font(Font.system(size:15,weight:.medium))
                Text("GPT").font(Font.system(size:7,weight:.heavy,design:.rounded))
            }.foregroundColor(Color.white)
        }
    }
    private var globe: some View {
        let gradient=LinearGradient(colors:colors,startPoint:.topLeading,endPoint:.bottomTrailing)
        return Circle().fill(gradient)
            .frame(width:38,height:38)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.25),lineWidth:0.7))
            .overlay(TimelineView(.animation(minimumInterval:0.12,paused: !active)) { context in
                let v = 0.65 + 0.35 * sin(context.date.timeIntervalSinceReferenceDate * 6.0)
                Circle().strokeBorder(active ? Color.cyan.opacity(v) : Color.clear,lineWidth:active ? 3 : 0)
                    .shadow(color:active ? Color.cyan.opacity(v) : .clear,radius:4)
            })
            .overlay(logo)
            .shadow(color:Color.black.opacity(0.28),radius:5,x:0,y:2)
    }
    private var triAccent:Color {source=="Gemini" ? Color(red:0.55,green:0.38,blue:0.95) : Color(red:0.16,green:0.83,blue:0.60)}
    private var triPrimary:Color {source=="Gemini" ? Color(red:0.23,green:0.51,blue:0.96) : Color(red:0.06,green:0.64,blue:0.5)}
    private var triGlow:Color {source=="Gemini" ? Color(red:0.35,green:0.94,blue:1.0) : Color(red:0.37,green:1.0,blue:0.77)}
    private func starPosition(_ angle:Double)->CGPoint {
        let tilt = -22.0*Double.pi/180.0
        let x=30.0*cos(angle), y=26.5*sin(angle)
        return CGPoint(x:x*cos(tilt)-y*sin(tilt),y:x*sin(tilt)+y*cos(tilt))
    }
    private func starTrail(_ start:Double,_ extent:Double)->Path {
        Path{path in
            for j in 0...4 {
                let q=starPosition(start+extent*Double(j)/4)
                let point=CGPoint(x:34+q.x,y:34+q.y)
                if j==0{path.move(to:point)}else{path.addLine(to:point)}
            }
        }
    }
    private var triOrb:some View {
        ZStack {
            Circle().fill(RadialGradient(colors:[triAccent,triPrimary.opacity(0.9), Color(red:0.025,green:0.035,blue:0.07)],center:.init(x:0.27,y:0.22),startRadius:1,endRadius:32))
                .frame(width:43,height:43)
                .overlay(Circle().strokeBorder(.white.opacity(0.22),lineWidth:0.6))
                .shadow(color:triPrimary.opacity(0.42),radius:5)
            Circle().stroke(triPrimary.opacity(0.18),lineWidth:2).frame(width:50,height:50)
            if let pct=quota?.lower {
                Circle().trim(from:0,to:Double(pct)/100).stroke(triAccent,style:StrokeStyle(lineWidth:2,lineCap:.round)).rotationEffect(.degrees(-90)).frame(width:50,height:50)
            }
            if active {
                TimelineView(.animation(minimumInterval:0.08)){ctx in
                    let phase=ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:2.88)/2.88
                    let a=phase*2*Double.pi
                    ZStack {
                        Ellipse().stroke(triGlow.opacity(0.25),lineWidth:0.65)
                            .frame(width:60,height:53).rotationEffect(.degrees(-22))
                        ForEach(0..<2,id:\.self){i in
                            let theta=a+Double(i)*Double.pi
                            ForEach(0..<8,id:\.self){j in
                                let opacity=0.08+0.78*Double(j+1)/8
                                starTrail(theta-0.82+0.82*Double(j)/8,0.82/8+0.02)
                                    .stroke(triGlow.opacity(opacity),style:StrokeStyle(lineWidth:0.55+Double(j)*0.075,lineCap:.round))
                                    .frame(width:68,height:68)
                            }
                            let p=starPosition(theta)
                            let size:CGFloat=i==0 ? 3.6:3.0
                            Circle().fill(i==0 ? Color.white:triGlow)
                                .frame(width:size,height:size)
                                .shadow(color:triGlow.opacity(0.83),radius:2.6)
                                .offset(x:p.x,y:p.y)
                        }
                    }.frame(width:58,height:58)
                }.allowsHitTesting(false)
            }
            VStack(spacing:1) {
                Text(source).font(.system(size:9,weight:.heavy)).foregroundColor(.white)
                Text(quota?.lower == nil ? "—" : quotaText).font(.system(size:10,weight:.semibold,design:.monospaced)).foregroundColor(.white.opacity(0.93))
            }
        }.frame(width:58,height:58)
    }
    private var badgeView: some View {
        let fill: Color = status == "queued" || status == "skipped" ? Color.gray : tone(status)
        return ZStack {
            Circle().fill(fill)
            Circle().strokeBorder(badgeOutline(scheme),lineWidth:1.3)
            Image(systemName:badge).font(Font.system(size:7,weight:.heavy)).foregroundColor(Color.white)
        }.frame(width:13,height:13).offset(x:mirrored ? -2:2,y:-2)
    }
    private func finalBadge(_ t:Double)->some View {
        let notice=["awaiting_approval","auth_required","rate_limited","blocked","repair_required"].contains(status)
        let f=t<=0.4 ? 0.5-0.5*cos(Double.pi*t/0.4):0.5+0.5*cos(Double.pi*(t-0.4)/0.6)
        let delta=notice ? f:0
        let fill=tone(status)
        return ZStack{
            Circle().fill(fill)
            Circle().strokeBorder(badgeOutline(scheme),lineWidth:1.5)
            Image(systemName:badge).font(.system(size:8,weight:.heavy)).foregroundStyle(notice ? Color(red:15/255,green:23/255,blue:42/255):.white)
        }.frame(width:15,height:15).scaleEffect(1+0.08*delta).offset(x:mirrored ? -1:1,y:-1-2.5*delta)
    }
    @ViewBuilder private var stateBadge:some View{
        if compact {
            if ["awaiting_approval","auth_required","rate_limited","blocked","repair_required"].contains(status){
                TimelineView(.animation(minimumInterval:0.08)){ctx in finalBadge(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:1.1)/1.1)}
            }else{finalBadge(0)}
        } else {badgeView}
    }
    private var statusLabel: some View {
        let title: String
        let bg: Color
        switch status {
        case "running": title="工作中"; bg=(triStyle ? triGlow : Color.cyan).opacity(0.94)
        case "completed": title="已结束"; bg=Color.green.opacity(0.9)
        case "queued": title="待命"; bg=Color.black.opacity(0.72)
        default: title=label(status); bg=Color.black.opacity(0.72)
        }
        return Text(title).font(.system(size:9,weight:.semibold))
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal,4).padding(.vertical,1)
            .background(bg,in:Capsule()).foregroundColor(active ? Color.black : Color.white)
    }
    private var quotaText:String {
        if let n=quota?.lower{return String(n)+"%"}
        return "未知"
    }
    private var helpText:String {
        source+" · "+label(status)+" · "+tip+(triStyle ? "\n"+(nebulaStyle ? nebulaQuotaText(quota,mirrored:mirrored)+"\n"+(quota?.tooltip.replacingOccurrences(of:"；环显示两者较小值",with:"") ?? "账户额度尚未获取") : (quota?.tooltip ?? "账户额度尚未获取")):"")
    }
    private func pickedOrb(_ moment:RelayMoment?)->AnyView { triStyle ? (nebulaStyle ? AnyView(NebulaFace(source:source,status:status,active:active,quota:quota,hoverOverride:focusHover,linked:linked,relay:moment,mirrored:mirrored)) : AnyView(triOrb)) : AnyView(globe) }
    private var critical:Bool{["failed","blocked","rejected","auth_required","rate_limited","awaiting_approval","repair_required"].contains(status)}
    private var completionVisible:Bool { (showCompletion ?? (status=="completed" || celebrate || relayPreview != nil)) && !active && !critical }
    private var stageNotice:some View {ZStack{Circle().fill(completionKind.color);Circle().strokeBorder(badgeOutline(scheme),lineWidth:1.5);Image(systemName:completionKind.symbol).font(.system(size:8,weight:.heavy)).foregroundStyle(completionKind == .needsRepair ? Color.black:.white)}.frame(width:15,height:15).offset(x:mirrored ? -1:1,y:-1).accessibilityLabel(completionKind.title)}
    @ViewBuilder private var celebration:some View {
        if celebrate && completionVisible && completionKind == .verified {
            ZStack {
                Circle().fill(Color.green).frame(width:33,height:33).shadow(color:Color.green.opacity(0.8),radius:7)
                Image(systemName:"checkmark").font(Font.system(size:18,weight:.heavy)).foregroundColor(Color.white)
            }.frame(width:38,height:38).transition(.scale(scale:0.35).combined(with:.opacity))
        }
    }
    private func renderStack(_ moment:RelayMoment?)->some View {
        ZStack(alignment:mirrored ? .topLeading:.topTrailing) {
            pickedOrb(moment)
            if compact {
                if critical {stateBadge}
                else if moment?.center != true && completionVisible {
                    if completionKind == .verified {RelayBadge(moment:moment,mirrored:mirrored).transition(.opacity)}
                    else {stageNotice.transition(.opacity)}
                }
            } else {
                if completionVisible {if completionKind == .verified {stateBadge.transition(.opacity)} else {stageNotice.transition(.opacity)}}
                else if status != "completed" && (!triStyle || !nebulaStyle || critical) {stateBadge}
                celebration
            }
        }.frame(width:triStyle ? 58:46,height:triStyle ? 58:42)
            .scaleEffect(compact && focusHover ? 1.07:1)
            .animation(.spring(response:0.24,dampingFraction:0.72),value:focusHover)
    }
    private var orbStack:some View {
        Group {
            if compact && !critical,let t=relayPreview{renderStack(RelayMoment(age:t))}
            else if compact && completionVisible && celebrate && completionKind == .verified,let start=completionAt {
                TimelineView(.animation(minimumInterval:0.05)){ctx in renderStack(RelayMoment(age:max(0,ctx.date.timeIntervalSince(start))))}
            } else {renderStack(nil)}
        }
    }
    private var accessibilityDescription:String {
        let state=completionVisible ? completionKind.title:label(status)
        let quotaDescription=triStyle ? (nebulaStyle ? nebulaQuotaText(quota,mirrored:mirrored):"额度 "+quotaText):""
        return [source,state,quotaDescription].filter{!$0.isEmpty}.joined(separator:" · ")
    }
    var body: some View {
        Button(action:action) {
            VStack(spacing:1) {
                orbStack.contentShape(Rectangle()).onHover{visualHover.hovered=$0;onAgentHover?($0)}
                if !compact {statusLabel}
            }
            .frame(width:compact ? 58:(triStyle ? 68:56),height:compact ? 58:(triStyle ? 72:56))
        }
        .buttonStyle(.plain)
        .help(onAgentHover == nil ? helpText:"")
        .accessibilityLabel(accessibilityDescription)
    }
}
struct OrbMonitorView: View {
    @ObservedObject var model:Monitor
    let toggleLayout:()->Void
    let toggleStyle:()->Void
    let toggleNebulaStyle:()->Void
    let hoverDetails:(String,Bool)->Void
    var openSettings:()->Void = {}
    var preview=false
    private func orb(_ name:String,compact:Bool,linked:Bool)->some View {
        let status=model.providerStatus(name)
        return Orb(source:name,status:status.0,active:status.0=="running",celebrate:model.completedPulse.contains(name),tip:status.1,quota:model.freshQuota(name),triStyle:model.triStyle,nebulaStyle:model.nebulaStyle,action:{},onAgentHover:{hoverDetails(name,$0)},compact:compact,linked:linked,completionAt:model.completionStarts[name],mirrored:model.dockLeft,showCompletion:model.showsCompletion(name),focused:model.highlightedAgent==name,completionKind:model.completionKind(name) ?? .execution)
    }
    var body:some View {
        let providers=model.visibleProviders,dual=providers.count==2,reordered=providers.first=="GPT"
        let running=model.active?.tasks.first(where:{$0.status=="running"})
        let h=running==nil ? model.handoff.flatMap{$0.running || $0.phase=="production_recovered_ready" || Date().timeIntervalSince1970-$0.timestamp<90 ? $0:nil}:nil
        let transfer=h?.transfer ?? (model.flowFresh && Date()<model.pipelineTransferUntil)
        let reverse=(h?.reverse ?? model.pipelineTransferReverse) != reordered
        let physicalCaption=(h?.caption).map{reordered ? $0.replacingOccurrences(of:"↑",with:"~").replacingOccurrences(of:"↓",with:"↑").replacingOccurrences(of:"~",with:"↓"):$0}
        let caption=physicalCaption ?? (transfer ? (reverse ? "返修 ↑":"交接 ↓"):pipelineStageCaption(model.flowFresh ? model.active:nil) ?? (model.flowFresh && Date()<model.pipelineCompletedUntil ? "阶段完成":nil))
        let compact=model.triStyle && model.nebulaStyle
        let size=orbPanelSize(tri:model.triStyle,nebula:model.nebulaStyle,dual:dual)
        let scale=model.orbScale,linkMode=model.collaborationMode.ordered(reordered)
        ZStack(alignment:model.dockLeft ? .topLeading:.topTrailing){
            if compact && dual {CrescentLink(mode:linkMode,mirrored:model.dockLeft,reversedProviders:reordered).offset(x:model.dockLeft ? -compactOrbEdgeShift:compactOrbEdgeShift)}
            VStack(spacing:0){
                ForEach(Array(providers.enumerated()),id:\.element){index,name in
                    if index>0{
                        if compact{Color.clear.frame(width:10,height:4).allowsHitTesting(false)}
                        else{VStack(spacing:1){LinkGlow(active:transfer,reverse:reverse);if let caption=caption{Text(caption).font(.system(size:9,weight:.semibold)).lineLimit(1).padding(.horizontal,4).padding(.vertical,2).background(Color.black.opacity(0.78),in:Capsule()).foregroundColor(.white)}}.help("协作阶段："+(caption ?? "等待实际交接"))}
                    }
                    orb(name,compact:compact,linked:compact && dual && linkMode != .none)
                }
                Spacer(minLength:0)
            }.padding(4).frame(width:compact && dual ? 66:size.width,height:size.height,alignment:.top).offset(x:compact ? (model.dockLeft ? -compactOrbEdgeShift:compactOrbEdgeShift):0)
        }.frame(width:size.width,height:size.height,alignment:model.dockLeft ? .topLeading:.topTrailing)
        .scaleEffect(scale)
        .frame(width:size.width*scale,height:size.height*scale)
        .contextMenu {
            Button("浮球设置…",action:openSettings)
            Button("打开完整面板"){NSWorkspace.shared.open(URL(string:"http://127.0.0.1:32130/")!)}.disabled(!integrationEnabled("collaboration-enabled"))
            Button("刷新账户额度"){model.refreshQuota(force:true)}
            Divider()
            Button("退出浮球"){NSApp.terminate(nil)}
        }
        .onAppear{if !preview{model.refresh()}}
    }
}
private final class OrbSettingsForm:ObservableObject { @Published var value:OrbSettings;init(_ value:OrbSettings){self.value=value} }
@MainActor private struct OrbSettingsView:View {
    @ObservedObject var model:Monitor
    let apply:(OrbSettings)->Void
    let close:()->Void
    @StateObject private var form:OrbSettingsForm
    private var draft:OrbSettings {get {form.value} nonmutating set {form.value=newValue}}
    var preview:Bool=false
    init(model:Monitor,apply:@escaping(OrbSettings)->Void,close:@escaping()->Void,preview:Bool=false){self.model=model;self.apply=apply;self.close=close;self.preview=preview;_form=StateObject(wrappedValue:OrbSettingsForm(model.currentSettings))}
    private func visibleBinding(_ name:String)->Binding<Bool>{Binding(get:{draft.visible.contains(name)},set:{form.value.setVisible(name,$0)})}
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            Text("AgentOrb 设置").font(.system(size:19,weight:.semibold))
            Text("管理显示方式，不改变协作任务、账户或权限。").font(.system(size:11)).foregroundStyle(.secondary)
            Divider()
            Text("显示 Agent").font(.system(size:12,weight:.semibold))
            ForEach(draft.order,id:\.self){name in
                HStack(spacing:10){
                    VStack(alignment:.leading,spacing:2){
                        Text(name=="Gemini" ? "Antigravity":"GPT").font(.system(size:13,weight:.medium))
                        Text(preview ? "模拟连接信息":model.connectionEvidence(name)).font(.system(size:10)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Toggle("显示",isOn:visibleBinding(name)).toggleStyle(.switch).labelsHidden().disabled(draft.visible.count==1 && draft.visible.contains(name) || preview)
                }.padding(8).background(Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:8))
            }
            HStack{
                Text("排列： "+draft.visible.map{$0=="Gemini" ? "Antigravity":"GPT"}.joined(separator:"  →  ")).font(.system(size:11)).foregroundStyle(.secondary)
                Spacer()
                Button("交换上下顺序"){form.value.reverseOrder()}.disabled(!draft.dual || preview)
            }
            Divider()
            HStack{Text("浮球尺寸");Spacer();Picker("尺寸",selection:Binding(get:{draft.size},set:{form.value.size=$0})){ForEach(OrbSettings.allowedSizes,id:\.self){Text("\($0)%").tag($0)}}.pickerStyle(.segmented).labelsHidden().frame(width:182)}
            HStack{Text("停靠位置");Spacer();Picker("位置",selection:Binding(get:{draft.dockLeft},set:{form.value.dockLeft=$0})){Text("左侧").tag(true);Text("右侧").tag(false)}.pickerStyle(.segmented).labelsHidden().frame(width:182)}
            HStack{
                Text("外观");Spacer()
                Picker("外观",selection:Binding(get:{draft.tri ? (draft.nebula ? "nebula":"ring"):"legacy"},set:{v in form.value.tri=v != "legacy";form.value.nebula=v == "nebula"})){
                    Text("液态星云").tag("nebula");Text("流光星环").tag("ring");Text("经典").tag("legacy")
                }.labelsHidden().frame(width:140)
            }
            Toggle("默认展开最近任务统计",isOn:Binding(get:{draft.showHistory},set:{form.value.showHistory=$0}))
            Text("至少显示一个 Agent。隐藏仅影响界面，后台任务不停止。").font(.system(size:10)).foregroundStyle(.secondary)
            Spacer(minLength:0)
            Divider()
            HStack{
                Button("恢复默认"){draft=OrbSettings()}.disabled(preview)
                Spacer()
                Button("取消"){close()}
                Button("应用"){var d=draft;d.normalize();apply(d)}.buttonStyle(.borderedProminent).disabled(preview)
            }
        }.padding(18).frame(width:400,height:510)
    }
}
private struct HoverPanelIntent {
    var agent:String?
    var cardAgent:String?
    var lastAgent:String?
    var panelInside=false
    var reviewHolding=false
    var suppressed=false
    var hasPointer:Bool {agent != nil || panelInside}
    var wantsVisible:Bool {!suppressed && (hasPointer || reviewHolding)}
    // During the short physical bridge keep the last focus. Never change actual task state.
    var focusedAgent:String? {suppressed ? nil:(cardAgent ?? agent ?? lastAgent)}
    mutating func orb(_ name:String,_ entered:Bool) {
        if entered {
            if !["Gemini","GPT"].contains(name){return}
            if agent != name {suppressed=false}
            agent=name
            if !suppressed {cardAgent=nil;panelInside=false;lastAgent=name}
        } else if agent==name {
            agent=nil
            if suppressed {suppressed=false;lastAgent=nil}
        }
    }
    mutating func panel(_ entered:Bool) {
        if entered && !suppressed {panelInside=true}
        else if !entered {panelInside=false;cardAgent=nil}
    }
    mutating func card(_ name:String,_ entered:Bool) {
        if entered {
            guard !suppressed,["Gemini","GPT"].contains(name) else{return}
            panelInside=true;agent=nil;cardAgent=name;lastAgent=name
        } else if cardAgent==name {cardAgent=nil}
    }
    mutating func review(_ holding:Bool){reviewHolding=holding && !suppressed}
    mutating func clearFocus(){cardAgent=nil;lastAgent=nil}
    mutating func close(){panelInside=false;reviewHolding=false;clearFocus();suppressed=true}
}
// A short physical bridge exists only in the horizontal gap and the overlapping
// vertical area. Parking in this area does not pin the popup.
private enum HoverExitAction {case keep,reviewGrace,bridge,dismiss}
private func hoverExitAction(_ state:HoverPanelIntent,reviewAwayAge:Double,bridgeRemaining:Double,insideBridge:Bool)->HoverExitAction {
 if state.suppressed{return .dismiss}
 if state.hasPointer{return .keep}
 if state.reviewHolding && reviewAwayAge<8{return .reviewGrace}
 if !state.reviewHolding && bridgeRemaining>0 && insideBridge{return .bridge}
 return .dismiss
}
private func hoverBridgeContains(_ point:CGPoint,orb:CGRect,detail:CGRect)->Bool {
    let left:CGFloat,right:CGFloat
    if orb.maxX<=detail.minX {left=orb.maxX;right=detail.minX}
    else if detail.maxX<=orb.minX {left=detail.maxX;right=orb.minX}
    else {return false}
    let bottom=max(orb.minY,detail.minY)-8,top=min(orb.maxY,detail.maxY)+8
    guard right-left>0,right-left<=28,top>bottom else{return false}
    return point.x>=left-1 && point.x<=right+1 && point.y>=bottom && point.y<=top
}
class OrbPanel:NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: NSPanel?
    var detail: NSPanel?
    private var settingsWindow:NSWindow?
    let monitor=Monitor()
    private var refreshTimer: Timer?
    private var hoverIntent=HoverPanelIntent()
    private let detailReviewState=PanelReviewState()
    private var bridgeUntil=Date.distantPast
    private var reviewAwaySince:Date?
    private var cardReadWork:DispatchWorkItem?
    private var cardReadEpoch=UUID()
    private var hideWork:DispatchWorkItem?
    private var hideEpoch=UUID()
    private var transitionID=UUID()
    private var detailShowing=false
    private var settleWork:DispatchWorkItem?
    private var positioning=false
    func applicationDidFinishLaunching(_ notification: Notification) {
        let screen=NSScreen.main ?? NSScreen.screens.first!
        let f=screen.visibleFrame
        let baseSize=orbPanelSize(tri:monitor.triStyle,nebula:monitor.nebulaStyle,dual:monitor.dualDisplay)
        let size=CGSize(width:baseSize.width*monitor.orbScale,height:baseSize.height*monitor.orbScale)
        let width=size.width,height=size.height
        let savedY=UserDefaults.standard.object(forKey:"AgentFlowDockY") as? Double ?? 0.5
        let y=f.minY+max(0,min(1,savedY))*f.height-height/2
        let rect=dockFrame(NSRect(x:0,y:y,width:width,height:height),f,left:monitor.dockLeft)
        let p=OrbPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.title="AgentFlow 协作浮球"
        p.isFloatingPanel=true
        p.level = .floating
        p.hidesOnDeactivate=false
        p.isMovableByWindowBackground=true
        p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
        p.isReleasedWhenClosed=false
        p.isOpaque=false
        p.backgroundColor = .clear
        p.hasShadow=false
        p.delegate=self;p.acceptsMouseMovedEvents=true
        p.contentView=NSHostingView(rootView:OrbMonitorView(model:monitor,toggleLayout:{[weak self] in self?.toggleLayout()},toggleStyle:{[weak self] in self?.toggleStyle()},toggleNebulaStyle:{[weak self] in self?.toggleNebulaStyle()},hoverDetails:{[weak self] name,entered in self?.orbHover(name,entered)},openSettings:{[weak self] in self?.showSettings()}))
        p.setContentSize(NSSize(width:width,height:height))
        panel=p
        p.orderFrontRegardless()
        monitor.refresh()
        let t=Timer(timeInterval:1,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.refresh() }
        }
        t.tolerance=0.15
        RunLoop.main.add(t,forMode:.common)
        refreshTimer=t
    }
    private func showSettings(){
        closeDetails()
        if let existing=settingsWindow,existing.isVisible {existing.makeKeyAndOrderFront(nil);return}
        let w=settingsWindow ?? NSWindow(contentRect:NSRect(x:0,y:0,width:400,height:510),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        w.title="AgentOrb 设置";w.isReleasedWhenClosed=false;w.isMovableByWindowBackground=false
        w.contentView=NSHostingView(rootView:OrbSettingsView(model:monitor,apply:{[weak self] value in self?.applySettings(value)},close:{[weak self] in self?.settingsWindow?.orderOut(nil)}))
        w.setContentSize(NSSize(width:400,height:510));settingsWindow=w;w.center()
        NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)
    }
    private func applySettings(_ value:OrbSettings){
        var safe=value;safe.normalize()
        if let p=panel{let top=p.frame.maxY,right=p.frame.maxX;closeDetails();monitor.applySettings(safe);resizePanel(top:top,right:right)}
        else{monitor.applySettings(safe)}
        settingsWindow?.orderOut(nil)
    }
    func toggleLayout() {
        guard let p=panel else {return}
        let top=p.frame.maxY
        var v=monitor.currentSettings;v.dual.toggle();closeDetails();monitor.applySettings(v)
        resizePanel(top:top,right:p.frame.maxX)
    }
    func toggleStyle() {
        guard let p=panel else{return}
        let top=p.frame.maxY,right=p.frame.maxX
        var v=monitor.currentSettings;v.tri.toggle();monitor.applySettings(v)
        resizePanel(top:top,right:right)
        monitor.refreshQuota(force:true)
    }
    func toggleNebulaStyle() {
        guard let p=panel else{return}
        let top=p.frame.maxY,right=p.frame.maxX
        var v=monitor.currentSettings;v.nebula.toggle();monitor.applySettings(v)
        resizePanel(top:top,right:right)
    }
    func resizePanel(top:CGFloat,right:CGFloat) {
        guard let p=panel else{return}
        let baseSize=orbPanelSize(tri:monitor.triStyle,nebula:monitor.nebulaStyle,dual:monitor.dualDisplay)
        let size=CGSize(width:baseSize.width*monitor.orbScale,height:baseSize.height*monitor.orbScale)
        guard let screen=p.screen ?? NSScreen.main else{return}
        let frame=dockFrame(CGRect(x:p.frame.minX,y:top-size.height,width:size.width,height:size.height),screen.visibleFrame,left:monitor.dockLeft)
        positioning=true
        p.setFrame(frame,display:true)
        positioning=false
        if let d=detail,d.isVisible {d.setFrameOrigin(detailOrigin(p))}
    }
    // Mouse entry is passive: never make a hovered window key or activate the app.
    private func updateFocus(){monitor.highlightedAgent=hoverIntent.focusedAgent}
    private func orbHover(_ name:String,_ entered:Bool) {
        if !entered && hoverIntent.agent==name {bridgeUntil=Date().addingTimeInterval(0.35)}
        hoverIntent.orb(name,entered);updateFocus()
        if entered && !hoverIntent.suppressed {monitor.acknowledgeCompletion(name)}
        reconcileHover()
    }
    private func detailHover(_ entered:Bool) {
        if !entered {bridgeUntil=Date().addingTimeInterval(0.35);cardReadEpoch=UUID();cardReadWork?.cancel();cardReadWork=nil}
        hoverIntent.panel(entered);updateFocus();reconcileHover()
    }
    private func detailCardHover(_ name:String,_ entered:Bool) {
        guard detailShowing else{return}
        hoverIntent.card(name,entered);updateFocus()
        if entered {
            cardReadWork?.cancel();let ticket=UUID();cardReadEpoch=ticket
            let item=DispatchWorkItem{[weak self] in MainActor.assumeIsolated{
                guard let self=self,self.cardReadEpoch==ticket,self.hoverIntent.cardAgent==name,self.hoverIntent.panelInside,!self.hoverIntent.suppressed else{return}
                self.monitor.acknowledgeCompletion(name)
            }}
            cardReadWork=item;DispatchQueue.main.asyncAfter(deadline:.now()+0.24,execute:item)
        } else if hoverIntent.cardAgent==nil {cardReadEpoch=UUID();cardReadWork?.cancel();cardReadWork=nil}
        reconcileHover()
    }
    private func scheduleHideCheck(_ delay:Double) {
        let ticket=UUID();hideEpoch=ticket
        let item=DispatchWorkItem{[weak self] in MainActor.assumeIsolated {
            guard let self=self,self.hideEpoch==ticket else{return};self.hideWork=nil
            let now=Date()
            let insideBridge:Bool
            if let p=self.panel,let d=self.detail,d.isVisible {insideBridge=hoverBridgeContains(NSEvent.mouseLocation,orb:p.frame,detail:CGRect(origin:self.detailOrigin(p),size:d.frame.size))}
            else {insideBridge=false}
            switch hoverExitAction(self.hoverIntent,reviewAwayAge:now.timeIntervalSince(self.reviewAwaySince ?? .distantPast),bridgeRemaining:self.bridgeUntil.timeIntervalSince(now),insideBridge:insideBridge) {
            case .keep:return
            case .reviewGrace:self.scheduleHideCheck(0.2);return
            case .bridge:self.scheduleHideCheck(0.06);return
            case .dismiss:
                if self.hoverIntent.reviewHolding {self.detailReviewState.dismiss();self.hoverIntent.review(false)}
                self.hoverIntent.clearFocus();self.updateFocus();self.hideDetails()
            }
        }}
        hideWork=item;DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:item)
    }
    private func reconcileHover() {
        hideEpoch=UUID();hideWork?.cancel();hideWork=nil
        if hoverIntent.hasPointer && !hoverIntent.suppressed {
            reviewAwaySince=nil;showDetails(makeKey:false);return
        }
        if hoverIntent.reviewHolding && !hoverIntent.suppressed {
            if reviewAwaySince==nil {reviewAwaySince=Date()}
            scheduleHideCheck(0.2);return
        }
        reviewAwaySince=nil;scheduleHideCheck(0.11)
    }
    private func closeDetails() {
        detailReviewState.dismiss();hoverIntent.close();bridgeUntil = .distantPast;reviewAwaySince=nil
        cardReadEpoch=UUID();cardReadWork?.cancel();cardReadWork=nil;updateFocus()
        hideEpoch=UUID();hideWork?.cancel();hideWork=nil;hideDetails()
    }
    private func holdDetails(_ holding:Bool) {
        hoverIntent.review(holding)
        if holding && hoverIntent.wantsVisible {showDetails(makeKey:true)}
        reconcileHover()
    }
    func windowDidResignKey(_ notification:Notification) {
        guard let w=notification.object as? NSWindow,w===detail,hoverIntent.reviewHolding else{return}
        detailReviewState.dismiss();hoverIntent.review(false);reconcileHover()
    }
    private func detailPlacement(_ p:NSPanel)->DetailPlacement {
        let f=(p.screen ?? NSScreen.main ?? NSScreen.screens.first!).visibleFrame
        return panelPlacement(orb:p.frame,screen:f,left:monitor.dockLeft)
    }
    private func detailOrigin(_ p:NSPanel)->NSPoint {detailPlacement(p).origin}
    private func showDetails(makeKey:Bool) {
        guard let p=panel else{return}
        hideEpoch=UUID();hideWork?.cancel();hideWork=nil
        let placement=detailPlacement(p),origin=placement.origin
        let d:NSPanel
        if let existing=detail {d=existing}
        else {
            d=OrbPanel(contentRect:NSRect(origin:origin,size:NSSize(width:336,height:368)),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            d.title="协作进度";d.level = .floating;d.hidesOnDeactivate=false;d.isReleasedWhenClosed=false
            d.delegate=self;d.isOpaque=false;d.backgroundColor = .clear;d.hasShadow=true;d.appearance=nil
            d.acceptsMouseMovedEvents=true
            d.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
            d.contentView=NSHostingView(rootView:MonitorView(model:monitor,close:{[weak self] in self?.closeDetails()},pointerInside:{[weak self] entered in self?.detailHover(entered)},holdOpen:{[weak self] holding in self?.holdDetails(holding)},cardHover:{[weak self] name,entered in self?.detailCardHover(name,entered)},openSettings:{[weak self] in self?.showSettings()},state:detailReviewState))
            d.setContentSize(NSSize(width:336,height:368));detail=d
        }
        // Switching cards only changes tint/offset. Never recreate or reanimate the popover.
        if detailShowing && d.isVisible {
            if makeKey {d.makeKeyAndOrderFront(nil)}
            return
        }
        transitionID=UUID();detailShowing=true
        if !d.isVisible {
            monitor.panelMotionOpen=false
            d.alphaValue=0
            d.setFrameOrigin(NSPoint(x:placement.entryX,y:origin.y))
            d.orderFrontRegardless()
        }
        if makeKey {d.makeKeyAndOrderFront(nil)}
        DispatchQueue.main.async{[weak self] in
            if let self=self,self.detailShowing {self.monitor.panelMotionOpen=true}
        }
        NSAnimationContext.runAnimationGroup{context in
            context.duration=0.24;context.timingFunction=CAMediaTimingFunction(name:.easeOut)
            d.animator().alphaValue=1
            d.animator().setFrameOrigin(origin)
        }
    }
    private func hideDetails() {
        guard let d=detail,d.isVisible,detailShowing else{return}
        detailShowing=false;monitor.panelMotionOpen=false;let ticket=UUID();transitionID=ticket
        NSAnimationContext.runAnimationGroup({context in
            context.duration=0.08;context.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
            d.animator().alphaValue=0
        },completionHandler:{[weak self,weak d] in
            MainActor.assumeIsolated {
                guard let self=self,self.transitionID==ticket,!self.detailShowing else{return}
                d?.orderOut(nil)
            }
        })
    }
    private func scheduleDock() {
        settleWork?.cancel()
        let item=DispatchWorkItem{[weak self] in
            MainActor.assumeIsolated {
                guard let self=self,let p=self.panel,let screen=p.screen ?? NSScreen.main else{return}
                // The window may still be in an AppKit drag loop. Never fight the pointer.
                if NSEvent.pressedMouseButtons & 1 != 0 {self.scheduleDock();return}
                let f=screen.visibleFrame
                let left=dockSide(p.frame,f,currentLeft:self.monitor.dockLeft)
                if left != self.monitor.dockLeft {self.monitor.dockLeft=left}
                let target=dockFrame(p.frame,f,left:left)
                if abs(p.frame.minX-target.minX)>0.5 || abs(p.frame.minY-target.minY)>0.5 {
                    self.positioning=true
                    p.setFrameOrigin(target.origin)
                    self.positioning=false
                }
                UserDefaults.standard.set(left,forKey:"AgentFlowDockLeft")
                UserDefaults.standard.set(max(0,min(1,(target.midY-f.minY)/max(1,f.height))),forKey:"AgentFlowDockY")
                if let d=self.detail,d.isVisible {d.setFrameOrigin(self.detailOrigin(p))}
            }
        }
        settleWork=item
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:item)
    }
    func windowDidMove(_ notification:Notification) {
        guard let p=panel,let w=notification.object as? NSWindow,w===p,!positioning,let screen=p.screen ?? NSScreen.main else{return}
        let left=dockSide(p.frame,screen.visibleFrame,currentLeft:monitor.dockLeft)
        if left != monitor.dockLeft {monitor.dockLeft=left}
        if let d=detail,d.isVisible {d.setFrameOrigin(detailOrigin(p))}
        scheduleDock()
    }
    func windowDidChangeScreen(_ notification:Notification) {windowDidMove(notification)}
    func windowWillClose(_ notification: Notification) {
        if let w=notification.object as? NSWindow, w===panel { NSApp.terminate(nil) }
    }
}


private func nebulaBenchCpu()->Double{
    var u=rusage();getrusage(RUSAGE_SELF,&u)
    return Double(u.ru_utime.tv_sec)+Double(u.ru_utime.tv_usec)/1e6+Double(u.ru_stime.tv_sec)+Double(u.ru_stime.tv_usec)/1e6
}
private struct NebulaBenchView:View{
    let active:Bool
    let useNebula:Bool
    var body:some View {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        VStack(spacing:6){
            Text("TEST").font(.system(size:8))
            Orb(source:"Gemini",status:active ? "running":"queued",active:active,celebrate:false,tip:"local isolated test",quota:q,triStyle:true,nebulaStyle:useNebula,action:{})
            Orb(source:"GPT",status:active ? "running":"queued",active:active,celebrate:false,tip:"local isolated test",quota:q,triStyle:true,nebulaStyle:useNebula,action:{})
        }.padding(4).background(.black.opacity(0.7),in:RoundedRectangle(cornerRadius:12)).frame(width:84,height:190)
    }
}
if CommandLine.arguments.contains("--bench-nebula") || CommandLine.arguments.contains("--bench-effect16") {
    MainActor.assumeIsolated {
        let useNebula=CommandLine.arguments.contains("--bench-nebula")
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        let r=NSScreen.main!.visibleFrame
        let panel=NSPanel(contentRect:NSRect(x:r.minX+14,y:r.minY+18,width:84,height:190),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=false;panel.level = .floating
        panel.ignoresMouseEvents=true
        let host=NSHostingView(rootView:NebulaBenchView(active:true,useNebula:useNebula));panel.contentView=host;panel.orderFrontRegardless()
        var cpu0=0.0;var start=Date();var cpu1=0.0;var idle=Date()
        DispatchQueue.main.asyncAfter(deadline:.now()+2){cpu0=nebulaBenchCpu();start=Date()}
        DispatchQueue.main.asyncAfter(deadline:.now()+12){
            print(String(format:"active single-core CPU %.2f%%",100*(nebulaBenchCpu()-cpu0)/Date().timeIntervalSince(start)));fflush(stdout)
            host.rootView=NebulaBenchView(active:false,useNebula:useNebula)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+13){cpu1=nebulaBenchCpu();idle=Date()}
        DispatchQueue.main.asyncAfter(deadline:.now()+21){
            var u=rusage();getrusage(RUSAGE_SELF,&u)
            print(String(format:"idle single-core CPU %.2f%%",100*(nebulaBenchCpu()-cpu1)/Date().timeIntervalSince(idle)));print("peak RSS bytes",u.ru_maxrss);fflush(stdout)
            panel.orderOut(nil);app.terminate(nil)
        }
        app.run();exit(0)
    }
}

if let i=CommandLine.arguments.firstIndex(of:"--check-nebula-motion"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        func data(_ image:CGImage?)->Data? {guard let d=image?.dataProvider?.data else{return nil};return d as Data}
        let states=["running","thinking","awaiting_approval","completed","queued","unobserved"]
        let times=[0.0,0.38,0.81,1.32]
        var ok=true
        for state in states {
            for source in ["Gemini","GPT"] {
                let frames=times.compactMap{t -> Data? in
                    let renderer=ImageRenderer(content:NebulaFace(source:source,status:state,active:state=="running",quota:q,previewTime:t));renderer.scale=3
                    guard let image=renderer.cgImage else{return nil}
                    let rect=CGRect(x:(image.width-96)/2,y:(image.height-96)/2,width:96,height:96)
                    return data(image.cropping(to:rect))
                }
                // Long-period material should still move, even in the dim waiting state.
                let differences=zip(frames,frames.dropFirst()).map{a,b in
                    zip(a,b).reduce(0.0){sum,pair in sum+Double(abs(Int(pair.0)-Int(pair.1)))}/Double(max(1,a.count))
                }
                ok = ok && frames.count==4 && differences.allSatisfy{$0>0.08}
                print(source,state,"mean adjacent pixel differences:",differences)
            }
        }
        let view=VStack(alignment:.leading,spacing:8){
            ForEach(states,id:\.self){state in
                HStack(spacing:12){
                    Text(label(state)).font(.system(size:12,weight:.semibold)).foregroundColor(.white).frame(width:70,alignment:.leading)
                    ForEach(times,id:\.self){t in
                        NebulaFace(source:"Gemini",status:state,active:state=="running",quota:q,previewTime:t)
                    }
                }
            }
        }.padding(14).background(Color(red:0.08,green:0.12,blue:0.19))
        let renderer=ImageRenderer(content:view);renderer.scale=2
        if let img=renderer.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil) {
            CGImageDestinationAddImage(dest,img,nil);ok = CGImageDestinationFinalize(dest) && ok
        } else {ok=false}
        exit(ok ? 0:1)
    }
}
if CommandLine.arguments.contains("--check-completion-notice") {
    let now=Date(timeIntervalSince1970:1000)
    var n=CompletionNotice(started:now)
    let initial=n.visible(at:now) && n.visible(at:now.addingTimeInterval(89.99)) && !n.visible(at:now.addingTimeInterval(90))
    n.acknowledge(at:now.addingTimeInterval(12))
    let once=n.deadline==now.addingTimeInterval(15) && n.visible(at:now.addingTimeInterval(14.9)) && !n.visible(at:now.addingTimeInterval(15))
    n.acknowledge(at:now.addingTimeInterval(14))
    let unchanged=n.deadline==now.addingTimeInterval(15)
    var late=CompletionNotice(started:now);late.acknowledge(at:now.addingTimeInterval(89))
    let cap=late.deadline==now.addingTimeInterval(90)
    let another=CompletionNotice(started:now.addingTimeInterval(16))
    let ok=initial && once && unchanged && cap && another.id != n.id && another.visible(at:now.addingTimeInterval(16))
    print(ok ? "90s max / viewed +3s / repeated hover and new completion isolation OK":"Completion notice test FAILED");exit(ok ? 0:1)
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-completion-notice"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        let view=HStack(spacing:12){
            ForEach([false,true],id:\.self){light in
                VStack(spacing:8){
                    Text(light ? "浅色 · 白描边":"深色 · 深描边").font(.system(size:12,weight:.medium))
                    HStack(spacing:10){
                        Orb(source:"GPT",status:"completed",active:false,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,showCompletion:true)
                        Orb(source:"GPT",status:"completed",active:false,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,showCompletion:false)
                        Orb(source:"Gemini",status:"awaiting_approval",active:false,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,showCompletion:false)
                    }
                    Text("待查看       已确认       待审批").font(.system(size:9))
                }.padding(16).foregroundColor(light ? .black:.white).background(light ? Color.white:Color(red:0.08,green:0.12,blue:0.20)).environment(\.colorScheme,light ? .light:.dark)
            }
        }
        let r=ImageRenderer(content:view);r.scale=3
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Theme and completion preview rendered");exit(0)}}
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-badge-theme") {
    MainActor.assumeIsolated {
        let light=NSColor(badgeOutline(.light)).usingColorSpace(.deviceRGB)
        let dark=NSColor(badgeOutline(.dark)).usingColorSpace(.deviceRGB)
        let ok=(light?.redComponent ?? 0)>0.95 && (light?.greenComponent ?? 0)>0.95 && (light?.blueComponent ?? 0)>0.95 && (dark?.redComponent ?? 1)<0.15 && (dark?.greenComponent ?? 1)<0.15 && (dark?.blueComponent ?? 1)<0.15
        print(ok ? "Shared light white / dark deep outline OK" : "Badge theme test FAILED");exit(ok ? 0:1)
    }
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-all-badge-themes"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:8,resetAt:nil),weekly:QuotaWindow(remaining:4,resetAt:nil))
        let states=["completed","awaiting_approval","blocked","failed","auth_required","rate_limited","rejected","running","skipped"]
        let v=VStack(spacing:8){ForEach([true,false],id:\.self){light in
            VStack(spacing:6){
                Text(light ? "LIGHT":"DARK").font(.system(size:12,weight:.bold))
                ForEach([true,false],id:\.self){compact in
                    HStack(spacing:3){ForEach(states,id:\.self){state in
                        VStack(spacing:1){
                            Orb(source:"GPT",status:state,active:state=="running",celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:compact,action:{},compact:compact,showCompletion:true)
                            Text(state).font(.system(size:8)).frame(width:73)
                        }
                    }}
                }
            }.padding(8).foregroundColor(light ? .black:.white).background(light ? Color(red:0.84,green:0.85,blue:0.87):Color(red:0.08,green:0.12,blue:0.20)).environment(\.colorScheme,light ? .light:.dark)
        }}.padding(8)
        let r=ImageRenderer(content:v);r.scale=2
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("All badge state theme preview rendered");exit(0)}}
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-quota-recovery") {
    let now=100000.0
    let valid=QuotaSample(readAt:now-100,fiveHour:QuotaWindow(remaining:94,resetAt:now+900),weekly:QuotaWindow(remaining:98,resetAt:now+5000))
    let expired=QuotaSample(readAt:now-1801,fiveHour:valid.fiveHour,weekly:valid.weekly)
    let reset=QuotaSample(readAt:now-100,fiveHour:QuotaWindow(remaining:95,resetAt:now-1),weekly:valid.weekly)
    let old=quotaForDisplay(valid,now:now,failed:true)
    let encoded=try! JSONEncoder().encode(valid)
    let decoded=try! JSONDecoder().decode(QuotaSample.self,from:encoded)
    let ok=old?.isStale==true && old?.fiveHour?.remaining==94 && quotaForDisplay(valid,now:now,failed:false)?.isStale==false && quotaForDisplay(expired,now:now,failed:true)==nil && quotaForDisplay(reset,now:now,failed:true)==nil && quotaRetryDelay(0)==300 && quotaRetryDelay(1)==75 && quotaRetryDelay(2)==150 && quotaRetryDelay(3)==300 && decoded.weekly?.remaining==98 && nebulaQuotaText(old).contains("待刷新")
    print(ok ? "Authenticated quota cache, stale warning, reset expiry, bounded retry OK":"Quota recovery FAILED");exit(ok ? 0:1)
}
if CommandLine.arguments.contains("--check-docking") {
    let screen=CGRect(x:100,y:20,width:1440,height:900)
    let size=CGSize(width:82,height:128)
    let start=CGRect(origin:CGPoint(x:700,y:470),size:size)
    let l=dockFrame(start,screen,left:true),r=dockFrame(start,screen,left:false)
    let lp=panelPlacement(orb:l,screen:screen,left:true),rp=panelPlacement(orb:r,screen:screen,left:false)
    let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
    let edge=CGRect(x:-1800,y:-120,width:1800,height:960)
    let external=dockFrame(CGRect(x:-1799,y:1000,width:82,height:128),edge,left:true)
    let ok=l.minX==100 && r.maxX==1540 && l.midY==r.midY && dockSide(l,screen,currentLeft:false) && !dockSide(r,screen,currentLeft:true) && lp.onRight && !rp.onRight && lp.origin.x==l.maxX+12 && rp.origin.x+336==r.minX-12 && lp.entryX==lp.origin.x-10 && rp.entryX==rp.origin.x+10 && external.minX == -1800 && external.maxY==edge.maxY-1 && nebulaQuotaText(q,mirrored:true)=="右弧 5小时 74% · 左弧 周 62%"
    print(ok ? "Left/right dock, external screen, popover and quota labels OK":"Dock test FAILED");exit(ok ? 0:1)
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-docking"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:Date().timeIntervalSince1970,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        let models=[Monitor(),Monitor()]
        for (j,m) in models.enumerated(){m.dockLeft=j==0;m.dualDisplay=true;m.triStyle=true;m.nebulaStyle=true;m.quotas=["Gemini":q,"GPT":q];m.highlightedAgent="GPT"}
        func balls(_ left:Bool)->some View {
            ZStack(alignment:left ? .topLeading:.topTrailing){
                CrescentLink(mode:.down,previewTime:0.55,mirrored:left)
                VStack(spacing:4){
                    Orb(source:"Gemini",status:"running",active:true,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,linked:true,mirrored:left)
                    Orb(source:"GPT",status:"completed",active:false,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,linked:true,mirrored:left)
                }.padding(4).frame(width:66,height:128,alignment:.top)
            }.frame(width:82,height:128)
        }
        let view=VStack(spacing:14){
            ForEach(0..<2,id:\.self){j in
                VStack(spacing:4){
                    Text(j==0 ? "左侧贴边 / 向右展开":"右侧贴边 / 向左展开").font(.system(size:12)).foregroundStyle(.white)
                    HStack(spacing:12){
                        if j==0 {balls(true);MonitorView(model:models[j],close:{},preview:true).environment(\.colorScheme,.dark);Spacer(minLength:0)}
                        else {Spacer(minLength:0);MonitorView(model:models[j],close:{},preview:true).environment(\.colorScheme,.dark);balls(false)}
                    }.frame(width:470,height:380).background(Color(red:0.08,green:0.12,blue:0.20))
                }
            }
        }.padding(8).background(Color.black)
        let r=ImageRenderer(content:view);r.scale=2
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Docking preview rendered");exit(0)}}
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-relay-crescent") {
    MainActor.assumeIsolated {
        let m=Monitor(),q=RelayMoment(age:0.3),b=RelayMoment(age:1.7)
        let g=Job(id:"g",name:"test",status:"running",model:"antigravity:gemini",stage:0)
        let p=Job(id:"p",name:"test",status:"running",model:"codex:test",stage:1)
        m.connected=true
        m.pipelines=[Pipeline(id:"alone",name:"test",status:"running",created:nil,tasks:[g])]
        var ok=m.collaborationMode == .none && q.center && q.coreDraw>0 && !b.center && b.badgeDraw>0 && RelayMoment(age:1.95).badgeScale==1
        m.pipelines=[Pipeline(id:"actual",name:"test",status:"running",created:nil,tasks:[g,p])]
        ok = ok && m.collaborationMode == .both
        m.pipelines=[];m.handoff=HandoffState(id:"real",phase:"to_gpt",timestamp:Date().timeIntervalSince1970)
        ok = ok && m.collaborationMode == .down
        m.handoff=HandoffState(id:"real",phase:"to_gemini",timestamp:Date().timeIntervalSince1970)
        ok = ok && m.collaborationMode == .up
        m.handoff=HandoffState(id:"real",phase:"gemini_working",timestamp:Date().timeIntervalSince1970)
        ok = ok && m.collaborationMode == .resting
        m.handoff=HandoffState(id:"real",phase:"completed",timestamp:Date().timeIntervalSince1970)
        ok = ok && m.collaborationMode == .none
        print(ok ? "Relay 1.4s core / 0.46s badge, actual collaboration only, direction and no independent link OK":"Relay/crescent test FAILED");exit(ok ? 0:1)
    }
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-relay-crescent"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        let times=[0.05,0.26,0.52,0.90,1.35,1.48,1.70,1.95]
        let flows:[CrescentFlow]=[.resting,.down,.up,.both,.none]
        let view=VStack(alignment:.leading,spacing:12){
            HStack(spacing:10){
                ForEach(times,id:\.self){t in VStack{
                    Text(String(format:"%.2fs",t)).font(.system(size:10)).foregroundStyle(.white)
                    Orb(source:"GPT",status:"completed",active:false,celebrate:true,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,relayPreview:t)
                }}
            }
            HStack(spacing:12){
                ForEach(0..<flows.count,id:\.self){i in
                    VStack{
                        Text(["静协作","向下","向上","双向","独立"][i]).font(.system(size:10)).foregroundStyle(.white)
                        ZStack(alignment:.topTrailing){
                            CrescentLink(mode:flows[i],previewTime:0.55)
                            VStack(spacing:4){
                                Orb(source:"Gemini",status:"running",active:true,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,linked:flows[i] != .none)
                                Orb(source:"GPT",status:"running",active:true,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true,linked:flows[i] != .none)
                            }.padding(4).frame(width:66,height:128,alignment:.top)
                        }.frame(width:82,height:128)
                    }
                }
            }
        }.padding(12).background(Color(red:0.08,green:0.12,blue:0.20))
        let r=ImageRenderer(content:view);r.scale=3
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Relay / real geometry preview rendered");exit(0)}}
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-motion-details") {
    let w=NebulaMotionState("running",active:true),t=NebulaMotionState("thinking",active:false),a=NebulaMotionState("awaiting_approval",active:false),d=NebulaMotionState("completed",active:false),i=NebulaMotionState("unobserved",active:false)
    let ok=w.charge==1.8 && t.charge==3.4 && a.charge==nil && a.aura==1.6 && d.spinA==8.5 && i.spinA==16 && i.interval(low:false)==0.25 && i.interval(low:true)==0.08 && !NebulaQuotaArc(left:true,fraction:0.7).path(in:CGRect(x:0,y:0,width:50,height:50)).isEmpty && NebulaQuotaArc(left:true,fraction:0).path(in:CGRect(x:0,y:0,width:50,height:50)).isEmpty
    print(ok ? "All five HTML motion profiles / low warning / zero quota geometry OK":"Motion detail test FAILED");exit(ok ? 0:1)
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-motion-details"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        let low=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:8,resetAt:nil),weekly:QuotaWindow(remaining:16,resetAt:nil))
        let times=[0.0,0.45,0.9,1.35]
        let view=VStack(alignment:.leading,spacing:8) {
            ForEach(["running","thinking","awaiting_approval","completed","queued","hover","low"],id:\.self){st in
                HStack(spacing:12){
                    Text(st=="hover" ? "悬停":st=="low" ? "低额度":label(st)).font(.system(size:12,weight:.semibold)).foregroundColor(.white).frame(width:70,alignment:.leading)
                    ForEach(times,id:\.self){t in
                        NebulaFace(source:"Gemini",status:st=="hover" || st=="low" ? "queued":st,active:st=="running",quota:st=="low" ? low:q,previewTime:t,hoverOverride:st=="hover")
                    }
                }
            }
        }.padding(14).background(Color(red:0.08,green:0.12,blue:0.20))
        let r=ImageRenderer(content:view);r.scale=2
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Detail state preview rendered");exit(0)}}
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-compact-orbs") {
    let compact=orbPanelSize(tri:true,nebula:true,dual:true)
    let single=orbPanelSize(tri:true,nebula:true,dual:false)
    let old=orbPanelSize(tri:true,nebula:false,dual:true)
    let ok=compact==CGSize(width:82,height:128) && single==CGSize(width:66,height:66) && old==CGSize(width:84,height:216) && 4+58+4+58+4==128
    print(ok ? "Compact 82×128 (16px left arc margin) / 66×66; exact 12px visual gap; legacy unchanged":"Compact layout test FAILED");exit(ok ? 0:1)
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-compact-orbs"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:84,resetAt:nil),weekly:QuotaWindow(remaining:50,resetAt:nil))
        let p=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:89,resetAt:nil),weekly:QuotaWindow(remaining:98,resetAt:nil))
        let view=HStack(spacing:24) {
            ForEach([false,true],id:\.self){light in
                VStack(spacing:0){
                    Orb(source:"Gemini",status:"queued",active:false,celebrate:false,tip:"preview",quota:q,triStyle:true,nebulaStyle:true,action:{},compact:true)
                    CompactTransferLink(active:false,reverse:false)
                    Orb(source:"GPT",status:"unobserved",active:false,celebrate:false,tip:"preview",quota:p,triStyle:true,nebulaStyle:true,action:{},compact:true)
                }.padding(4).frame(width:66,height:128).background(light ? Color.white:Color(red:0.08,green:0.12,blue:0.20))
            }
        }.padding(12).background(Color.gray.opacity(0.3))
        let r=ImageRenderer(content:view);r.scale=3
        if let img=r.cgImage,let d=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){
            CGImageDestinationAddImage(d,img,nil);if CGImageDestinationFinalize(d){print("Compact dual preview rendered");exit(0)}
        }
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-product-settings") {
 MainActor.assumeIsolated {
    let suite="local.agentorb.test."+UUID().uuidString
    guard let d=UserDefaults(suiteName:suite) else{exit(1)}
    defer{d.removePersistentDomain(forName:suite)}
    d.set(false,forKey:"AgentFlowDualDisplay");d.set(true,forKey:"AgentFlowDockLeft")
    let migrated=OrbSettings.load(d)
    var ok=migrated.visible==["Gemini"] && migrated.dockLeft && migrated.size==100
    var cfg=OrbSettings()
    cfg.setVisible("Gemini",false);ok=ok && cfg.visible==["GPT"]
    cfg.setVisible("GPT",false);ok=ok && cfg.visible==["GPT"]
    cfg.setVisible("Gemini",true);ok=ok && cfg.visible==["Gemini","GPT"]
    cfg.reverseOrder();ok=ok && cfg.visible==["GPT","Gemini"]
    cfg.size=90;cfg.dockLeft=true;cfg.showHistory=true;cfg.save(d)
    let restored=OrbSettings.load(d);ok=ok && cfg==restored && restored.scale==0.9
    d.set(["GPT","GPT","untrusted"],forKey:"AgentOrbOrder");d.set(1000,forKey:"AgentOrbSizePercent")
    let invalid=OrbSettings.load(d);ok=ok && invalid.order==["GPT","Gemini"] && invalid.size==100
    let dual=orbPanelSize(tri:true,nebula:true,dual:true),single=orbPanelSize(tri:true,nebula:true,dual:false)
    ok=ok && dual==CGSize(width:82,height:128) && single==CGSize(width:66,height:66)
    ok=ok && CrescentFlow.down.ordered(true) == .up && CrescentFlow.up.ordered(true) == .down && CrescentFlow.both.ordered(true) == .both && CrescentFlow.none.ordered(true) == .none
    let m=Monitor();m.dualDisplay=false;m.singleProvider="GPT";m.agentOrder=["GPT","Gemini"];m.orbSizePercent=110
    ok=ok && m.visibleProviders==["GPT"] && m.orbScale==1.1
    print(ok ? "PASS: migrated preferences, single GPT/AG, cannot hide last, reorder and direction, size bounds, persistence and unchanged default geometry" : "Settings test FAILED");exit(ok ? 0:1)
 }
}
if CommandLine.arguments.contains("--check-completion-semantics") {
 MainActor.assumeIsolated {
    let producer=Job(id:"producer",name:"test production",status:"completed",model:"antigravity:gemini",stage:0,agentId:"mcp-antigravity-producer-v1")
    let review=Job(id:"review",name:"test review",status:"completed",model:"codex:gpt",stage:0,agentId:"mcp-gpt-reviewer",reviewVerdict:"REPAIR_REQUIRED")
    let passReview=Job(id:"review2",name:"test review",status:"completed",model:"codex:gpt",stage:0,agentId:"mcp-gpt-reviewer",reviewVerdict:"PASS")
    let independent=Job(id:"solo",name:"test solo",status:"completed",model:"codex:gpt",stage:0)
    let p=Pipeline(id:"p",name:"producer",status:"completed",created:nil,tasks:[producer],description:"原主导者 → 制作执行 → 原主导者验收")
    let r=Pipeline(id:"r",name:"review",status:"completed",created:nil,tasks:[review],description:"原执行者 → 独立审核 → 原执行者处理反馈")
    let r2=Pipeline(id:"r2",name:"review pass",status:"completed",created:nil,tasks:[passReview],description:"原执行者 → 独立审核 → 原执行者处理反馈")
    let solo=Pipeline(id:"s",name:"solo",status:"completed",created:nil,tasks:[independent])
    var ok=completionKindFor(p,producer) == .handoff && completionKindFor(r,review) == .needsRepair && completionKindFor(r2,passReview) == .handoff && completionKindFor(solo,independent) == .execution
    ok=ok && explicitReviewVerdict("**REPAIR_REQUIRED**\ncorrect this")=="REPAIR_REQUIRED" && explicitReviewVerdict("PASS\nactual")=="PASS" && explicitReviewVerdict("PASSAGE")==nil && explicitReviewVerdict("not PASS")==nil
    let raw=(try? JSONSerialization.data(withJSONObject:["id":"fixture","name":"test","status":"completed","model":"codex:gpt","stage":0,"agentId":"mcp-gpt-reviewer","output":"REPAIR_REQUIRED\nnot accepted"])) ?? Data()
    let decoded=try? JSONDecoder().decode(Job.self,from:raw)
    ok=ok && decoded?.reviewVerdict=="REPAIR_REQUIRED"
    let now=Date().timeIntervalSince1970
    let pass=HandoffState(id:"production-qa",phase:"production_pass",timestamp:now,producer:"Gemini")
    let retry=HandoffState(id:"production-qa-retry",phase:"production_repair_requested",timestamp:now,producer:"Gemini")
    ok=ok && newHandoffCompletions([:],[pass],now:now)==["GPT"] && newHandoffCompletions([:],[retry],now:now).isEmpty && retry.state("GPT")=="repair_required" && statusHue("repair_required") == .attention
    let old=Pipeline(id:"p",name:"producer",status:"running",created:nil,tasks:[Job(id:"producer",name:"test",status:"running",model:"antigravity:gemini",stage:0,agentId:"mcp-antigravity-producer-v1")],description:"原主导者 → 制作执行 → 原主导者验收")
    ok=ok && newStageCompletions([old],[p])["Gemini"] == .handoff && newStageCompletions([],[p]).isEmpty
    let notice=CompletionNotice(started:Date(),kind:.handoff)
    ok=ok && notice.kind != .verified && CompletionKind.verified.priority>CompletionKind.handoff.priority
    print(ok ? "PASS: execution, stage done, review-return needs repair, reviewer PASS not final acceptance, actual audit pass separate" : "Completion semantics test FAILED");exit(ok ? 0:1)
 }
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-product-settings"),CommandLine.arguments.count>i+1 {
 MainActor.assumeIsolated {
    let m=Monitor();m.dualDisplay=true;m.agentOrder=["Gemini","GPT"];m.orbSizePercent=100;m.showHistoryStats=false
    let v=OrbSettingsView(model:m,apply:{_ in},close:{},preview:true).padding(10).background(Color(NSColor.windowBackgroundColor)).environment(\.colorScheme,.light)
    let r=ImageRenderer(content:v);r.scale=2
    if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Settings preview rendered");exit(0)}}
    exit(1)
 }
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-product-orbs"),CommandLine.arguments.count>i+1 {
 MainActor.assumeIsolated {
    let one=Monitor(),two=Monitor(),reverse=Monitor()
    one.dualDisplay=false;one.singleProvider="GPT";one.orbSizePercent=90
    two.dualDisplay=true;two.agentOrder=["Gemini","GPT"];two.orbSizePercent=100
    reverse.dualDisplay=true;reverse.agentOrder=["GPT","Gemini"];reverse.orbSizePercent=110
    let v=HStack(alignment:.top,spacing:20){ForEach(Array([one,two,reverse].enumerated()),id:\.offset){_,m in OrbMonitorView(model:m,toggleLayout:{},toggleStyle:{},toggleNebulaStyle:{},hoverDetails:{_,_ in},preview:true)}}.padding(20).background(Color(NSColor.windowBackgroundColor))
    let r=ImageRenderer(content:v);r.scale=2
    if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil){CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Orb settings layout preview rendered");exit(0)}}
    exit(1)
 }
}
if CommandLine.arguments.contains("--check-interaction-complete") {
 MainActor.assumeIsolated {
  var h=HoverPanelIntent()
  var ok = !h.wantsVisible && h.focusedAgent==nil
  h.orb("Gemini",true);ok = ok && h.focusedAgent=="Gemini" && h.wantsVisible
  h.orb("Gemini",false);ok = ok && h.focusedAgent=="Gemini" && !h.wantsVisible
  h.panel(true);ok = ok && h.focusedAgent=="Gemini"
  h.card("GPT",true);ok = ok && h.focusedAgent=="GPT" && h.wantsVisible
  h.card("Gemini",false);ok = ok && h.focusedAgent=="GPT"
  h.card("Gemini",true);h.card("GPT",false);ok = ok && h.focusedAgent=="Gemini"
  h.card("Gemini",false);ok = ok && h.focusedAgent=="Gemini" && h.panelInside
  h.panel(false);ok = ok && hoverExitAction(h,reviewAwayAge:0,bridgeRemaining:0.3,insideBridge:true) == .bridge
  ok = ok && hoverExitAction(h,reviewAwayAge:0,bridgeRemaining:-0.1,insideBridge:true) == .dismiss
  ok = ok && hoverExitAction(h,reviewAwayAge:0,bridgeRemaining:0.3,insideBridge:false) == .dismiss
  h.clearFocus();ok = ok && h.focusedAgent==nil
  h.orb("GPT",true);h.orb("GPT",false);h.panel(true);h.card("Gemini",true);h.review(true);h.panel(false)
  ok = ok && h.reviewHolding && hoverExitAction(h,reviewAwayAge:2,bridgeRemaining:0,insideBridge:false) == .reviewGrace
  ok = ok && hoverExitAction(h,reviewAwayAge:8,bridgeRemaining:0,insideBridge:false) == .dismiss
  h.panel(true);ok = ok && hoverExitAction(h,reviewAwayAge:10,bridgeRemaining:0,insideBridge:false) == .keep
  h.close();h.card("GPT",true);h.panel(true)
  ok = ok && !h.wantsVisible && h.focusedAgent==nil && !h.reviewHolding
  h.orb("GPT",true);ok = ok && h.wantsVisible && h.focusedAgent=="GPT"
  h.card("Gemini",true);h.orb("GPT",false);ok = ok && h.focusedAgent=="Gemini"
  let r=CGRect(x:100,y:300,width:82,height:128),d=CGRect(x:194,y:200,width:336,height:368)
  let d2=CGRect(x:-248,y:200,width:336,height:368)
  ok = ok && hoverBridgeContains(CGPoint(x:188,y:365),orb:r,detail:d)
  ok = ok && hoverBridgeContains(CGPoint(x:94,y:365),orb:r,detail:d2)
  ok = ok && !hoverBridgeContains(CGPoint(x:188,y:500),orb:r,detail:d) && !hoverBridgeContains(CGPoint(x:40,y:365),orb:r,detail:d)
  let review=PanelReviewState();let ticket=UUID();review.requestID=ticket;review.working=true;review.dismiss()
  ok = ok && review.requestID==nil && !review.working
  review.requestID=UUID();review.working=true;review.submitting=true;review.dismiss()
  ok = ok && review.requestID==nil && review.working && review.submitting
  ok = ok && statusHue("failed") == .error && statusHue("rejected") == .error && statusHue("awaiting_approval") == .attention && statusHue("rate_limited") == .attention && statusHue("blocked") == .attention && statusHue("unobserved") == .neutral
  ok = ok && NebulaMotionState("running",active:true) == .working && NebulaMotionState("queued",active:false) == .idle
  print(ok ? "PASS: bidirectional hover, late exit, focus in gap, both docks, bounded exit, explicit approval hold and cancellation, color semantics independent of work": "Interaction test FAILED");exit(ok ? 0:1)
 }
}
if CommandLine.arguments.contains("--check-hover-panel") {
    var s=HoverPanelIntent()
    var ok = !s.wantsVisible
    s.orb("Gemini",true);ok = ok && s.wantsVisible && s.agent=="Gemini"
    s.orb("GPT",true);s.orb("Gemini",false);ok = ok && s.wantsVisible && s.agent=="GPT"
    s.orb("GPT",false);s.panel(true);ok = ok && s.wantsVisible && s.agent==nil
    s.panel(false);ok = ok && !s.wantsVisible
    s.orb("Gemini",true);s.orb("Gemini",false);ok = ok && !s.wantsVisible
    s.orb("Gemini",true);s.panel(true);s.orb("Gemini",false);ok = ok && s.wantsVisible
    s.panel(false);ok = ok && !s.wantsVisible
    s.close();ok = ok && !s.wantsVisible
    s.orb("GPT",true);s.close();ok = ok && !s.wantsVisible
    s.orb("GPT",false);s.orb("GPT",true);ok = ok && s.wantsVisible
    print(ok ? "Hover open / agent switch / late exit / panel bridge / unpinned close OK":"Hover state test FAILED")
    exit(ok ? 0:1)
}
if CommandLine.arguments.contains("--check-final-approval") {
    let good=ApprovalDetail(id:"test-1",name:"test",status:"awaiting_approval",model:"codex:test",approval:"manual",pendingQuestions:0,input:"Test only")
    let bad=ApprovalDetail(id:"test-1",name:"test",status:"awaiting_approval",model:"codex:test",approval:"manual",pendingQuestions:1,input:"Test only")
    let done=ApprovalDetail(id:"test-1",name:"test",status:"completed",model:"codex:test",approval:"manual",pendingQuestions:0,input:"Test only")
    let changed=ApprovalDetail(id:"test-1",name:"test",status:"awaiting_approval",model:"codex:test",approval:"manual",pendingQuestions:0,input:"Changed scope")
    let ok=good.canApprove && !bad.canApprove && !done.canApprove && changed != good
    print(ok ? "Manual approval guard / changed scope / tool request isolation OK":"Approval guard FAILED");exit(ok ? 0:1)
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-final-panel"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let m=Monitor()
        m.connected=true;m.updated=Date();m.highlightedAgent=CommandLine.arguments.contains("--preview-gpt-focus") ? "GPT":"Gemini"
        m.quotas=["Gemini":QuotaSample(readAt:Date().timeIntervalSince1970,fiveHour:QuotaWindow(remaining:88,resetAt:Date().timeIntervalSince1970+3600),weekly:QuotaWindow(remaining:79,resetAt:Date().timeIntervalSince1970+86400)),"GPT":QuotaSample(readAt:Date().timeIntervalSince1970,fiveHour:QuotaWindow(remaining:74,resetAt:Date().timeIntervalSince1970+3600),weekly:QuotaWindow(remaining:62,resetAt:Date().timeIntervalSince1970+86400))]
        m.pipelines=[Pipeline(id:"preview",name:"仅布局测试",status:"running",created:nil,tasks:[Job(id:"gem",name:"模拟执行中",status:"running",model:"antigravity:gemini",stage:0),Job(id:"gpt",name:"模拟待确认",status:"awaiting_approval",model:"codex:gpt",stage:1,approval:"manual",pendingQuestions:0)]),Pipeline(id:"preview-history",name:"仅布局测试历史",status:"completed",created:"2026-01-01",tasks:[Job(id:"pg",name:"模拟制作",status:"completed",model:"antigravity:gemini",stage:0,tokens:1383,duration:"235.5s"),Job(id:"pp",name:"模拟审核",status:"completed",model:"codex:gpt",stage:1,tokens:23691,duration:"24.7s")])]
        let v=HStack(spacing:12){MonitorView(model:m,close:{},preview:true).environment(\.colorScheme,.dark);MonitorView(model:m,close:{},preview:true).environment(\.colorScheme,.light)}.padding(12)
        let r=ImageRenderer(content:v);r.scale=2
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil) {
            CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Panel preview rendered");exit(0)}
        }
        exit(1)
    }
}
if CommandLine.arguments.contains("--check-nebula") {
    let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
    let u=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:0,resetAt:nil))
    let bad=QuotaWindow(remaining:101,resetAt:nil)
    let pro=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:62,resetAt:nil),weeklyOnly:true)
    let zero=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:0,resetAt:nil),weeklyOnly:true)
    let conflicting=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil),weeklyOnly:true)
    let invalid=QuotaSample(readAt:0,fiveHour:nil,weekly:bad,weeklyOnly:true)
    let rect=CGRect(x:0,y:0,width:50,height:50)
    let full=NebulaQuotaArc(left:true,fraction:1,full:true).path(in:rect)
    let ok=nebulaQuotaText(q)=="左弧 5小时 74% · 右弧 周 62%" && nebulaQuotaText(u)=="左弧 5小时 未知 · 右弧 周 0%" && nebulaRemaining(bad)==nil && pro.singleWeekly && zero.singleWeekly && !u.singleWeekly && !conflicting.singleWeekly && !invalid.singleWeekly && nebulaQuotaText(pro)=="整环 周 62%" && nebulaQuotaText(zero)=="整环 周 0%" && pro.tooltip.contains("整环") && full.boundingRect.width>44 && full.boundingRect.height>44 && NebulaQuotaArc(left:true,fraction:0,full:true).path(in:rect).isEmpty
    print(ok ? "Dual quota, weekly-only geometry, zero and unknown data OK" : "Nebula quota test FAILED")
    exit(ok ? 0:1)
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-adaptive-quota"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let plus=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        let pro=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:62,resetAt:nil),weeklyOnly:true)
        let full=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:100,resetAt:nil),weeklyOnly:true)
        let zero=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:0,resetAt:nil),weeklyOnly:true)
        let cases=[("Plus",plus),("Pro 62%",pro),("Pro 100%",full),("Pro 0%",zero)]
        let view=HStack(spacing:16) {
            ForEach(cases.indices,id:\.self){j in
                VStack(spacing:8){
                    Text(cases[j].0).font(.system(size:11,weight:.medium)).foregroundStyle(.white)
                    NebulaFace(source:"GPT",status:"queued",active:false,quota:cases[j].1,previewTime:0.6,hoverOverride:true)
                    NebulaFace(source:"GPT",status:"running",active:true,quota:cases[j].1,previewTime:0.6)
                }.frame(width:78)
            }
        }.padding(16).background(Color(red:0.08,green:0.12,blue:0.20))
        let r=ImageRenderer(content:view);r.scale=3
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil) {
            CGImageDestinationAddImage(dest,img,nil);if CGImageDestinationFinalize(dest){print("Adaptive quota preview rendered");exit(0)}
        }
        exit(1)
    }
}
if let i=CommandLine.arguments.firstIndex(of:"--preview-nebula"),CommandLine.arguments.count>i+1 {
    MainActor.assumeIsolated {
        let q=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:74,resetAt:nil),weekly:QuotaWindow(remaining:62,resetAt:nil))
        let u=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:88,resetAt:nil),weekly:QuotaWindow(remaining:79,resetAt:nil))
        let view=HStack(spacing:20) {
            ForEach([false,true],id:\.self){light in
                VStack(spacing:8){
                    Orb(source:"Gemini",status:"running",active:true,celebrate:false,tip:"预览",quota:u,triStyle:true,nebulaStyle:true,action:{})
                    Orb(source:"GPT",status:"unobserved",active:false,celebrate:false,tip:"预览",quota:q,triStyle:true,nebulaStyle:true,action:{})
                }.padding(12).background(light ? Color(red:0.86,green:0.89,blue:0.92):Color(red:0.08,green:0.12,blue:0.20),in:RoundedRectangle(cornerRadius:12))
            }
        }.padding(14).background(Color(red:0.12,green:0.14,blue:0.19))
        let r=ImageRenderer(content:view);r.scale=2
        if let img=r.cgImage,let dest=CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[i+1]) as CFURL,"public.png" as CFString,1,nil) {
            CGImageDestinationAddImage(dest,img,nil)
            if CGImageDestinationFinalize(dest){print("Nebula preview rendered");exit(0)}
        }
        exit(1)
    }
}

if CommandLine.arguments.contains("--check-ag-state") {
    let now=Date().timeIntervalSince1970
    let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    let a=f.string(from:Date(timeIntervalSince1970:now-15)).replacingOccurrences(of:"T",with:" ")
    let b=f.string(from:Date(timeIntervalSince1970:now-900))
    guard recentAGTime(a,now:now),!recentAGTime(b,now:now),!recentAGTime("invalid",now:now) else{exit(1)}
    let ag=readAGActivity()
    print("Antigravity read-only activity: available=\(ag.available) running=\(ag.running) waiting=\(ag.waiting.count) partial=\(ag.partial)")
    exit(ag.available ? 0:2)
}
if CommandLine.arguments.contains("--check-quota") {
    let a=QuotaSample(readAt:0,fiveHour:QuotaWindow(remaining:82,resetAt:nil),weekly:QuotaWindow(remaining:20,resetAt:nil))
    let b=QuotaSample(readAt:0,fiveHour:nil,weekly:QuotaWindow(remaining:88,resetAt:nil))
    let c=QuotaSample(readAt:0,fiveHour:nil,weekly:nil)
    let ok=a.lower==20 && b.lower==88 && c.lower==nil
    print(ok ? "Quota ring uses minimum valid remaining window; missing remains unknown" : "Quota test FAILED")
    exit(ok ? 0 : 1)
}
if CommandLine.arguments.contains("--check-workload-metrics") {
 MainActor.assumeIsolated {
  let now=Date()
  let m=Monitor();m.connected=true;m.updated=now
  let g=Job(id:"g",name:"mock AG",status:"running",model:"antigravity:gemini",stage:0,agentId:"mcp-antigravity-producer-v1")
  let review=Job(id:"r",name:"mock GPT",status:"running",model:"codex:gpt",stage:0,agentId:"mcp-gpt-reviewer")
  let stale=Job(id:"s",name:"old approval",status:"awaiting_approval",model:"codex:gpt",stage:0,approval:"manual",pendingQuestions:1)
  let done=Job(id:"d",name:"done",status:"completed",model:"codex:gpt",stage:0,tokens:23691,inputTokens:23283,outputTokens:408,duration:"24.7s")
  let p=Pipeline(id:"p",name:"one",status:"running",created:"3",tasks:[g],description:"原主导者 → 制作执行 → 原主导者验收")
  let q=Pipeline(id:"q",name:"two",status:"running",created:"2",tasks:[review],description:"原执行者 → 独立审核 → 原执行者处理反馈")
  let old=Pipeline(id:"old",name:"old",status:"completed",created:"1",tasks:[stale,done])
  m.pipelines=[p,q,old]
  let count=m.workload("Gemini").running==1 && m.workload("GPT").running==1 && m.workload("GPT").waiting==0
  let noMixedLink=m.activeHandoffCount==2 && m.collaborationMode == .none
  let noStaleApproval=m.providerStatus("GPT").0=="running" && m.pendingApprovals.isEmpty
  let metric=m.recentTaskMetric("GPT")?.contains("24.7s")==true && m.recentTaskMetric("GPT")?.contains("Token")==true
  m.updated=now.addingTimeInterval(-20)
  let staleHidden = !m.flowFresh && m.workload("GPT").running==0 && m.recentTaskMetric("GPT")==nil && m.collaborationMode == .none
  let pipeEligible = ApprovalPipelineIdentity(id:"mock",status:"awaiting_approval").canOfferApproval && !ApprovalPipelineIdentity(id:"mock",status:"paused").canOfferApproval && !ApprovalPipelineIdentity(id:"mock",status:"completed").canOfferApproval
  let safe = count && noMixedLink && noStaleApproval && metric && staleHidden && pipeEligible
  print(safe ? "PASS: workload counts, no ambiguous multi-link, stale approval ignored, real reported metrics, stale remote status withheld" : "Workload test FAILED: "+String([count,noMixedLink,noStaleApproval,metric,staleHidden].description))
  exit(safe ? 0:1)
 }
}
if CommandLine.arguments.contains("--check-concurrent-handoff") {
    MainActor.assumeIsolated {
        let now=Date().timeIntervalSince1970
        let active=Pipeline(id:"other",name:"other run",status:"running",created:"3",tasks:[Job(id:"a",name:"other AG",status:"running",model:"antigravity:gemini-4-neon",stage:0,agentId:"mcp-antigravity-producer-v1")],description:"原主导者 → 制作执行 → 原主导者验收")
        let m=Monitor();m.connected=true;m.pipelines=[active]
        let h=HandoffState(id:"production-qa-repair",phase:"production_auditing",timestamp:now,transferAt:now,transferDirection:"down",producer:"Gemini",pipeline:"p_finished")
        m.handoff=h
        let concurrent=m.providerStatus("GPT").0=="running" && m.providerStatus("Gemini").0=="running" && m.collaborationMode == .down
        let pass=HandoffState(id:"production-qa-repair",phase:"production_pass",timestamp:now,producer:"Gemini",pipeline:"p_finished")
        m.handoff=pass;m.localEvents=[IndependentStatus(id:"old",provider:"GPT",status:"unknown",timestamp:now-40,source:"work-report")]
        let completion=m.providerStatus("GPT").0=="completed" && m.providerStatus("Gemini").0=="running"
        let first=newHandoffCompletions([:], [pass],now:now)==["GPT"]
        let duplicate=newHandoffCompletions([pass.id:handoffKey(pass)],[pass],now:now).isEmpty
        let stale=newHandoffCompletions([:],[pass],now:now+100).isEmpty
        m.pipelines=[Pipeline(id:"pause",name:"paused",status:"paused",created:"4",tasks:active.tasks)];m.handoff=nil;m.localEvents=[];let notFalseRunning=m.providerStatus("Gemini").0 != "running"
        let ok=concurrent && completion && first && duplicate && stale && notFalseRunning
        print(ok ? "PASS: concurrent audit state, completion over stale reports, first-observed terminal, dedup, stale suppressed" : "Concurrent handoff FAILED: "+String([concurrent,completion,first,duplicate,stale].description))
        exit(ok ? 0:1)
    }
}
if CommandLine.arguments.contains("--check-production-recovery") {
    MainActor.assumeIsolated {
        let failed=Pipeline(id:"p_recovered",name:"timed out",status:"blocked",created:"2",tasks:[Job(id:"t_recovered",name:"制作",status:"failed",model:"antigravity:gemini-4-neon",stage:0,agentId:"mcp-antigravity-producer-v1")],description:"原主导者 → 制作执行 → 原主导者验收")
        let other=Pipeline(id:"p_unrelated",name:"real blocked",status:"blocked",created:"3",tasks:[Job(id:"t_unrelated",name:"other",status:"failed",model:"codex:gpt-6.3-astra",stage:0)])
        let m=Monitor();m.connected=true;m.pipelines=[failed]
        let failedBefore=m.active?.id=="p_recovered"
        m.recoveredPipelineIDs=["p_recovered"]
        m.handoff=HandoffState(id:"production-test-initial",phase:"production_recovered_ready",timestamp:Date().timeIntervalSince1970,producer:"Gemini",pipeline:"p_recovered",recovered:true)
        let ready=m.active==nil && m.providerStatus("Gemini").0=="artifact_ready" && m.providerStatus("GPT").0=="queued" && m.collaborationMode == .none
        m.handoff=HandoffState(id:"production-test-initial",phase:"production_auditing",timestamp:Date().timeIntervalSince1970,transferAt:Date().timeIntervalSince1970,transferDirection:"down",producer:"Gemini",pipeline:"p_recovered",recovered:true)
        let audit=m.providerStatus("GPT").0=="running" && m.providerStatus("Gemini").0=="artifact_ready" && m.collaborationMode == .down
        m.pipelines=[failed,other];let otherShows=m.active?.id=="p_unrelated"
        print(failedBefore && ready && audit && otherShows ? "Recovery: exact failed run preserved, artifact pending, real audit link, unrelated failures preserved" : "Recovery test FAILED")
        exit(failedBefore && ready && audit && otherShows ? 0:1)
    }
}
if CommandLine.arguments.contains("--check-mcp-link") {
    MainActor.assumeIsolated {
        let desc="原执行者 → 独立审核 → 原执行者处理反馈"
        let a=Job(id:"a",name:"review",status:"running",model:"antigravity:gemini-4-neon",stage:0,agentId:"mcp-antigravity-reviewer")
        let g=Job(id:"g",name:"review",status:"running",model:"codex:gpt-6.3-astra",stage:0,agentId:"mcp-gpt-reviewer")
        let standalone=Job(id:"s",name:"independent",status:"running",model:"codex:gpt-6.3-astra",stage:0)
        let up=Pipeline(id:"up",name:"MCP",status:"running",created:nil,tasks:[a],description:desc)
        let down=Pipeline(id:"down",name:"MCP",status:"running",created:nil,tasks:[g],description:desc)
        let independent=Pipeline(id:"solo",name:"independent",status:"running",created:nil,tasks:[standalone])
        let done=Pipeline(id:"done",name:"MCP",status:"completed",created:nil,tasks:[Job(id:"g",name:"review",status:"completed",model:"codex:gpt-6.3-astra",stage:0,agentId:"mcp-gpt-reviewer")],description:desc)
        let m=Monitor();m.connected=true;m.pipelines=[up]
        let u=m.collaborationMode == .up && m.providerStatus("GPT").0=="queued" && pipelineStageCaption(up)=="审核"
        m.pipelines=[down];let d=m.collaborationMode == .down && m.providerStatus("Gemini").0=="queued"
        m.pipelines=[independent];let i=m.collaborationMode == .none
        m.pipelines=[done];let c=m.collaborationMode == .none
        let maker=Job(id:"p",name:"制作并自检",status:"running",model:"antigravity:gemini-4-neon",stage:0,agentId:"mcp-antigravity-producer-v1")
        let produce=Pipeline(id:"prod",name:"MCP",status:"running",created:nil,tasks:[maker],description:"原主导者 → 制作执行 → 原主导者验收")
        m.pipelines=[produce];let p=m.collaborationMode == .up && m.providerStatus("GPT").0=="queued" && pipelineStageCaption(produce)=="制作"
        let h=HandoffState(id:"audit",phase:"production_auditing",timestamp:Date().timeIntervalSince1970,transferAt:Date().timeIntervalSince1970,transferDirection:"down",producer:"Gemini")
        let aok=h.state("GPT")=="running" && h.state("Gemini")=="completed" && h.running && h.transfer && !h.reverse
        print(u && d && i && c && p && aok ? "MCP review / production / return / independent states OK" : "MCP link test FAILED");exit(u && d && i && c && p && aok ? 0:1)
    }
}
if CommandLine.arguments.contains("--check-archived-pipeline") {
    MainActor.assumeIsolated {
        let empty=Pipeline(id:"old",name:"archived failed test",status:"blocked",created:"2",tasks:[])
        let done=Pipeline(id:"new",name:"replacement",status:"completed",created:"3",tasks:[Job(id:"ok",name:"test",status:"completed",model:"codex:gpt-6.3-astra",stage:0)])
        let real=Pipeline(id:"real",name:"real unresolved",status:"blocked",created:"1",tasks:[Job(id:"bad",name:"test",status:"failed",model:"codex:gpt-6.3-astra",stage:0)])
        let model=Monitor()
        model.pipelines=[empty,done]
        let ignored=model.active?.id=="new" && pipelineStageCaption(empty)==nil
        model.pipelines=[empty,done,real]
        let realShown=model.active?.id=="real" && pipelineStageCaption(real) != nil
        print(ignored && realShown ? "Archived empty pipeline ignored; real blocked task still visible" : "Archived pipeline test FAILED")
        exit(ignored && realShown ? 0:1)
    }
}
if CommandLine.arguments.contains("--check-single-layout") {
    let g=Job(id:"g",name:"test",status:"running",model:"antigravity:gemini-4-neon",stage:0)
    let gDone=Job(id:"g",name:"test",status:"completed",model:"antigravity:gemini-4-neon",stage:0)
    let q=Job(id:"p",name:"test",status:"queued",model:"codex:gpt-6.3-astra",stage:1)
    let r=Job(id:"p",name:"test",status:"running",model:"codex:gpt-6.3-astra",stage:1)
    let rDone=Job(id:"p",name:"test",status:"completed",model:"codex:gpt-6.3-astra",stage:1)
    let gRepairQ=Job(id:"g2",name:"test",status:"queued",model:"antigravity:gemini-4-neon",stage:2)
    let gRepair=Job(id:"g2",name:"test",status:"running",model:"antigravity:gemini-4-neon",stage:2)
    let a=Pipeline(id:"x",name:"test",status:"running",created:nil,tasks:[g,q,gRepairQ])
    let b=Pipeline(id:"x",name:"test",status:"running",created:nil,tasks:[gDone,r,gRepairQ])
    let c=Pipeline(id:"x",name:"test",status:"running",created:nil,tasks:[gDone,rDone,gRepair])
    let done=Pipeline(id:"x",name:"test",status:"completed",created:nil,tasks:[gDone,rDone])
    let ok=pipelineStageCaption(a)=="制作" && pipelineStageCaption(b)=="审核" && pipelineStageCaption(c)=="返修" &&
        pipelineTransfer([a],[b])==false && pipelineTransfer([b],[c])==true &&
        pipelineTransfer([b],[b])==nil && pipelineTransfer([],[b])==nil && pipelineStageCaption(done)==nil
    print(ok ? "Single layout stage and real transfer tests OK" : "Single layout test FAILED")
    exit(ok ? 0 : 1)
}
if CommandLine.arguments.contains("--check-handoff") {
    let a=HandoffState(id:"test",phase:"gemini_working",timestamp:0)
    let b=HandoffState(id:"test",phase:"to_gpt",timestamp:0)
    let c=HandoffState(id:"test",phase:"gpt_reviewing",timestamp:0)
    let d=HandoffState(id:"test",phase:"to_gemini",timestamp:0)
    let e=HandoffState(id:"test",phase:"completed",timestamp:0)
    let ok=a.state("Gemini")=="running" && a.state("GPT")=="queued" && b.transfer && !b.reverse && c.state("GPT")=="running" && !c.transfer && d.transfer && d.reverse && e.state("GPT")=="completed"
    print(ok ? "Handoff display mapping OK" : "Handoff display mapping FAILED")
    exit(ok ? 0 : 1)
}
if CommandLine.arguments.contains("--check-independent") {
    let a=IndependentStatus(id:"a",provider:"GPT",status:"completed",timestamp:100)
    let b=IndependentStatus(id:"a",provider:"GPT",status:"completed",timestamp:110)
    let c=IndependentStatus(id:"b",provider:"Gemini",status:"running",timestamp:109)
    let report=IndependentStatus(id:"work",provider:"GPT",status:"running",timestamp:110,source:"work-report")
    let ok=localProviderStatus([report],"GPT",now:111)?.1.contains("Work 主动报告")==true &&
        newIndependentCompletions([a],[b,c],now:111)==Set(["GPT"]) &&
        newIndependentCompletions([b],[b,c],now:111).isEmpty &&
        localProviderStatus([b,c],"Gemini",now:111)?.0=="running" &&
        localProviderStatus([b,c],"GPT",now:111)?.0=="completed" &&
        localProviderStatus([b],"GPT",now:201)==nil
    print(ok ? "Independent state and repeated-turn completion OK" : "Independent state test FAILED")
    exit(ok ? 0 : 1)
}
if CommandLine.arguments.contains("--check-pulse") {
    let old=Job(id:"test",name:"synthetic",status:"running",model:"codex:gpt-6.3-astra",stage:0)
    let done=Job(id:"test",name:"synthetic",status:"completed",model:"codex:gpt-6.3-astra",stage:0)
    let before=Pipeline(id:"p",name:"test",status:"running",created:nil,tasks:[old])
    let after=Pipeline(id:"p",name:"test",status:"completed",created:nil,tasks:[done])
    let ok=newCompletions([before],[after]) == Set(["GPT"]) && newCompletions([after],[after]).isEmpty
    print(ok ? "Completion transition test OK" : "Completion transition test FAILED")
    exit(ok ? 0 : 1)
}
if CommandLine.arguments.contains("--check-independent-privacy") {
    let off = !integrationEnabled("quota-enabled") && !integrationEnabled("collaboration-enabled") && !integrationEnabled("ag-status-enabled") && !integrationEnabled("work-marker-scan-enabled")
    let ok = off && readQuotaStatus().isEmpty
    print(ok ? "PASS: no optional access enabled; no quota CLI runs":"Requires a clean, disabled beta runtime")
    exit(ok ? 0:1)
}
if CommandLine.arguments.contains("--check-pipeline-stdin") {
    do {
        let rows = try JSONDecoder().decode([Pipeline].self,from:FileHandle.standardInput.readDataToEndOfFile())
        print("Live pipeline schema OK; pipelines: \(rows.count); tasks: \(rows.reduce(0){$0+$1.tasks.count})")
        exit(0)
    } catch { print("Live pipeline schema decode failed:",error);exit(1) }
}
if CommandLine.arguments.contains("--check") {
    let semaphore=DispatchSemaphore(value:0)
    var code: Int32=1
    let session=localSession()
    session.dataTask(with:endpoint) { data,response,error in
        if let data, let http=response as? HTTPURLResponse, http.statusCode==200,
           let p=try? JSONDecoder().decode([Pipeline].self,from:data) {
            print("Local service: OK; pipelines: \(p.count); first pipeline tasks: \(p.first?.tasks.count ?? 0)")
            code=0
        } else { print("Local check failed:", error?.localizedDescription ?? "HTTP/status decode", (response as? HTTPURLResponse)?.statusCode ?? -1); if let data { do { _ = try JSONDecoder().decode([Pipeline].self,from:data) } catch { print("Decode:",error) } } }
        semaphore.signal()
    }.resume()
    if semaphore.wait(timeout:.now()+8) == .timedOut { exit(2) }
    exit(code)
}
MainActor.assumeIsolated {
    let app=NSApplication.shared
    let delegate=AppDelegate()
    app.setActivationPolicy(.accessory)
    app.delegate=delegate
    app.run()
}
