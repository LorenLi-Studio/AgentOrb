#!/usr/bin/env python3
"""Explicit state reporter for an actual, consenting GPT Work task.
No conversation text, file contents, paths, credentials, network or model calls.
Never use this to infer status from a file timestamp or fabricate another task's state.
"""
import argparse, json, os, pathlib, re, tempfile, time, uuid
BASE=pathlib.Path.home()/"Applications/AgentOrb-runtime/widget/events"
TERMINAL={"completed","blocked","paused","failed"}
def path_for(root, ident):
    if re.fullmatch(r"[0-9a-f]{32}", ident) is None:
        raise ValueError("invalid run ID")
    return root/("GPT-work-"+ident+".json")
def save(root, ident, status):
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    target=path_for(root, ident)
    record={"id":target.stem,"provider":"GPT","source":"work-report","status":status,"timestamp":time.time()}
    fd,tmp=tempfile.mkstemp(prefix=".work-state-",dir=root)
    try:
        with os.fdopen(fd,"w") as f: json.dump(record,f,separators=(",",":"))
        os.replace(tmp,target)
    finally:
        try: os.unlink(tmp)
        except FileNotFoundError: pass
    return target
def begin(root):
    ident=uuid.uuid4().hex
    save(root,ident,"running")
    return ident
def transition(root,ident,status):
    if status not in TERMINAL|{"running"}: raise ValueError("invalid status")
    target=path_for(root,ident)
    if not target.is_file(): raise ValueError("no matching started run")
    d=json.loads(target.read_text())
    if d.get("provider")!="GPT" or d.get("source")!="work-report" or d.get("id")!=target.stem:
        raise ValueError("not a Work report")
    if d.get("status") in TERMINAL:
        if status==d["status"]: return
        raise ValueError("run already ended")
    if d.get("status")!="running": raise ValueError("invalid previous state")
    if status=="running" and time.time()-d.get("timestamp",0)<12: return
    save(root,ident,status)
def self_test():
    with tempfile.TemporaryDirectory(prefix="work-status-test-") as d:
        root=pathlib.Path(d)
        i=begin(root); f=path_for(root,i)
        raw=json.loads(f.read_text())
        assert raw["status"]=="running" and raw["source"]=="work-report"
        assert set(raw)=={"id","provider","source","status","timestamp"}
        transition(root,i,"completed")
        assert json.loads(f.read_text())["status"]=="completed"
        transition(root,i,"completed")
        try: transition(root,i,"running")
        except ValueError: pass
        else: raise AssertionError("ended run reopened")
        try: transition(root,"0"*32,"completed")
        except ValueError: pass
        else: raise AssertionError("unknown run accepted")
        try: path_for(root,"../escape")
        except ValueError: pass
        else: raise AssertionError("path traversal accepted")
    print("Work report validation OK (isolated test)")
def workspace_root(value):
    base=(pathlib.Path.home()/"Documents/Codex").resolve()
    project=pathlib.Path(value).expanduser().resolve(strict=True)
    rel=project.relative_to(base)
    if len(rel.parts)!=2 or re.fullmatch(r"\d{4}-\d{2}-\d{2}",rel.parts[0]) is None or not project.is_dir():
        raise ValueError("workspace must be a local Codex project directory under Documents/Codex/date/project")
    marker=project/".agentflow-work-status"
    if marker.is_symlink(): raise ValueError("status folder cannot be a symlink")
    return marker
def main():
    p=argparse.ArgumentParser()
    p.add_argument("--workspace",help="Optional local Codex workspace; writes only its status marker folder")
    s=p.add_subparsers(dest="op",required=True)
    s.add_parser("begin"); s.add_parser("self-test")
    for op in ("end","touch"):
        a=s.add_parser(op); a.add_argument("run_id")
        if op=="end": a.add_argument("status",choices=sorted(TERMINAL))
    a=p.parse_args()
    if a.op=="self-test": self_test(); return
    root=workspace_root(a.workspace) if a.workspace else BASE
    if a.op=="begin": print(begin(root)); return
    transition(root,a.run_id,a.status if a.op=="end" else "running")
    print("Work status recorded")
if __name__=="__main__": main()
