#!/usr/bin/env python3
"""Real optional local backend startup/stop and read-only MCP, fake CLIs, isolated DB. Requires free beta port."""
import argparse,json,os,pathlib,select,shutil,signal,subprocess,sys,time,urllib.request
a=argparse.ArgumentParser();a.add_argument("--directory",type=pathlib.Path,required=True);a.add_argument("--deps",type=pathlib.Path,required=True);ns=a.parse_args()
src=pathlib.Path(__file__).resolve().parent.parent;r=ns.directory.resolve();r.mkdir(mode=0o700);(r/'bin').mkdir();(r/'data').mkdir();(r/'home').mkdir()
for n in ('start-collaboration.py','init-agentflow-db.mjs','review-mcp.mjs','production-mcp.mjs'):shutil.copy2(src/n,r/n)
(r/'.agentorb-owner').write_text('AgentOrb Monitor public beta runtime v1\n')
for n in ('agy','codex'):
 p=r/'bin'/n;p.write_text('#!/bin/sh\nprintf "%s\\n" "$@" >> "'+str(r/'cli-probe.log')+'"\nexit 1\n');p.chmod(0o700)
(r/'node_modules').symlink_to(ns.deps.resolve())
node=shutil.which('node');assert node
env={'HOME':str(r/'home'),'PATH':str(pathlib.Path(node).parent)+':/usr/bin:/bin','LANG':'en_US.UTF-8','TMPDIR':str(r),'USER':'beta-test'}
log=(r/'service.log').open('w')
s=subprocess.Popen([sys.executable,str(r/'start-collaboration.py')],cwd=r,env=env,stdin=subprocess.PIPE,stdout=log,stderr=subprocess.STDOUT,text=True,start_new_session=True)
s.stdin.write('y\n');s.stdin.flush()
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
def read(route):return json.load(opener.open('http://127.0.0.1:32130/api'+route,timeout=2))
m=None
try:
 deadline=time.monotonic()+35
 while time.monotonic()<deadline:
  if s.poll() is not None:raise RuntimeError('Isolated backend exited; see service.log')
  if (r/'collaboration-enabled').exists():break
  time.sleep(.5)
 else:raise RuntimeError('isolated startup timed out')
 h=read('/health');assert h['status']=='ok' and h['pool']['running']==h['pool']['queued']==0
 settings=read('/settings');assert {k:settings.get(k) for k in ('execution_mode','cli_skip_permissions','cross_provider_failover','dynamic_replanning')}=={'execution_mode':'cli','cli_skip_permissions':'false','cross_provider_failover':'false','dynamic_replanning':'false'}
 assert read('/pipelines')==[]
 print('Fresh beta service health, safe settings, empty pipeline list: PASS',flush=True)
 m=subprocess.Popen([node,str(r/'review-mcp.mjs')],env=env,cwd=r,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
 def send(obj):m.stdin.write(json.dumps(obj)+'\n');m.stdin.flush()
 def recv(i):
  for _ in range(6):
   if not select.select([m.stdout],[],[],5)[0]:raise RuntimeError('MCP timeout')
   line=m.stdout.readline()
   if not line:raise RuntimeError('MCP closed')
   x=json.loads(line)
   if x.get('id')==i:return x
  raise RuntimeError('Missing MCP answer')
 send({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':'2025-03-26','capabilities':{},'clientInfo':{'name':'beta-smoke','version':'1.0'}}});assert recv(1).get('result')
 send({'jsonrpc':'2.0','method':'notifications/initialized'})
 send({'jsonrpc':'2.0','id':2,'method':'tools/list','params':{}});tools=recv(2)['result']['tools']; print('MCP exposes',len(tools),'tools')
 for i,n in [(3,'review_status'),(4,'production_status')]:
  send({'jsonrpc':'2.0','id':i,'method':'tools/call','params':{'name':n,'arguments':{}}})
  result=recv(i)['result'];assert not result.get('isError'),result
  obj=json.loads(result['content'][0]['text']);assert obj['protocolVersion']=='1.2.0' and obj['status']=='ok'
  print(n,'read-only handshake PASS')
 assert read('/pipelines')==[]
finally:
 if m is not None:
  m.terminate()
  try:m.wait(timeout=5)
  except subprocess.TimeoutExpired:m.kill();m.wait()
 if s.poll() is None:
  os.killpg(s.pid,signal.SIGINT)
  try:s.wait(timeout=15)
  except subprocess.TimeoutExpired:os.killpg(s.pid,signal.SIGTERM);s.wait(timeout=5)
 log.close()
assert not (r/'collaboration-enabled').exists()
try:read('/health')
except Exception:pass
else:raise RuntimeError('isolated service did not stop')
if (r/'cli-probe.log').exists():raise RuntimeError('Unexpected stub CLI invocation; no actual provider was called')
print('Graceful stop clears marker; no CLI or model invocation: PASS')
