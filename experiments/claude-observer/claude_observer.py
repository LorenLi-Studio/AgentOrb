#!/usr/bin/env python3
"""Claude Code local observer. No network, credentials, transcript access, or tool decisions."""
from __future__ import annotations
import argparse, contextlib, fcntl, hashlib, json, math, os, pathlib, re, stat, sys, tempfile, time
P=pathlib.Path
ROOT=P.home()/"Applications/AgentOrb-Claude-lab/observer"
LIMIT=4*1024*1024
ID=re.compile(r"^[a-f0-9]{24}$")
STATES={"queued","running","awaiting_approval","completed","failed","paused","rate_limited","auth_required","unknown","unobserved"}
ACTIVE={"running","awaiting_approval"}
TERMINAL={"completed","failed","paused","rate_limited","auth_required","unobserved"}
EVENTS={"SessionStart","UserPromptSubmit","PreToolUse","PermissionRequest","PostToolUse","PostToolUseFailure","PostToolBatch","PermissionDenied","Notification","Stop","StopFailure","Interrupt","SessionEnd","SubagentStart","SubagentStop"}
def num(v):return isinstance(v,(int,float)) and not isinstance(v,bool) and math.isfinite(v)
def session_key(p):
 v=p.get("session_id")
 if not isinstance(v,str) or not 1<=len(v)<=256:return None
 return hashlib.sha256(("Claude:"+v).encode()).hexdigest()[:24]
def make_root(root):
 root.mkdir(mode=0o700,parents=True,exist_ok=True)
 if root.is_symlink() or not root.is_dir() or root.stat().st_uid!=os.getuid():raise ValueError("unsafe observer root")
 if root.stat().st_mode & 0o077:raise ValueError("observer root must be private")
 for n in ("events","quota"):
  p=root/n;p.mkdir(mode=0o700,exist_ok=True)
  if p.is_symlink() or not p.is_dir() or p.stat().st_uid!=os.getuid() or p.stat().st_mode & 0o077:raise ValueError("unsafe observer storage")
