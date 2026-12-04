import { prepareUnlockFeedback } from "./browser-unlock-feedback.ts";

export function guestPage(nonce: string) {
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><title>开门</title>
<style nonce="${nonce}">
:root{color-scheme:light dark;--bg:#fff;--text:#171717;--muted:#595959;--accent:#0866d9;--error:#b3261e;--success:#236834;--disabled:#e5e7eb}*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:20px system-ui,sans-serif}main{max-width:520px;margin:auto;padding:24px 20px 40px}h1{font-size:26px;margin:0 0 24px}button{font:inherit;min-height:80px;width:100%;border:0;border-radius:14px;padding:20px;background:var(--accent);color:#fff;font-size:26px;font-weight:600;cursor:pointer;touch-action:manipulation}button:focus-visible{outline:3px solid var(--text);outline-offset:4px}button:disabled{background:var(--disabled);color:var(--muted);cursor:default}#actions{display:grid;gap:24px}#status{white-space:pre-line;line-height:1.5;font-size:22px;padding:16px 0;margin:0 0 12px;font-weight:600}#status:empty{display:none}#status.error{color:var(--error)}#status.success{color:var(--success)}#refresh{margin-top:24px;min-height:52px;font-size:20px;background:transparent;color:var(--accent);border:1px solid currentColor}.spinner{display:inline-block;width:24px;height:24px;border:3px solid currentColor;border-right-color:transparent;border-radius:50%;margin-right:12px;vertical-align:middle;animation:spin .8s linear infinite}@keyframes spin{to{transform:rotate(360deg)}}@media(prefers-reduced-motion:reduce){.spinner{animation:none}}@media(prefers-color-scheme:dark){:root{--bg:#111;--text:#f5f5f5;--muted:#c1c1c1;--accent:#126bd1;--error:#ffb4ab;--success:#91d59d;--disabled:#303238}}
</style></head><body><main><h1>开门</h1><section id="actions" aria-label="开门"></section><button id="refresh" hidden>更新状态</button><p id="status" role="status" aria-live="polite">加载中…</p></main>
<script nonce="${nonce}">
const prepareUnlockFeedback = (${prepareUnlockFeedback.toString()});
const token=location.hash.slice(1);
let view,busy=false,busyID=null,lastRequest=null;
const status=document.querySelector('#status'),actions=document.querySelector('#actions'),refresh=document.querySelector('#refresh');
function note(message,kind=''){status.textContent=message;status.className=kind}
const GUEST_API_BASE='/api/v1/guest-access';
async function api(path,options={}){const response=await fetch(GUEST_API_BASE+path,{...options,signal:AbortSignal.timeout(20000),cache:'no-store',credentials:'omit',referrerPolicy:'no-referrer',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token,...options.headers}});const payload=await response.json();if(!response.ok||!payload.ok){const error=new Error(payload.message||'请求失败');error.status=response.status;throw error}return payload.data}
function render(){
 if(!view)return;actions.replaceChildren();
 for(const action of view.actions){const button=document.createElement('button');if(busy&&busyID===action.id){const spinner=document.createElement('span');spinner.className='spinner';spinner.setAttribute('aria-hidden','true');button.append(spinner)}button.append(document.createTextNode(action.label));button.disabled=busy||!action.available;button.setAttribute('aria-busy',String(busy&&busyID===action.id));button.addEventListener('click',()=>open(action));actions.append(button)}
 refresh.disabled=busy;refresh.hidden=view.state!=='active'||!view.needsRefresh;
}
async function load(){try{view=await api('');render();note(view.state==='active'?(view.needsRefresh?'请确认门是否已开':''):'链接已失效')}catch(error){const invalid=[400,401,403,410].includes(error.status);note(invalid?'链接已失效':'连接失败，请重试','error');refresh.hidden=invalid}}
async function open(action){
 if(busy||!action.available)return;
 if(action.requiresConfirmation&&!confirm('确认门还没开？'))return;
 const feedback=prepareUnlockFeedback();busy=true;busyID=action.id;note('');render();
 const body=JSON.stringify(action.id==='entrance'?{entrance:true}:{doorId:action.id});
 if(!lastRequest||lastRequest.body!==body)lastRequest={body,key:crypto.randomUUID()};
 try{
  const result=await api('/open',{method:'POST',headers:{'Idempotency-Key':lastRequest.key},body});view=result.view;
  note((result.success?'✓ ':'')+result.message,result.success?'success':'error');if(result.success)feedback.success();else feedback.failure();
  if(!result.keepRequestKey)lastRequest=null;
 }catch(error){
  feedback.failure();
  if([400,401,403,410].includes(error.status)){lastRequest=null;await load();note('暂时无法使用，请联系发送人','error')}
  else note('未确认，请检查门是否已开','error');
 }finally{feedback.dispose();busy=false;busyID=null;render()}
}
refresh.addEventListener('click',load);document.addEventListener('visibilitychange',()=>{if(!document.hidden&&!busy)void load()});if(token)void load();else note('链接无效，请联系发送人','error');
</script></body></html>`;
}
