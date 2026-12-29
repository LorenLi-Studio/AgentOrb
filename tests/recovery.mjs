import {registerProduction} from './production-mcp.mjs';
import fs from 'node:fs/promises';
import path from 'node:path';
import assert from 'node:assert/strict';
import {fileURLToPath} from 'node:url';
let calls=0,seq=0,agents=[],pipes={},jobs={},runs={};
const root=path.join(path.dirname(fileURLToPath(import.meta.url)),'production-inbox'),tools={};
const api=async(route,body)=>{
 if(route==='/agents'){if(body){agents.push(body);return body}return agents}
 if(route==='/pipelines'){const p={id:'p_recovery_'+(++seq),...body,status:'running'};pipes[p.id]=p;return p}
 if(/^\/pipelines\/p_recovery_\d+$/.test(route))return pipes[route.split('/').at(-1)];
 if(route.endsWith('/tasks')&&route.startsWith('/pipelines/')){const pid=route.split('/')[2];if(body){const t={id:'t_recovery_'+seq,...body,status:'queued'};jobs[pid]=t;return t}return [jobs[pid]]}
 if(route.endsWith('/run')){calls++;const pid=route.split('/')[2];jobs[pid].status='running';return {ok:true}}
 if(route.includes('/runs'))return [runs[route.split('/')[3]]].filter(Boolean);
 throw Error('Unknown route '+route);
};
registerProduction({registerTool:(n,s,h)=>tools[n]=h},{api,healthy:async()=>({status:'ok',pool:{running:0,queued:0}})});
const call=async(n,a,err=false)=>{const x=await tools[n](a);assert.equal(!!x.isError,err,n+':'+JSON.stringify(x));return err?x.content[0].text:JSON.parse(x.content[0].text)};
const args={requestId:'recovery-case-01',target:'antigravity',title:'mock actual timeout',brief:'test',criteria:'test',inputNames:[],outputNames:['result.txt'],imagePolicy:'native_then_web',userApproved:true};
let p=await call('submit_production',args);assert.equal(p.timeoutSeconds,1800);assert.equal(jobs[p.pipeline].timeoutMs,1800000);
let j=jobs[p.pipeline];j.status='failed';pipes[p.pipeline].status='blocked';runs[j.id]={status:'failed',model:j.model,startedAt:new Date(Date.now()-5000).toISOString(),completedAt:new Date(Date.now()+5000).toISOString(),error:'error: interrupted',stdout:'started'};
let q=await call('get_production',{requestId:args.requestId,phase:'initial'});assert.equal(q.status,'output_missing');
await fs.writeFile(path.join(pipes[p.pipeline].workingDir,'result.txt'),'actual draft');
q=await call('get_production',{requestId:args.requestId,phase:'initial'});assert.equal(q.status,'recovered_pending_review');assert.equal(q.originalTaskStatus,'failed');assert.equal(j.status,'failed');
let q2=await call('get_production',{requestId:args.requestId,phase:'initial'});assert.equal(q2.status,q.status);assert.equal(calls,1);
const art=await call('get_production_artifact',{requestId:args.requestId,phase:'initial',artifactName:'result.txt'});assert.equal(art.text,'actual draft');
await call('record_production_audit',{requestId:args.requestId,phase:'initial',decision:'pass',evidence:'should fail'},true);
await call('record_production_audit',{requestId:args.requestId,phase:'initial',decision:'reviewing',evidence:'actual audit'});
await call('record_production_audit',{requestId:args.requestId,phase:'initial',decision:'repair_required',evidence:'specific correction'});
let rep=await call('submit_production_repair',{requestId:args.requestId,title:'repair',feedback:'correct only',criteria:'correct',imagePolicy:'none',timeBudgetSeconds:1200,userApproved:true});assert.equal(rep.timeoutSeconds,1200);assert.equal(calls,2);assert.equal(await fs.readFile(path.join(pipes[rep.pipeline].workingDir,'result.txt'),'utf8'),'actual draft');
await fs.writeFile(path.join(pipes[p.pipeline].workingDir,'result.txt'),'changed after audit');
assert.equal((await call('get_production',{requestId:args.requestId,phase:'initial'})).status,'recovery_artifact_changed');
await call('submit_production_repair',{requestId:args.requestId,title:'repair',feedback:'correct only',criteria:'correct',imagePolicy:'none',userApproved:true},true);assert.equal(calls,2);
const wrong={...args,requestId:'recovery-case-02',imagePolicy:'none'};let w=await call('submit_production',wrong);let t=jobs[w.pipeline];t.status='failed';pipes[w.pipeline].status='blocked';runs[t.id]={status:'failed',model:t.model,startedAt:new Date(Date.now()-5000).toISOString(),completedAt:new Date(Date.now()+5000).toISOString(),error:'permission denied',stdout:'blocked'};
await fs.writeFile(path.join(pipes[w.pipeline].workingDir,'result.txt'),'not safe');
assert.equal((await call('get_production',{requestId:wrong.requestId,phase:'initial'})).status,'failed');
console.log('PASS: timeout recovery, failed record preserved, partial output blocked, no extra submission, audit gating, copied repair, changed file denied, permission failure not recovered, adaptive deadline.');