@contextlib.contextmanager
def locked(root):
 make_root(root)
 fd=os.open(root/".lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
 try:
  fcntl.flock(fd,fcntl.LOCK_EX);yield
 finally:os.close(fd)
def safe_read(p):
 try:
  fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
  with os.fdopen(fd,"rb") as f:
   st=os.fstat(f.fileno())
   if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.getuid() or st.st_size>4096:return None
   data=f.read(4097)
  if len(data)>4096:return None
  v=json.loads(data)
  return v if isinstance(v,dict) else None
 except (OSError,ValueError,UnicodeError):return None
def atomic(p,v):
 fd,name=tempfile.mkstemp(prefix=".orb-",dir=p.parent)
 try:
  with os.fdopen(fd,"w") as f:json.dump(v,f,separators=(",",":"))
  os.replace(name,p)
 finally:
  try:os.unlink(name)
  except FileNotFoundError:pass
def status_record(k,status,now,old=None):
 return {"provider":"Claude","id":k,"status":status,"timestamp":now,"source":"claude-code-hook","completionKind":"execution" if status=="completed" else None}
def transition(old,p,now):
 e=p.get("hook_event_name"); prev=(old or {}).get("status")
 if not isinstance(e,str) or e not in EVENTS:return None
 if e=="SessionStart":return "queued"
 if e=="UserPromptSubmit":return "running"
 if e=="PreToolUse":
  # A genuine new tool dispatch is new running evidence; a pending approval
  # may refer to another parallel tool (PermissionRequest lacks tool_use_id).
  return prev if prev in {"awaiting_approval","unknown"} else "running"
 if e=="PermissionRequest":return "awaiting_approval"
 if e=="Notification":
  t=p.get("notification_type")
  if t in {"permission_prompt","elicitation_dialog","elicitation_url_dialog"}:return "awaiting_approval"
  if t=="idle_prompt":return "queued"
  if t=="auth_storage_failure":return "auth_required"
  if t=="quota_auto_resume_fired":return "running"
  if t in {"quota_auto_resume_stale","quota_auto_resume_disabled"}:return "rate_limited"
  return None
 if e=="PostToolBatch":
  return None if prev in TERMINAL else "running"
 if e in {"PostToolUse","PostToolUseFailure","PermissionDenied"}:
  if prev in TERMINAL:return None # late callbacks after Stop/Interrupt must not revive a turn
  # The user may have resolved the observed request, but individual tool results
  # could belong to a different parallel call. Report uncertainty until batch, new prompt, or terminal evidence.
  return "unknown" if prev in {"awaiting_approval","unknown"} else "running"
 if e=="SubagentStart":
  return prev if prev in {"awaiting_approval","unknown"} else (None if prev in TERMINAL else "running")
 if e=="SubagentStop":return None # never completes the parent turn
 if e=="Stop":return "completed" # response ended only; never a verified quality PASS
 if e=="StopFailure":
  err=p.get("error")
  if err=="rate_limit":return "rate_limited"
  if err in {"authentication_failed","oauth_org_not_allowed","account_on_hold","cloud_credential_error"}:return "auth_required"
  return "failed"
 if e=="Interrupt":return "paused"
 if e=="SessionEnd":
  return "paused" if prev in ACTIVE or prev=="unknown" else (None if prev in TERMINAL else "unobserved")
 return None
def ingest_hook(root,p,now=None):
 now=time.time() if now is None else now
 k=session_key(p)
 if not k:return False
 with locked(root):
  file=root/"events"/(k+".json");old=safe_read(file)
  if old and num(old.get("timestamp")) and old["timestamp"]>now:return False
  status=transition(old,p,now)
  if not status:return False
  # Repeated identical notification may be a heartbeat; no new completion from duplicates.
  if old and old.get("status")==status and (status=="completed" or now-old.get("timestamp",0)<2):return False
  atomic(file,status_record(k,status,now,old));return True
def window(v,now,max_seconds):
 if not isinstance(v,dict):return None
 used=v.get("used_percentage");reset=v.get("resets_at")
 if not num(used) or not 0<=used<=100 or not num(reset) or not now<reset<=now+max_seconds:return None
 return {"remaining":math.floor(100-used+1e-9),"resetAt":reset}
def quota_record(p,now):
 limits=p.get("rate_limits")
 if not isinstance(limits,dict):limits={}
 # Spend limit and token context are not subscription quotas. Never synthesize a missing window.
 f=window(limits.get("five_hour"),now,6*3600);w=window(limits.get("seven_day"),now,8*86400)
 if f is None and w is None:return None
 return {"readAt":now,"fiveHour":f,"weekly":w,"weeklyOnly":False}
def ingest_statusline(root,p,now=None):
 now=time.time() if now is None else now;k=session_key(p)
 if not k:return False
 with locked(root):
  file=root/"quota"/(k+".json");old=safe_read(file)
  if old and num(old.get("observedAt")) and old["observedAt"]>now:return False
  q=quota_record(p,now)
  # Identical redraws do not extend freshness indefinitely. Missing schema invalidates the session quota.
  if q and old and isinstance(old.get("quota"),dict):
   prior=old["quota"]
   if prior.get("fiveHour")==q["fiveHour"] and prior.get("weekly")==q["weekly"] and num(prior.get("readAt")):q["readAt"]=prior["readAt"]
  atomic(file,{"id":k,"observedAt":now,"source":"claude-code-statusline","quota":q});return True
def valid_event(file,now):
 d=safe_read(file)
 if not d or set(d)!={"provider","id","status","timestamp","source","completionKind"} or file.stem!=d["id"] or not ID.fullmatch(file.stem) or d["provider"]!="Claude" or d["source"]!="claude-code-hook" or d["status"] not in STATES or not num(d["timestamp"]) or not 0<=now-d["timestamp"]<86400:return None
 return d
def fresh_quota(record,now):
 if not record or not isinstance(record.get("quota"),dict):return None
 q=record["quota"];read=q.get("readAt")
 if not num(read) or not 0<=now-read<1800:return None
 def clean(w):
  if not isinstance(w,dict) or not num(w.get("remaining")) or not 0<=w["remaining"]<=100 or not num(w.get("resetAt")) or w["resetAt"]<=now:return None
  return {"remaining":int(w["remaining"]),"resetAt":w["resetAt"]}
 f=clean(q.get("fiveHour"));w=clean(q.get("weekly"))
 if f is None and w is None:return None
 return {"readAt":read,"fiveHour":f,"weekly":w,"weeklyOnly":False,"stale":now-read>=600}
def snapshot(root,now=None):
 now=time.time() if now is None else now
 result={"schema":1,"provider":"Claude","status":"unobserved","timestamp":None,"completionKind":None,"evidence":"no_observed_hook","quota":None,"quotaEvidence":"not_reported","activeCount":0,"waitingCount":0,"collaborationEnabled":False}
 if not root.is_dir() or root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode & 0o077:return result
 def files(n):
  dir=root/n
  if dir.is_symlink() or not dir.is_dir() or dir.stat().st_uid!=os.getuid() or dir.stat().st_mode & 0o077:return []
  return [x for x in dir.glob("*.json") if ID.fullmatch(x.stem)]
 events=[d for p in files("events") if (d:=valid_event(p,now))]
 events.sort(key=lambda d:d["timestamp"],reverse=True)
 wait=[d for d in events if d["status"]=="awaiting_approval" and now-d["timestamp"]<600]
 running=[d for d in events if d["status"]=="running" and now-d["timestamp"]<900]
 result["waitingCount"]=len(wait);result["activeCount"]=len(running)
 d=next(iter(wait or running or events),None)
 if d:
  age=now-d["timestamp"];status=d["status"]
  if (status=="awaiting_approval" and age>=600) or (status=="running" and age>=900) or (status=="queued" and age>=600) or (status in TERMINAL and age>=90):status="unknown"
  result.update(status=status,timestamp=d["timestamp"],completionKind=("execution" if status=="completed" else None),evidence="claude_code_hook" if status!="unknown" else "stale_or_ambiguous")
 # A fresh statusline is per reported session, not a combined account measurement.
 samples=[]
 for p in files("quota"):
  v=safe_read(p)
  if v and v.get("id")==p.stem and v.get("source")=="claude-code-statusline" and num(v.get("observedAt")) and 0<=now-v["observedAt"]<1800:samples.append(v)
 samples.sort(key=lambda v:v["observedAt"],reverse=True)
 if samples:
  q=fresh_quota(samples[0],now)
  if q:result.update(quota=q,quotaEvidence="most_recent_statusline_session")
  else:result["quotaEvidence"]="absent_or_expired"
 return result
def input_object():
 raw=sys.stdin.buffer.read(LIMIT+1)
 if len(raw)>LIMIT:return {}
 p=json.loads(raw)
 return p if isinstance(p,dict) else {}
def main():
 a=argparse.ArgumentParser();a.add_argument("mode",choices=["hook","statusline","snapshot"]);a.add_argument("--test-root",type=P,help=argparse.SUPPRESS);args=a.parse_args()
 root=args.test_root.resolve() if args.test_root else ROOT
 if args.mode=="snapshot":print(json.dumps(snapshot(root),separators=(",",":")));return
 # Hooks must never block/approve/retry or print tool instructions. A malformed event or failure is silent.
 try:
  p=input_object()
  if args.mode=="hook":ingest_hook(root,p)
  else:
   ingest_statusline(root,p)
   # A statusline callback prints only optional quota text. No prompt, repo, path or output.
   q=quota_record(p,time.time());f=q.get("fiveHour") if q else None;w=q.get("weekly") if q else None
   print("Claude"+(" | 5h "+str(f["remaining"])+"% remaining" if f else "")+(" | 7d "+str(w["remaining"])+"% remaining" if w else ""))
 except Exception:
  if args.mode=="statusline":print("Claude | quota unknown")
if __name__=="__main__":main()
