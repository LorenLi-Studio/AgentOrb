#!/usr/bin/env python3
"""Read the two existing provider subscriptions using official CLI commands only.
No inference, token file access, API key, account switching or model start.
Only bounded percentage and reset metadata are returned.
"""
import concurrent.futures, datetime, json, pathlib, queue, subprocess, threading, time, sys
HOME=pathlib.Path.home()
BIN=HOME/"Applications/AgentOrb-runtime/bin"
def number(v):
    return isinstance(v,(int,float)) and not isinstance(v,bool) and 0<=v<=100
def value(windows,weekly_only=False):
    if not windows:return None
    return {"readAt":time.time(),"fiveHour":windows.get("5h"),"weekly":windows.get("weekly"),"weeklyOnly":weekly_only}
def gemini():
    try:
        p=subprocess.run([str(BIN/"agy"),"--no-server","usage","--json"],cwd="/tmp",capture_output=True,text=True,timeout=40)
        d=json.loads(p.stdout)
        if p.returncode or d.get("status")!="SUCCESS" or d.get("usage",{}).get("total_tokens")!=0:return None
        groups=d.get("command",{}).get("data",{}).get("groups",[])
        grp=next((g for g in groups if g.get("name")=="Gemini Models"),{})
        w={}
        for b in grp.get("buckets",[]):
            frac=b.get("remaining_fraction")
            if b.get("window") in ("5h","weekly") and isinstance(frac,(int,float)) and not isinstance(frac,bool) and 0<=frac<=1:
                reset=None
                if isinstance(b.get("reset_time"),str):
                    try:reset=datetime.datetime.fromisoformat(b["reset_time"].replace("Z","+00:00")).timestamp()
                    except ValueError:pass
                w[b["window"]]={"remaining":round(frac*100),"resetAt":reset}
        return value(w)
    except Exception:return None
def codex_quota(r):
    # An absent 5-hour bucket is only evidence of weekly-only on an explicit
    # recognized Pro/Premium plan. A failed or partial Plus read stays unknown.
    plan=r.get("planType")
    if not isinstance(plan,str) or r.get("limitId")!="codex":return None
    normalized=plan.lower().replace("_","").replace("-","")
    weekly_plan=normalized in ("pro","pro100","pro200","pro500","businesspremium")
    if not weekly_plan and normalized not in ("plus","free","team","business","businessstandard","enterprise","edu"):return None
    w={}
    buckets=[b for b in (r.get("primary"),r.get("secondary")) if isinstance(b,dict)]
    durations={b.get("windowDurationMins") for b in buckets}
    for b in buckets:
        if not number(b.get("usedPercent")):continue
        name={300:"5h",10080:"weekly"}.get(b.get("windowDurationMins"))
        if name:w[name]={"remaining":round(100-b["usedPercent"]),"resetAt":b.get("resetsAt")}
    return value(w,weekly_plan and "weekly" in w and durations=={10080})
def gpt():
    p=None
    try:
        q=queue.Queue()
        p=subprocess.Popen([str(BIN/"codex"),"app-server","--listen","stdio://"],cwd="/tmp",stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
        def read():
            for line in p.stdout:
                try:q.put(json.loads(line))
                except ValueError:pass
        threading.Thread(target=read,daemon=True).start()
        deadline=time.monotonic()+14
        def send(d):p.stdin.write(json.dumps(d)+"\n");p.stdin.flush()
        def recv(i):
            while time.monotonic()<deadline:
                v=q.get(timeout=max(.1,deadline-time.monotonic()))
                if v.get("id")==i:return v
            raise TimeoutError()
        send({"id":1,"method":"initialize","params":{"clientInfo":{"name":"agentflow-quota-monitor","version":"0.1"},"capabilities":{}}})
        if "error" in recv(1):return None
        send({"method":"initialized"})
        send({"id":2,"method":"account/rateLimits/read","params":{}})
        v=recv(2)
        if "error" in v:return None
        r=v.get("result",{}).get("rateLimits") or {}
        return codex_quota(r)
    except Exception:return None
    finally:
        if p is not None:
            try:p.stdin.close();p.wait(timeout=2)
            except Exception:
                try:p.terminate();p.wait(timeout=2)
                except Exception:
                    try:p.kill()
                    except Exception:pass
if __name__=="__main__":
    providers={"Gemini":gemini,"GPT":gpt}
    requested=sys.argv[1:] or list(providers)
    if any(k not in providers for k in requested):
        sys.exit(2)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        futures={k:pool.submit(providers[k]) for k in requested}
        data={k:f.result() for k,f in futures.items()}
    print(json.dumps({k:v for k,v in data.items() if v is not None},separators=(",",":")))
