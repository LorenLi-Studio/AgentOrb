#!/bin/bash
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
binary="$src/build/AgentOrb Monitor.app/Contents/MacOS/AgentOrbMonitor"
node="$(command -v node || true)"; [ -n "$node" ] || { echo "Node.js required for bridge fixtures";exit 1; }
deps="${AGENTORB_TEST_DEPS:-$src/node_modules}"
[ -d "$deps/@argustech/agentflow" ] || { echo "Install pinned dependencies before running bridge fixtures";exit 1; }
qa="$(mktemp -d)"
qa="$(cd "$qa" && pwd -P)"
trap 'rm -rf "$qa"' EXIT
# Tests never make real provider calls or touch the real installation.
for t in --check-product-settings --check-completion-semantics --check-interaction-complete --check-hover-panel --check-final-approval --check-workload-metrics --check-concurrent-handoff --check-production-recovery --check-mcp-link --check-archived-pipeline --check-handoff --check-independent --check-relay-crescent --check-completion-notice --check-quota-recovery --check-docking --check-badge-theme --check-nebula --check-motion-details --check-independent-privacy; do "$binary" "$t"; done
mkdir "$qa/homes"
home="$qa/homes/clean"
python3 "$src/installer.py" install --test-home "$home"
if python3 "$src/installer.py" install --test-home "$home"; then echo "FAIL: overwrite allowed";exit 1;fi
python3 - "$home" <<'PY'
import json,pathlib,sys,shlex
h=pathlib.Path(sys.argv[1]).resolve();r=h/"Applications/AgentOrb-runtime"
assert not any((r/x).exists() for x in ["quota-enabled","collaboration-enabled","work-marker-scan-enabled","ag-status-enabled"])
assert not (h/".gemini").exists() and not (h/".codex").exists()
assert (r/"init-agentflow-db.mjs").exists()
assert not (r/"data/agentflow.db").exists()
p=h/".codex/hooks.json";p.parent.mkdir()
our={"type":"command","command":shlex.join(["/usr/bin/python3",str(r/"widget/lifecycle-status.py"),"GPT"]),"timeout":3}
other={"type":"command","command":"echo another","timeout":3}
p.write_text(json.dumps({"hooks":{"Stop":[{"hooks":[our,other]}]}}))
p=h/".gemini/config/hooks.json";p.parent.mkdir(parents=True)
our["command"]=shlex.join(["/usr/bin/python3",str(r/"widget/lifecycle-status.py"),"Gemini"])
p.write_text(json.dumps({"agentorb-beta-status":{"enabled":True,"PreInvocation":[our],"Stop":[our]},"another":{"enabled":True}}))
print("Fresh install privacy and fixture hook setup OK")
PY
python3 "$src/installer.py" uninstall --test-home "$home"
python3 - "$home" <<'PY'
import json,pathlib,sys
h=pathlib.Path(sys.argv[1]).resolve();a=h/"Applications";assert not (a/"AgentOrb Monitor.app").exists() and not (a/"AgentOrb-runtime").exists()
backups=list(a.glob("AgentOrb-uninstalled-*"));assert len(backups)==1 and (backups[0]/"AgentOrb-runtime/.agentorb-owner").is_file()
assert json.loads((h/".codex/hooks.json").read_text())["hooks"]["Stop"][0]["hooks"]==[{"type":"command","command":"echo another","timeout":3}]
assert json.loads((h/".gemini/config/hooks.json").read_text())=={"another":{"enabled":True}}
print("PASS: uninstall keeps backup, removes only beta hooks")
PY
python3 "$src/widget/work-status.py" self-test
python3 "$src/widget/handoff-status.py" --self-test
mkdir "$qa/init";mkdir "$qa/init/data";cp "$src/init-agentflow-db.mjs" "$qa/init/";ln -s "$deps" "$qa/init/node_modules"
AGENTFLOW_DB_PATH="$qa/init/data/agentflow.db" "$node" "$qa/init/init-agentflow-db.mjs"
# Fresh database should reject destructive reinitialization
if AGENTFLOW_DB_PATH="$qa/init/data/agentflow.db" "$node" "$qa/init/init-agentflow-db.mjs" >/dev/null 2>&1; then echo "FAIL: existing DB reinitialized";exit 1;fi
for suite in test recovery audit-boundary concurrent-audit delivery multi-preflight;do
 dir="$qa/$suite";mkdir "$dir";ln -s "$deps" "$dir/node_modules";cp "$src/production-mcp.mjs" "$src/tests/$suite.mjs" "$dir/";(cd "$dir"; "$node" "$suite.mjs")
done
mkdir "$qa/review";ln -s "$deps" "$qa/review/node_modules"
cd "$qa/review"
SRC="$src" "$node" --input-type=module <<'NODE'
import fs from 'node:fs/promises';
let s=await fs.readFile(process.env.SRC+'/review-mcp.mjs','utf8')
let harness=await fs.readFile(process.env.SRC+'/tests/review-contract.mjs','utf8')
const marker="import assert from 'node:assert/strict';";
if(!harness.includes(marker))throw Error("Missing mock")
const api=/async function api\(route,body\)\{[\s\S]*?\n\}\nasync function healthy/;
if(!api.test(s))throw Error("API boundary changed");
s=s.replace(api,'async function api(route,body){return mockApi(route,body)}\nasync function healthy');
s=s.replace("const server=new McpServer({name:","const unusedServer=new McpServer({name:");
s=s.replace("server.registerTool('review_status'","const tools={};const server={registerTool:(n,s,h)=>tools[n]=h};\nserver.registerTool('review_status'");
s=s.replace("registerProduction(server,{api,healthy});\nawait server.connect(new StdioServerTransport());","");
s=s.replace("import {registerProduction,protocolVersion} from './production-mcp.mjs';","const protocolVersion='1.2.0';");
if(s.includes('fetch(')||s.includes('server.connect(')||s.includes('registerProduction(server')||!s.includes('return mockApi(route,body)')||!s.includes('const tools={}'))throw Error('Unsafe mock; not executing');
await fs.writeFile('qa.mjs',s+'\n'+harness.slice(harness.indexOf(marker)));
await fs.writeFile('collaboration-enabled','test-only flag')
NODE
"$node" qa.mjs
echo "PASS: offline release regression, no model calls"
