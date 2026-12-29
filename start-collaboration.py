#!/usr/bin/env python3
"""Opt-in dedicated loopback AgentFlow runtime; no automatic model request."""
import json,os,pathlib,shutil,socket,sqlite3,subprocess,sys,time,urllib.request
R=pathlib.Path(__file__).resolve().parent
P=32130; B=f"http://127.0.0.1:{P}/api"
SAFE={"execution_mode":"cli","cli_skip_permissions":"false","cross_provider_failover":"false","dynamic_replanning":"false"}
D=R/"data/agentflow.db"; flag=R/"collaboration-enabled"
def req(route,body=None):
 req=urllib.request.Request(B+route,data=None if body is None else json.dumps(body).encode(),headers={"Content-Type":"application/json"},method="GET" if body is None else "PUT")
 op=urllib.request.build_opener(urllib.request.ProxyHandler({}));return json.load(op.open(req,timeout=3))
def check_database():
 if not D.exists():return False
 if D.is_symlink() or not D.is_file():raise RuntimeError("Unsafe database location")
 wal=pathlib.Path(str(D)+"-wal");shm=pathlib.Path(str(D)+"-shm")
 if wal.is_symlink() or shm.is_symlink():raise RuntimeError("Unsafe SQLite sidecar")
 # Closed, checkpointed upstream DB is WAL-mode with no sidecars. Opening it
 # immutable avoids creating a new -shm during a read-only preflight.
 uri=D.as_uri()+"?mode=ro"+("" if wal.exists() else "&immutable=1")
 with sqlite3.connect(uri,uri=True) as db:
  data=dict(db.execute("SELECT key,value FROM settings WHERE key IN (?,?,?,?)",tuple(SAFE)))
 if data!=SAFE:raise RuntimeError("Existing beta database safety settings differ; will not start. Review using trusted local setup, do not skip permissions.")
 return True
def main():
 if (R/".agentorb-owner").read_text()!="AgentOrb Monitor public beta runtime v1\n":raise RuntimeError("Install the beta first")
 if flag.is_symlink():raise RuntimeError("Unsafe marker")
 if not all((R/"bin"/name).is_file() and os.access(R/"bin"/name,os.X_OK) for name in ("agy","codex")):
  raise RuntimeError("Configure both official CLI paths first; sign in with each provider yourself.")
 node=shutil.which("node");npm=shutil.which("npm")
 if not node or not npm:raise RuntimeError("Install Node.js 20.19+ or 22.12+ from official distribution first.")
 version=tuple(map(int,subprocess.check_output([node,"-p","process.versions.node"],text=True).strip().split(".")[:3]))
 if not ((version[0]==20 and version[1]>=19) or version>=(22,12,0)):raise RuntimeError("Unsupported Node version")
 with socket.socket() as s:
  try:s.bind(("127.0.0.1",P))
  except OSError:raise RuntimeError("Beta port 32130 occupied. No existing service touched.")
 if flag.exists():raise RuntimeError("Stale collaboration marker. Verify the old beta process stopped before removing marker.")
 cli=R/"node_modules/@argustech/agentflow/bin/cli.js"
 if not cli.is_file():
  if input("Install pinned AgentFlow 3.0.0 and dependencies from npm? [y/N] ").lower() not in ("y","yes"):return
  subprocess.run([npm,"ci","--no-audit","--no-fund"],cwd=R,check=True)
 pkg=json.loads((cli.parent.parent/"package.json").read_text())
 if pkg.get("version")!="3.0.0":raise RuntimeError("Unexpected AgentFlow version")
 existing=check_database()
 if input("Start optional collaboration server? Existing beta tasks may resume on restart. [y/N] ").lower() not in ("y","yes"):return
 env={k:v for k,v in os.environ.items() if k in {"HOME","USER","LOGNAME","TMPDIR","LANG","PATH","SHELL","TERM","HTTP_PROXY","HTTPS_PROXY","ALL_PROXY","http_proxy","https_proxy","all_proxy"} or k.startswith("LC_")}
 env.update(PATH=str(R/"bin")+":"+env.get("PATH","/usr/bin:/bin"),AGENTFLOW_DB_PATH=str(D),AGENTFLOW_HOST="127.0.0.1",PORT=str(P),NODE_ENV="production",NO_PROXY="127.0.0.1,localhost,::1",no_proxy="127.0.0.1,localhost,::1")
 os.umask(0o077)
 if not existing:
  subprocess.run([node,str(R/"init-agentflow-db.mjs")],cwd=R,env=env,check=True)
  if not check_database():raise RuntimeError("Safety initialization failed")
 proc=subprocess.Popen([node,str(cli),"--port",str(P)],cwd=R,env=env)
 try:
  for _ in range(60):
   if proc.poll() is not None:raise RuntimeError("AgentFlow exited")
   try:
    if req("/health").get("status")=="ok":break
   except Exception:time.sleep(.5)
  else:raise RuntimeError("Health check timeout")
  # The database is already safe before the listener starts; verify after startup.
  if any(req("/settings").get(k)!=v for k,v in SAFE.items()):raise RuntimeError("Safety settings check failed")
  flag.write_text("enabled\n");flag.chmod(0o600)
  print("AgentFlow enabled at http://127.0.0.1:32130/; keep this Terminal open. No job submitted. Ctrl-C to stop.")
  proc.wait()
 except KeyboardInterrupt:pass
 finally:
  if flag.is_file() and not flag.is_symlink():flag.unlink()
  if proc.poll() is None:
   proc.terminate()
   try:proc.wait(timeout=10)
   except subprocess.TimeoutExpired:proc.kill();proc.wait()
if __name__=="__main__":
 try:main()
 except (OSError,RuntimeError,ValueError,sqlite3.Error,subprocess.CalledProcessError) as e:sys.exit(str(e))
