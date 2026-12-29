import Foundation

struct QuotaWindow: Codable { let remaining:Int; let resetAt:Double? }
struct QuotaSample: Codable { let readAt:Double; let fiveHour:QuotaWindow?; let weekly:QuotaWindow?; var weeklyOnly:Bool?; var stale:Bool? }

struct ClaudeObserverSnapshot: Decodable {
    let schema:Int
    let provider:String
    let status:String
    let timestamp:Double?
    let completionKind:String?
    let evidence:String
    let quota:QuotaSample?
    let quotaEvidence:String
    let activeCount:Int
    let waitingCount:Int
    let collaborationEnabled:Bool
    var valid:Bool {
        schema==1 && provider=="Claude" && !collaborationEnabled &&
        ["queued","running","awaiting_approval","completed","failed","paused","rate_limited","auth_required","unknown","unobserved"].contains(status) &&
        ["no_observed_hook","claude_code_hook","stale_or_ambiguous"].contains(evidence) &&
        ["not_reported","absent_or_expired","most_recent_statusline_session"].contains(quotaEvidence) &&
        activeCount>=0 && waitingCount>=0 && (status=="completed" ? completionKind=="execution":completionKind==nil) &&
        quota?.weeklyOnly != true &&
        [quota?.fiveHour?.remaining,quota?.weekly?.remaining].compactMap{$0}.allSatisfy{(0...100).contains($0)}
    }
    var presentedCompletion:String? { valid && status=="completed" ? "execution":nil }
    var shouldLink:Bool{false}
}
