#!/usr/bin/env python3
"""Report an observed local handoff stage; no AI, network, prompts or files logged."""
import argparse, json, os, pathlib, re, time, tempfile
STATES = {
    None: {"gemini_working"},
    "gemini_working": {"to_gpt", "blocked"},
    "to_gpt": {"gpt_reviewing", "blocked"},
    "gpt_reviewing": {"completed", "to_gemini", "blocked", "rejected"},
    "to_gemini": {"gemini_repairing", "blocked"},
    "gemini_repairing": {"to_gpt_final", "blocked"},
    "to_gpt_final": {"gpt_final_review", "blocked"},
    "gpt_final_review": {"completed", "rejected", "blocked"},
    "completed": set(), "rejected": set(), "blocked": set(),
}
def record(root, job, stage):
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{7,63}", job):
        raise ValueError("Use one short unique lowercase run ID, not a title or path.")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = root / (job + ".json")
    previous = json.loads(path.read_text()) if path.exists() else {}
    old = previous.get("phase")
    if old == stage: return False
    if stage not in STATES.get(old, set()):
        raise ValueError(f"Invalid transition {old} -> {stage}; report actual stage, never invent history.")
    fd, tmp = tempfile.mkstemp(dir=root, prefix=".stage-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w") as f:
            event={"id":job,"phase":stage,"timestamp":time.time()}
            if stage in ("to_gpt","to_gpt_final","to_gemini"):
                event["transferAt"]=event["timestamp"]
                event["transferDirection"]="up" if stage=="to_gemini" else "down"
            elif "transferAt" in previous:
                event["transferAt"]=previous["transferAt"]
                event["transferDirection"]=previous["transferDirection"]
            json.dump(event,f)
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)
    return True
def selftest():
    with tempfile.TemporaryDirectory() as d:
        root=pathlib.Path(d); j="test-run-01"
        for stage in ("gemini_working","to_gpt","gpt_reviewing","to_gemini","gemini_repairing","to_gpt_final","gpt_final_review","completed"):
            assert record(root,j,stage)
            assert not record(root,j,stage)
        try: record(root,j,"to_gemini")
        except ValueError: pass
        else: raise AssertionError("accepted second repair")
        assert set(json.loads((root/(j+".json")).read_text()))=={"id","phase","timestamp","transferAt","transferDirection"}
if __name__=="__main__":
    import sys
    if sys.argv[1:]==["--self-test"]:
        selftest(); print("Handoff transition tests OK"); sys.exit(0)
    p=argparse.ArgumentParser()
    p.add_argument("--run",required=True)
    p.add_argument("--phase",required=True,choices=[x for x in STATES if x])
    a=p.parse_args()
    try: record(pathlib.Path.home()/"Applications/AgentOrb-runtime/widget/handoffs",a.run,a.phase)
    except (ValueError,OSError) as exc: p.error(str(exc))
    print("Stage reported:",a.phase)
