#!/usr/bin/env bash
# Hermetic launcher contract. Mock only the network and Claude.
# Breaks caught: opt-in bypass, wrong routing, torn seed, unknown credit launch,
# and credentials passed in argv/output. Node drives independent clean fixtures.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
bash "$HERE/lib/clean-sandbox.sh" -- node - "$HERE" <<'NODE'
const fs=require('fs'), path=require('path'), cp=require('child_process'), assert=require('assert');
const scripts=process.argv[2], launcher=path.join(scripts,'claude-deepseek');
const primary=path.dirname(cp.execFileSync('/usr/bin/git',['-C',path.dirname(scripts),'rev-parse','--path-format=absolute','--git-common-dir'],{encoding:'utf8'}).trim());
let count=0, fails=0;
const roots=[];
function test(name, fn) { try { fn(); console.log('ok: '+name); count++; } catch(e) { fails++; console.error('FAIL: '+name+' — '+e.message); } }
function setup() {
 const root=fs.mkdtempSync(path.join(process.env.TMPDIR,'deepseek-')); roots.push(root);
 const home=path.join(root,'home'), bin=path.join(root,'bin'), work=path.join(root,'work');
 for(const d of [home,bin,work,path.join(home,'.claude')]) fs.mkdirSync(d,{recursive:true});
 fs.writeFileSync(path.join(home,'.claude','settings.json'),JSON.stringify({model:'native',env:{ANTHROPIC_AUTH_TOKEN:'other-secret',Claude_Code_Auto_Mode_Server:'1',KEEP:'yes'}}));
 fs.writeFileSync(path.join(bin,'curl'),`#!/usr/bin/env node
const fs=require('fs');fs.appendFileSync(process.env.CAPTURE_CURL,JSON.stringify(process.argv.slice(2))+'\\n');
const config=fs.readFileSync(0,'utf8');
if(!config.includes('Authorization: Bearer '+process.env.DEEPSEEK_API_KEY)) process.exit(8);
process.stdout.write(process.env.BALANCE_RESPONSE);
`,{mode:0o755});
 fs.writeFileSync(path.join(bin,'claude'),`#!/usr/bin/env node
require('fs').writeFileSync(process.env.CAPTURE_CHILD,JSON.stringify({env:process.env,argv:process.argv.slice(2)}));process.exit(Number(process.env.CHILD_EXIT||0));
`,{mode:0o755});
 const env={...process.env,HOME:home,PATH:bin+':'+process.env.PATH,DEEPSEEK_API_KEY:'ds-hermetic-secret',HIMMEL_DEEPSEEK_INFERENCE_OK:'1',CLAUDE_DEEPSEEK_DOTENV_ROOT:work,HIMMEL_SECRETS_KEYRING:'off',CLAUDE_DEEPSEEK_CWD:path.dirname(scripts),CAPTURE_CURL:path.join(root,'curl.jsonl'),CAPTURE_CHILD:path.join(root,'child.json'),BALANCE_RESPONSE:JSON.stringify({is_available:true,balance_infos:[{currency:'USD',total_balance:'50.00',granted_balance:'0',topped_up_balance:'50.00'}]})};
 return {root,home,bin,work,env};
}
function run(f, want=0, args=[]) {
 // A mode-000 working directory cannot be spawned into: enter it first, then lock it.
 const argv=f.lockCwd?['-c','cd "$1" && chmod 000 . && shift && exec bash "$@"','_',f.cwd,launcher,...args]:[launcher,...args];
 const r=cp.spawnSync('bash',argv,{env:f.env,cwd:f.lockCwd?f.home:f.cwd||path.dirname(scripts),encoding:'utf8'});
 assert.strictEqual(r.status,want,'exit '+r.status+' want '+want+'; '+r.stderr);
 if(want!==0) assert(!fs.existsSync(f.env.CAPTURE_CHILD),'Claude launched after refusal');
 assert(!(r.stdout+r.stderr).includes('ds-hermetic-secret'),'secret leaked in output');
 if(fs.existsSync(f.env.CAPTURE_CURL)) assert(!fs.readFileSync(f.env.CAPTURE_CURL,'utf8').includes('ds-hermetic-secret'),'secret leaked in curl argv');
 return r;
}
function child(f) {return JSON.parse(fs.readFileSync(f.env.CAPTURE_CHILD,'utf8'));}
function matrix(f, rules) {
 const p=path.join(f.root,'matrix.json');
 fs.writeFileSync(p,JSON.stringify({providers:{deepseek:{region:'CN'}},rules,default:'deny'})); f.env.CLAUDE_DEEPSEEK_EGRESS_MATRIX=p;
}
const cell={corpus:'himmel-code',provider:'deepseek',purpose:'inference',verdict:'conditional',condition:'HIMMEL_DEEPSEEK_INFERENCE_OK=1'};
test('missing station opt-in refuses before network',()=>{const f=setup(); delete f.env.HIMMEL_DEEPSEEK_INFERENCE_OK;run(f,3);assert(!fs.existsSync(f.env.CAPTURE_CURL));});
for(const flag of ['0','true','yes','2',' 1']) test('invalid station flag '+JSON.stringify(flag)+' refuses',()=>{const f=setup();f.env.HIMMEL_DEEPSEEK_INFERENCE_OK=flag;run(f,3);});
test('dotenv-only opt-in refuses even when key loads',()=>{const f=setup();delete f.env.HIMMEL_DEEPSEEK_INFERENCE_OK;delete f.env.DEEPSEEK_API_KEY;fs.writeFileSync(path.join(f.work,'.env'),'DEEPSEEK_API_KEY="ds-hermetic-secret"\nHIMMEL_DEEPSEEK_INFERENCE_OK=1\n');run(f,3);assert(!fs.existsSync(f.env.CAPTURE_CURL));});
test('documented routing, labels, auto-mode, args and balance log',()=>{const f=setup();const r=run(f,0,['--model','sonnet','hello']);const c=child(f);for(const [k,v] of Object.entries({ANTHROPIC_BASE_URL:'https://api.deepseek.com/anthropic',ANTHROPIC_AUTH_TOKEN:'ds-hermetic-secret',ANTHROPIC_API_KEY:'',ANTHROPIC_MODEL:'sonnet',ANTHROPIC_DEFAULT_OPUS_MODEL:'deepseek-flash[1m]',ANTHROPIC_DEFAULT_SONNET_MODEL:'deepseek-flash[1m]',ANTHROPIC_DEFAULT_HAIKU_MODEL:'deepseek-flash',CLAUDE_CODE_SUBAGENT_MODEL:'deepseek-flash',CLAUDE_CODE_MAX_CONTEXT_TOKENS:'786432',CLAUDE_CODE_AUTO_MODE_SERVER:'0',CLAUDE_CODE_EFFORT_LEVEL:'max'})) assert.strictEqual(c.env[k],v,k);assert.strictEqual(c.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW,undefined,'no compact size is set');for(const tier of ['OPUS','SONNET','HAIKU'])assert(c.env['ANTHROPIC_DEFAULT_'+tier+'_MODEL_NAME'].includes('DeepSeek'));assert.deepStrictEqual(c.argv,['--model','sonnet','hello']);assert(!JSON.stringify(c.argv).includes('ds-hermetic-secret'));assert(r.stderr.includes('lane=deepseek')&&r.stderr.includes('balance=50.00'));assert(fs.readFileSync(f.env.CAPTURE_CURL,'utf8').includes('https://api.deepseek.com/user/balance'));});
test('an ambient helper backstop never replaces the lane own helper model',()=>{const f=setup();f.env.CLAUDE_CODE_SUBAGENT_MODEL='sonnet';f.env.CLAUDE_CODE_SUBAGENT_EFFORT='medium';run(f);assert.strictEqual(child(f).env.CLAUDE_CODE_SUBAGENT_MODEL,'deepseek-flash');});
test('the launching session identity never reaches the child',()=>{const f=setup();f.env.CLAUDE_JOB_DIR='/leaked/job';f.env.CLAUDE_CODE_MESSAGING_SOCKET='/leaked/sock';f.env.CLAUDE_CODE_MESSAGING_TOKEN='leaked-token';run(f);const c=child(f);assert.strictEqual(c.env.ANTHROPIC_MODEL,'sonnet','env capture missing');for(const k of ['CLAUDE_JOB_DIR','CLAUDE_CODE_MESSAGING_SOCKET','CLAUDE_CODE_MESSAGING_TOKEN'])assert(!(k in c.env),k+' reached the child');});
test('seeded settings drop env CLAUDE_CODE_AUTO_MODE_SERVER',()=>{const f=setup();run(f,0);const j=JSON.parse(fs.readFileSync(path.join(f.home,'.claude-deepseek','settings.json'),'utf8'));assert(!Object.keys(j.env).some(k=>k.toUpperCase()==='CLAUDE_CODE_AUTO_MODE_SERVER'));assert.strictEqual(j.env.KEEP,'yes');});
test('seed pre-approves the CLAUDE.md external imports on an already-trusted config',()=>{const f=setup();const dir=path.join(f.home,'.claude-deepseek');fs.mkdirSync(dir);const config=path.join(dir,'.claude.json');fs.writeFileSync(config,JSON.stringify({hasCompletedOnboarding:true,projects:{[primary]:{hasTrustDialogAccepted:true}}}));run(f);const j=JSON.parse(fs.readFileSync(config,'utf8'));assert.strictEqual(j.projects[primary].hasClaudeMdExternalIncludesApproved,true);assert.strictEqual(j.projects[primary].hasClaudeMdExternalIncludesWarningShown,true);});
test('seed preserves unrelated JSON and is idempotent',()=>{const f=setup();const dir=path.join(f.home,'.claude-deepseek');fs.mkdirSync(dir);const config=path.join(dir,'.claude.json');fs.writeFileSync(config,JSON.stringify({unrelated:42,projects:{[primary]:{keep:'yes'}}}));run(f);const first=fs.readFileSync(config,'utf8'),j=JSON.parse(first);assert.strictEqual(j.unrelated,42);assert.strictEqual(j.hasCompletedOnboarding,true);assert.strictEqual(j.projects[primary].keep,'yes');assert.strictEqual(j.projects[primary].hasTrustDialogAccepted,true);const s=JSON.parse(fs.readFileSync(path.join(dir,'settings.json'),'utf8'));assert(!s.model);assert(!s.env.ANTHROPIC_AUTH_TOKEN);assert.strictEqual(s.env.KEEP,'yes');assert(!fs.existsSync(dir+'.seed-lock'));run(f);assert.strictEqual(fs.readFileSync(config,'utf8'),first);});
test('actual vault cwd cannot be authorized by a CWD override',()=>{const f=setup();f.cwd=f.work;f.env.LUNA_VAULT_PATH=f.work;run(f,3);});
test('actual PHI cwd cannot be authorized by a CWD override',()=>{const f=setup();f.cwd=f.work;fs.writeFileSync(path.join(f.work,'.salus'),'');run(f,3);});
test('handover inference permitted when outside vault',()=>{const f=setup();f.cwd=f.work;f.env.HANDOVER_DIR=f.work;run(f);});
for(const kind of ['vault','nested-vault-handover','salus','parent-salus','salus-profile','unknown'])test(kind+' refuses despite opt-in',()=>{const f=setup();f.cwd=f.work;if(kind.includes('vault'))f.env.LUNA_VAULT_PATH=f.work;if(kind==='nested-vault-handover')f.env.HANDOVER_DIR=f.work;if(kind.startsWith('salus'))fs.writeFileSync(path.join(f.work,kind==='salus-profile'?'.salus-profile':'.salus'),'');if(kind==='parent-salus'){fs.writeFileSync(path.join(f.work,'.salus'),'');const nested=path.join(f.work,'nested');fs.mkdirSync(nested);f.cwd=nested;}const r=run(f,3);if(kind.includes('vault'))assert(r.stderr.includes('vault corpus'));if(kind.includes('salus'))assert(r.stderr.includes('PHI-marked'));});
test('explicit deny beats later allow',()=>{const f=setup();matrix(f,[{...cell,verdict:'deny'},{...cell,verdict:'allow'}]);run(f,3);});
test('wildcard hard deny beats explicit conditional',()=>{const f=setup();matrix(f,[{corpus:'*',provider:'*',purpose:'*',verdict:'deny',hard:true},cell]);run(f,3);});
test('wildcard allow cannot authorize a provider',()=>{const f=setup();matrix(f,[{corpus:'*',provider:'*',purpose:'*',verdict:'allow'}]);run(f,3);});
test('unknown condition refuses',()=>{const f=setup();matrix(f,[{...cell,condition:'some other condition'}]);run(f,3);});
test('extraction cell cannot authorize inference',()=>{const f=setup();matrix(f,[{...cell,purpose:'extraction'}]);run(f,3);});
for(const response of [JSON.stringify({is_available:true,balance_infos:[{currency:'USD',total_balance:'2.99'}]}),JSON.stringify({is_available:false,balance_infos:[{currency:'USD',total_balance:'50'}]}),'{}','not json',JSON.stringify({is_available:true,balance_infos:[{currency:'CNY',total_balance:'50'}]}),JSON.stringify({is_available:true,balance_infos:[{currency:'USD',total_balance:null}]}),JSON.stringify({is_available:true,balance_infos:[{currency:'USD',total_balance:'NaN'}]})]) test('unavailable, low or unknown balance refuses '+response,()=>{const f=setup();f.env.BALANCE_RESPONSE=response;run(f,5);});
test('exact balance floor accepted',()=>{const f=setup();f.env.BALANCE_RESPONSE=JSON.stringify({is_available:true,balance_infos:[{currency:'USD',total_balance:'3.00'}]});run(f);});
test('custom balance floor enforced',()=>{const f=setup();f.env.DEEPSEEK_MIN_BALANCE_USD='51';run(f,5);});
test('missing key refuses',()=>{const f=setup();delete f.env.DEEPSEEK_API_KEY;assert(run(f,2).stderr.includes('DEEPSEEK_API_KEY missing'));});
test('malformed seed refuses',()=>{const f=setup();fs.mkdirSync(path.join(f.home,'.claude-deepseek'));fs.writeFileSync(path.join(f.home,'.claude-deepseek','.claude.json'),'{');run(f,4);});
const phiLib=path.join(scripts,'guardrails','testlib-phi-dirs.sh');
function phi(...args){const r=cp.spawnSync('bash',['-c','. "$1" && shift && "$@"','_',phiLib,...args],{encoding:'utf8'});assert.strictEqual(r.status,0,args.join(' ')+': '+r.stderr);return r.stdout.replace(/\n$/,'');}
const needsChmod=['C8','C9','C12','C13','C14','C17','C22','C23'];
for(const id of phi('phi_dirs_cases').split('\n')){
 if(needsChmod.includes(id)&&process.getuid()===0){console.log('skip: '+id+' — chmod 000 takes nothing away from root');continue;}
 const reader=phi('phi_dirs_expect',id,'reader'), covered=reader.startsWith('covered'), unreadable=reader==='unreadable';
 test('PHI list row '+id+' ('+reader+')',()=>{
  const f=setup();phi('phi_dirs_build',id,f.home);
  try {
   const override=phi('phi_dirs_expect',id,'override');
   delete f.env.CLAUDE_GLM_CONFIG_DIR;
   if(override.startsWith('home:'))f.env.CLAUDE_GLM_CONFIG_DIR=path.join(f.home,override.slice(5));
   if(override.startsWith('rel:'))f.env.CLAUDE_GLM_CONFIG_DIR=override.slice(4);
   const permittedUnlessListed=path.join(f.home,id==='C22'?'work':'phi-root-fixture');
   f.cwd=permittedUnlessListed;f.env.HANDOVER_DIR=permittedUnlessListed;f.lockCwd=id==='C22';
   const r=run(f,covered||unreadable?3:0);
   if(covered)assert(r.stderr.includes('guarded workspace'),r.stderr);
   if(phi('phi_dirs_expect',id,'rc_roots')==='2')assert(r.stderr.includes('unprovable: ')||(f.lockCwd&&process.platform==='darwin'&&r.stderr.includes('cannot verify egress policy or workspace')),r.stderr);
  } finally { phi('phi_dirs_restore',f.home); }
 });
}
for(const root of roots)fs.rmSync(root,{recursive:true,force:true});
console.log(count+' passed; '+fails+' failed');process.exit(fails?1:0);
NODE
