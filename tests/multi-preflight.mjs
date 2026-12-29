import {registerProduction} from './production-mcp.mjs';
import fs from 'node:fs/promises';
import path from 'node:path';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
let runs=0, count=0, agents=[],pipelines={},tasks={},outputs={},fail=false;
const root=path.join(path.dirname(fileURLToPath(import.meta.url)),'production-inbox');
const tools={};
const api=async(route,body)=>{
 if(route==='/agents'){if(body){agents.push(body);return body}return agents}
 if(route==='/pipelines'){const p={id:'p_mock_'+(++count),...body,status:'running'};pipelines[p.id]=p;return p}
 if(/^\/pipelines\/p_mock_\d+$/.test(route))return pipelines[route.split('/').at(-1)];
 if(route.endsWith('/tasks')&&route.startsWith('/pipelines/')){const pid=route.split('/')[2];if(body){const t={id:'t_mock_'+count,...body,status:'queued'};tasks[pid]=t;return t}return [tasks[pid]]}
 if(route.endsWith('/run')){runs++;const pid=route.split('/')[2];if(fail)throw Error('simulated timeout');tasks[pid].status='running';return {ok:true}}
 if(route.includes('/runs')){const t=Object.values(tasks).find(t=>t.id===route.split('/')[3]);return [{status:'completed',model:t.model,stdout:'PASS',totalTokens:0}]}
 throw Error('Unknown mock route '+route);
};
registerProduction({registerTool:(n,s,h)=>tools[n]=h},{api,healthy:async()=>({status:'ok',pool:{running:0,queued:0}})});
const call=async(n,a,expectError=false)=>{let x=await tools[n](a);assert.equal(!!x.isError,expectError,n+':'+JSON.stringify(x));return expectError?x.content[0].text:JSON.parse(x.content[0].text)};

const a={requestId:'multi-preflight-01',target:'antigravity',title:'multi fixture',brief:'test',criteria:'test',inputNames:['ref1.txt','ref2.txt'],outputNames:['out1.txt','out2.txt'],imagePolicy:'none',maxFileMiB:25,localLargeFilesApproved:false,userApproved:true};
const d=path.join(root,a.requestId,'inputs');await fs.mkdir(d,{recursive:true});await fs.writeFile(path.join(d,'ref1.txt'),'first');await fs.writeFile(path.join(d,'ref2.txt'),'second');
const pre=await call('preflight_production',a);assert.equal(pre.protocolVersion,'1.2.0');assert.equal(pre.status,'ready_for_authorization');assert.equal(pre.inputs.length,2);assert.equal(pre.totalInputBytes,11);assert.equal(pre.requiresCallerApproval,true);assert.equal(runs,0);
await call('preflight_production',{...a,outputNames:['REF1.TXT']},true);
await call('preflight_production',{...a,maxFileMiB:26},true);
await call('preflight_production',{...a,inputNames:['missing.txt']},true);
await fs.symlink(path.join(d,'ref1.txt'),path.join(d,'link.txt'));await call('preflight_production',{...a,inputNames:['link.txt']},true);
const big=path.join(d,'big.txt');const fd=await fs.open(big,'w');await fd.truncate(26*1024*1024);await fd.close();
await call('preflight_production',{...a,inputNames:['big.txt']},true);
const large=await call('preflight_production',{...a,inputNames:['big.txt'],maxFileMiB:32,localLargeFilesApproved:true});assert.equal(large.totalInputBytes,26*1024*1024);assert.equal(large.requiresCallerApproval,true);
assert.equal(runs,0);
const p=await call('submit_production',a);assert.equal(runs,1);
const repeated=await call('preflight_production',a);assert.equal(repeated.status,'existing_request');assert.equal(runs,1);
const work=pipelines[p.pipeline].workingDir;tasks[p.pipeline].status='completed';await fs.writeFile(path.join(work,'out1.txt'),'one');
assert.equal((await call('get_production',{requestId:a.requestId,phase:'initial'})).status,'output_missing');
await call('record_production_audit',{requestId:a.requestId,phase:'initial',decision:'reviewing',evidence:'partial'},true);
await fs.writeFile(path.join(work,'out2.txt'),'two');
const got=await call('get_production',{requestId:a.requestId,phase:'initial'});assert.equal(got.status,'completed');assert.equal(got.artifacts.length,2);
await call('record_production_audit',{requestId:a.requestId,phase:'initial',decision:'reviewing',evidence:'both present'});
await call('record_production_audit',{requestId:a.requestId,phase:'initial',decision:'pass',evidence:'both correct'});
await fs.writeFile(path.join(work,'out2.txt'),'changed');
assert.equal((await call('get_production',{requestId:a.requestId,phase:'initial'})).status,'audit_artifact_changed');
console.log('PASS: protocol handshake, dry multi-file preflight, limits, conflicts, missing/symlink, existing task, partial output denied, all outputs bound, no live model calls.');
