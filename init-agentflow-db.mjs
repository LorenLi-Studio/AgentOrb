// Initialize ONLY a new dedicated beta database, with safe settings before any listener starts.
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath,pathToFileURL} from 'node:url';
const root=path.dirname(fileURLToPath(import.meta.url));
const expected=path.join(root,'data','agentflow.db');
if(process.env.AGENTFLOW_DB_PATH!==expected || fs.existsSync(expected) || fs.lstatSync(path.dirname(expected)).isSymbolicLink()) throw Error('New dedicated beta DB required');
const dep=path.join(root,'node_modules/@argustech/agentflow');
if(JSON.parse(fs.readFileSync(path.join(dep,'package.json'),'utf8')).version!=='3.0.0')throw Error('Unexpected AgentFlow dependency');
const conn=await import(pathToFileURL(path.join(dep,'dist-server/server/db/connection.js')));
const {createTables}=await import(pathToFileURL(path.join(dep,'dist-server/server/db/schema.js')));
const {seedDatabase}=await import(pathToFileURL(path.join(dep,'dist-server/server/db/seed.js')));
const db=conn.getDb();
try {
 createTables(db);seedDatabase(db);
 const safe={execution_mode:'cli',cli_skip_permissions:'false',cross_provider_failover:'false',dynamic_replanning:'false'};
 const put=db.prepare('INSERT OR REPLACE INTO settings(key,value) VALUES(?,?)');
 db.transaction(()=>{for(const [k,v]of Object.entries(safe))put.run(k,v)})();
 for(const [k,v]of Object.entries(safe))if(db.prepare('SELECT value FROM settings WHERE key=?').get(k)?.value!==v)throw Error('Safety check failed');
 console.log('New isolated DB initialized; safety checked. No service started.');
} finally{conn.closeDb()}
