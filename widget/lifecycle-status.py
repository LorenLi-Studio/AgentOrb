#!/usr/bin/env python3
"""AgentFlow Monitor lifecycle bridge: retain no prompt, transcript, path, tool output or credential."""
import sys, os, json, time, hashlib, pathlib, tempfile
def main():
    provider = sys.argv[1]
    if provider not in ("GPT","Gemini"): return
    # AgentFlow tasks are independently recorded by its local API; never duplicate them.
    if os.environ.get("AGENTFLOW_DB_PATH"): return
    d=json.load(sys.stdin)
    if not isinstance(d,dict): return
    event=d.get("hook_event_name") or d.get("hookEventName")
    if provider=="GPT":
        ident=d.get("session_id")
        if event=="UserPromptSubmit": status="running"
        elif event=="Stop": status="completed"
        elif event in ("Interrupt","SessionEnd"): status="paused"
        else: return
    else:
        ident=d.get("conversationId")
        root=d.get("rootConversationId")
        if root and root!=ident: return
        if event=="PreInvocation": status="running"
        elif event=="Stop":
            reason=d.get("terminationReason","")
            if reason in ("NO_TOOL_CALL","TERMINAL_STEP_TYPE","INJECTED_RESPONSE"): status="completed"
            elif reason in ("ERROR","MAX_INVOCATIONS","MAX_FORCED_INVOCATIONS","MAX_TOKEN_BUDGET_EXCEEDED"): status="failed"
            else: status="paused"
        else: return
    if not isinstance(ident,str) or not ident or len(ident)>300:return
    # Avoid marking the original test if a host strips the AgentFlow environment.
    cwd=d.get("cwd")
    if isinstance(cwd,str) and "/Applications/AgentOrb-runtime/" in cwd:return
    hashed=hashlib.sha256((provider+":"+ident).encode()).hexdigest()[:24]
    target=pathlib.Path.home()/"Applications/AgentOrb-runtime/widget/events"
    # Synthetic unit tests use an explicit isolated directory, never live.
    if len(sys.argv)==4 and sys.argv[2]=="--test-dir":
        target=pathlib.Path(sys.argv[3])
    target.mkdir(parents=True,exist_ok=True,mode=0o700)
    file=target/(provider+"-"+hashed+".json")
    now=time.time()
    if file.exists():
        try: previous=json.loads(file.read_text())
        except Exception: previous={}
        if event=="SessionEnd" and previous.get("status")!="running":return
        if previous.get("status")==status and now-float(previous.get("timestamp",0))<12:return
    record={"id":provider+"-"+hashed,"provider":provider,"status":status,"timestamp":now}
    fd,tmp=tempfile.mkstemp(prefix=".state-",dir=target)
    try:
        with os.fdopen(fd,"w") as f: json.dump(record,f,separators=(",",":"))
        os.replace(tmp,file)
    finally:
        try: os.unlink(tmp)
        except FileNotFoundError: pass
    # Only our own stale local metadata, never conversation files.
    for item in target.glob("*.json"):
        try:
            if now-item.stat().st_mtime>172800:item.unlink()
        except OSError: pass
try:
    if len(sys.argv)>=2: main()
except Exception:
    # Monitoring must never interrupt or alter an agent.
    pass
# Native Antigravity hook contract accepts unchanged empty JSON.
if len(sys.argv)>=2 and sys.argv[1]=="Gemini": print("{}")
