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
const deliveryRoot=path.join(path.dirname(root),'mock-downloads');await fs.mkdir(deliveryRoot,{recursive:true});registerProduction({registerTool:(n,s,h)=>tools[n]=h},{api,deliveryRoot,healthy:async()=>({status:'ok',pool:{running:0,queued:0}})});
const call=async(n,a,expectError=false)=>{let x=await tools[n](a);assert.equal(!!x.isError,expectError,n+':'+JSON.stringify(x));return expectError?x.content[0].text:JSON.parse(x.content[0].text)};
let id='fixture-contract-01';const d=path.join(root,id,'inputs');await fs.mkdir(d,{recursive:true});await fs.writeFile(path.join(d,'reference.txt'),'reference');
const args={requestId:id,target:'antigravity',title:'fixture',brief:'create artifact',criteria:'expected',inputNames:['reference.txt'],outputNames:['draft.txt'],imagePolicy:'none',userApproved:true};
let p=await call('submit_production',args);assert.equal(runs,1);
assert.equal((await call('submit_production',args)).existing,true);assert.equal(runs,1);
await call('submit_production',{...args,brief:'different'},true);
tasks[p.pipeline].status='completed';
assert.equal((await call('get_production',{requestId:id,phase:'initial'})).status,'output_missing');
await fs.writeFile(path.join(pipelines[p.pipeline].workingDir,'draft.txt'),'draft incorrect');
assert.equal((await call('get_production',{requestId:id,phase:'initial'})).status,'completed');
const repair={requestId:id,title:'fixture repair',feedback:'replace draft incorrect with corrected',criteria:'corrected',imagePolicy:'none',userApproved:true};
await call('submit_production_repair',repair,true);
await call('record_production_audit',{requestId:id,phase:'initial',decision:'reviewing',evidence:'mock audit'});
await call('record_production_audit',{requestId:id,phase:'initial',decision:'repair_required',evidence:'mock known defect'});
let rep=await call('submit_production_repair',repair);assert.equal(runs,2);
assert.equal(await fs.readFile(path.join(pipelines[rep.pipeline].workingDir,'reference.txt'),'utf8'),'reference');
assert.equal(await fs.readFile(path.join(pipelines[rep.pipeline].workingDir,'draft.txt'),'utf8'),'draft incorrect');
assert.equal((await call('submit_production_repair',repair)).existing,true);assert.equal(runs,2);
tasks[rep.pipeline].status='completed';assert.equal((await call('get_production',{requestId:id,phase:'repair'})).status,'output_unchanged');
await fs.writeFile(path.join(pipelines[rep.pipeline].workingDir,'draft.txt'),'corrected');
assert.equal((await call('get_production',{requestId:id,phase:'repair'})).status,'completed');
assert.equal(await fs.readFile(path.join(pipelines[p.pipeline].workingDir,'draft.txt'),'utf8'),'draft incorrect');
await call('record_production_audit',{requestId:id,phase:'repair',decision:'reviewing',evidence:'mock final audit'});
await call('record_production_audit',{requestId:id,phase:'repair',decision:'repair_required',evidence:'third attempt forbidden'},true);
await call('record_production_audit',{requestId:id,phase:'repair',decision:'pass',evidence:'corrected'});
const a={requestId:id,phase:'repair',artifactName:'draft.txt',destinationName:'Final.txt',userApproved:true};
const x=await call('export_production_artifact',a);assert.equal(x.uploaded,false);assert.equal(x.existing,false);assert.equal(await fs.readFile(path.join(deliveryRoot,'Final.txt'),'utf8'),'corrected');
assert.equal((await call('export_production_artifact',a)).existing,true);
await fs.writeFile(path.join(deliveryRoot,'Conflict.txt'),'user original');await call('export_production_artifact',{...a,destinationName:'Conflict.txt'},true);assert.equal(await fs.readFile(path.join(deliveryRoot,'Conflict.txt'),'utf8'),'user original');
await call('export_production_artifact',{...a,phase:'initial'},true);await call('export_production_artifact',{...a,destinationName:'wrong.png'},true);
await fs.symlink(path.join(deliveryRoot,'Conflict.txt'),path.join(deliveryRoot,'link.txt'));await call('export_production_artifact',{...a,destinationName:'link.txt'},true);
await fs.writeFile(path.join(pipelines[rep.pipeline].workingDir,'draft.txt'),'edited after audit');await call('export_production_artifact',{...a,destinationName:'Changed.txt'},true);assert.equal(await fs.readdir(deliveryRoot).then(v=>v.includes('Changed.txt')),false);console.log('PASS: verified local delivery, idempotence, no overwrite, pending/rejected blocked, extension mismatch, symlink blocked, post-audit drift blocked.');
