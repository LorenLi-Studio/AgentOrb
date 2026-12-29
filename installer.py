#!/usr/bin/env python3
"""Source/binary installer. Never touches an existing AgentFlow installation."""
import argparse,datetime,json,os,pathlib,plistlib,shlex,shutil,subprocess,tempfile
P=pathlib.Path
SRC=P(__file__).resolve().parent
ID="com.lorenlistudio.agentorbmonitor.beta"
OWNER="AgentOrb Monitor public beta runtime v1\n"
RUNTIME_FILES=["package.json","package-lock.json","review-mcp.mjs","production-mcp.mjs","init-agentflow-db.mjs","start-collaboration.py","setup-integrations.py","configure.command","start-collaboration.command","installer.py","uninstall.command"]
WIDGET_FILES=["quota-status.py","lifecycle-status.py","work-status.py","handoff-status.py"]
def checked_owner(runtime):
 return runtime.is_dir() and not runtime.is_symlink() and (runtime/".agentorb-owner").is_file() and not (runtime/".agentorb-owner").is_symlink() and (runtime/".agentorb-owner").read_text()==OWNER
def owned_app(app):
 try: return app.is_dir() and not app.is_symlink() and plistlib.loads((app/"Contents/Info.plist").read_bytes()).get("CFBundleIdentifier")==ID
 except (OSError,ValueError): return False
def mkdir(p):p.mkdir(mode=0o700,parents=True,exist_ok=True)
def present(p):return p.exists() or p.is_symlink()
def backup_config(p):
 stamp=datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
 bak=p.with_name(p.name+".agentorb-backup-"+stamp);shutil.copy2(p,bak);bak.chmod(0o600)
def save_json(p,d):
 backup_config(p)
 fd,tmp=tempfile.mkstemp(prefix=".agentorb-",dir=p.parent)
 with os.fdopen(fd,"w") as f:json.dump(d,f,ensure_ascii=False,indent=2);f.write("\n")
 os.chmod(tmp,0o600);os.replace(tmp,p)
def remove_hooks(home,runtime):
 # Only remove exactly our command, preserve other providers' hooks and future edits.
 path=str(runtime/"widget/lifecycle-status.py")
 for p,provider in [(home/".codex/hooks.json","GPT"),(home/".gemini/config/hooks.json","Gemini")]:
  if not present(p):continue
  if p.is_symlink() or not p.is_file():raise RuntimeError("Unsafe hook file; remove AgentOrb hook manually")
  d=json.loads(p.read_text()); changed=False
  def ours(x):
   if not isinstance(x,dict) or x.get("type")!="command":return False
   try:args=shlex.split(x.get("command",""));return len(args)==3 and args[1:]==[path,provider]
   except (TypeError,ValueError):return False
  if provider=="GPT":
   for k,groups in d.get("hooks",{}).items():
    if not isinstance(groups,list):continue
    new=[]
    for g in groups:
     if isinstance(g,dict) and isinstance(g.get("hooks"),list):
      orig=g["hooks"];g["hooks"]=[x for x in orig if not ours(x)]
      if len(orig)!=len(g["hooks"]):
       changed=True
       if not g["hooks"]:continue
     new.append(g)
    d["hooks"][k]=new
  else:
   key="agentorb-beta-status"; g=d.get(key)
   if isinstance(g,dict):
    for k in ("PreInvocation","Stop"):
     if isinstance(g.get(k),list):
      orig=g[k];g[k]=[x for x in orig if not ours(x)];changed|=len(orig)!=len(g[k])
    if changed and not g.get("PreInvocation") and not g.get("Stop") and set(g)<= {"enabled","PreInvocation","Stop"}:d.pop(key)
  if changed:save_json(p,d)
def main():
 a=argparse.ArgumentParser();a.add_argument("operation",choices=["install","uninstall"]);a.add_argument("--test-home",type=P,help=argparse.SUPPRESS);a.add_argument("--no-launch",action="store_true");args=a.parse_args()
 home=args.test_home.resolve() if args.test_home else P.home();parent=home/"Applications";mkdir(parent)
 if parent.is_symlink():raise SystemExit("Refusing symlink Applications folder")
 app=parent/"AgentOrb Monitor.app";runtime=parent/"AgentOrb-runtime"
 if args.operation=="install":
  if present(app) or present(runtime):raise SystemExit("Existing beta path found. Back it up/uninstall first; nothing overwritten.")
  built=SRC/"build/AgentOrb Monitor.app"
  if not owned_app(built):raise SystemExit("Build the beta app first.")
  subprocess.run(["/usr/bin/codesign","--verify","--strict",str(built)],check=True)
  tmp=P(tempfile.mkdtemp(prefix=".agentorb-install-",dir=parent))
  try:
   r=tmp/runtime.name;r.mkdir(mode=0o700);(r/".agentorb-owner").write_text(OWNER)
   for n in RUNTIME_FILES:shutil.copy2(SRC/n,r/n)
   w=r/"widget";w.mkdir(mode=0o700)
   for n in WIDGET_FILES:shutil.copy2(SRC/"widget"/n,w/n)
   for n in ("events","handoffs"):mkdir(w/n)
   for n in ("data","bin"):mkdir(r/n)
   subprocess.run(["/usr/bin/ditto",str(built),str(tmp/app.name)],check=True)
   if present(app) or present(runtime):raise RuntimeError("Install path changed; nothing overwritten")
   # Both installs share one filesystem. If second move fails, roll first back.
   r.rename(runtime)
   try:(tmp/app.name).rename(app)
   except Exception:runtime.rename(r);raise
  finally:shutil.rmtree(tmp)
  if not (args.no_launch or args.test_home):subprocess.run(["/usr/bin/open",str(app)],check=True)
  print("Installed in independent mode. Optional: run configure.command; no login, hook, service or model enabled automatically.")
 else:
  if not checked_owner(runtime) or not owned_app(app):raise SystemExit("Not a matching owned beta installation. Nothing removed.")
  if (runtime/"collaboration-enabled").exists():raise SystemExit("Stop the beta collaboration service first with Ctrl-C in its Terminal window.")
  if not args.test_home:
   print("Quit AgentOrb Monitor from its orb menu before proceeding.")
   if input("Move beta app/runtime to dated recovery folder? Task history retained. [y/N] ").lower() not in ("y","yes"):return
  remove_hooks(home,runtime)
  dst=parent/("AgentOrb-uninstalled-"+datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f"));dst.mkdir(mode=0o700)
  app.rename(dst/app.name)
  try:runtime.rename(dst/runtime.name)
  except Exception:(dst/app.name).rename(app);raise
  print("Uninstalled; recoverable backup:",dst)
if __name__=="__main__":main()
