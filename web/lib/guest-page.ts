import { prepareUnlockFeedback } from "./browser-unlock-feedback.ts";

// The guest surface is self-contained under /api/v1, so it works on the public
// API origin without exposing the identity-protected owner Web application.
export function guestPage(nonce: string) {
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><title>临时通行 · OpenHome</title>
<style nonce="${nonce}">
:root{color-scheme:light dark;--bg:#f5f4ef;--surface:#fbfaf7;--text:#292a27;--muted:#69665f;--line:#dedbd3;--accent:#9a654f;--error:#9b4d38}*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:16px system-ui,sans-serif}main{max-width:520px;margin:auto;padding:24px 16px}header{border-bottom:1px solid var(--line);padding-bottom:16px}header strong{font-size:22px}h1{font-size:24px;margin:24px 0 8px}h2{font-size:18px}p{color:var(--muted);line-height:1.5}button{font:inherit;min-height:48px;border:1px solid var(--line);border-radius:10px;background:var(--surface);color:var(--text);padding:12px 16px;cursor:pointer}button:disabled{opacity:.55;cursor:default}button:focus-visible{outline:3px solid var(--accent);outline-offset:3px}.primary{width:100%;background:var(--accent);color:white;border-color:var(--accent);font-weight:600;margin:12px 0}.door{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:16px 0;border-bottom:1px solid var(--line)}.detail{font-size:14px;color:var(--muted);margin-top:4px}.notice{padding:16px;border:1px solid var(--line);border-radius:10px;background:var(--surface);line-height:1.6}.error{color:var(--error)}#results{padding-left:20px;line-height:1.8}#refresh{margin-top:20px;width:100%}@media(prefers-color-scheme:dark){:root{--bg:#222320;--surface:#2d2e2a;--text:#f2f0e9;--muted:#c2beb4;--line:#4c4b44;--accent:#ad7963;--error:#ffb5a1}}
</style></head><body><main><header><strong>OpenHome</strong></header><h1>临时通行</h1><p id="expiry"></p><p id="status" class="notice" role="status" aria-live="polite">正在读取通行信息…</p><button id="entrances" class="primary" hidden>开大门</button><section id="doors" aria-label="授权门禁"></section><ul id="results" aria-label="开门结果"></ul><button id="refresh">刷新状态</button></main>
<script nonce="${nonce}">
const prepareUnlockFeedback = (${prepareUnlockFeedback.toString()});
let token=location.hash.slice(1),grant,busy=false,lastRequest=null;
history.replaceState(null,'',location.pathname);
// Keep the token only in this page's memory. Reloading requires reopening the
// original share link; neither preview fetches nor referrers contain the token.
const status=document.querySelector('#status'),expiry=document.querySelector('#expiry'),doors=document.querySelector('#doors'),entrances=document.querySelector('#entrances'),results=document.querySelector('#results'),refresh=document.querySelector('#refresh');
const stateText={active:'每扇门可开两次，请到门口后操作。',revoked:'此通行已被撤销',expired:'此通行已过期',exhausted:'开门次数已用完'};
const resultText={success:'开门请求已确认',failed:'开门未成功，可重试',unknown:'结果待确认，请先观察门是否已开',pending:'正在确认，请稍后刷新',denied:'当前无法开门，请查看剩余次数及有效期'};
function note(message,error=false){status.textContent=message;status.classList.toggle('error',error)}
async function api(path,options={}){const response=await fetch(location.pathname.replace(/\\/visit$/,'')+path,{...options,cache:'no-store',credentials:'omit',referrerPolicy:'no-referrer',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token,...options.headers}});const payload=await response.json();if(!response.ok||!payload.ok)throw new Error(payload.message||'请求失败');return payload.data}
function render(){if(!grant)return;const active=grant.state==='active'&&grant.expiresAt>Date.now();expiry.textContent='有效至 '+new Date(grant.expiresAt).toLocaleTimeString('zh-CN',{hour:'2-digit',minute:'2-digit'});doors.replaceChildren();entrances.hidden=!grant.doors.some(d=>d.entrance);entrances.disabled=busy||!active||!grant.doors.some(d=>d.entrance&&d.remaining>0&&!d.pending);for(const door of grant.doors){const row=document.createElement('div');row.className='door';const label=document.createElement('div');const name=document.createElement('strong');name.textContent=door.name;const detail=document.createElement('div');detail.className='detail';detail.textContent=(door.communityName?door.communityName+' · ':'')+'剩余 '+door.remaining+' 次'+(door.pending?' · 正在确认':door.uncertain?' · 有待确认请求':'');label.append(name,detail);const button=document.createElement('button');button.textContent=door.pending?'正在确认…':'开门';button.disabled=busy||!active||!door.remaining||door.pending;button.addEventListener('click',()=>open({doorId:door.id}));row.append(label,button);doors.append(row)}refresh.disabled=busy;if(!active)note(stateText[grant.state]||'此通行已过期');}
async function load(){try{grant=await api('');render();note(stateText[grant.state]||'此通行不可用')}catch(error){note(error.message,true)}}
async function open(body) {
  if(busy)return;
  const targets=grant.doors.filter(d=>body.entrance?d.entrance:d.id===body.doorId);
  if(targets.some(d=>d.uncertain)&&!confirm('上次结果待确认。请确认门未打开，再使用下一次额度。'))return;
  const feedback=prepareUnlockFeedback();
  busy=true;render();note('正在发送开门请求…');
  const action=JSON.stringify(body);
  if(!lastRequest||lastRequest.action!==action)lastRequest={action,key:crypto.randomUUID()};
  try {
    const value=await api('/open',{method:'POST',headers:{'Idempotency-Key':lastRequest.key},body:action});
    grant=value.grant;results.replaceChildren();
    for(const result of value.results) {
      const line=document.createElement('li');
      line.textContent=(grant.doors.find(d=>d.id===result.doorId)?.name||'门禁')+'：'+resultText[result.state];
      results.append(line);
    }
    const success=value.results.every(r=>r.state==='success');
    note(success?'开门请求已确认':value.results.some(r=>r.state==='success')?'部分门禁已确认，请查看逐门结果':'请查看逐门结果',!success);
    if(success)feedback.success();else feedback.failure();
    // A received unknown result is explicit: a later, confirmed user action
    // may use the second allowance. A lost HTTP reply retains the original key.
    if(value.results.every(r=>r.state!=='pending'))lastRequest=null;
  } catch(error) {
    feedback.failure();note('未收到确认。请先查看门是否已开，重试只会查询同一笔操作。',true);
  } finally {feedback.dispose();busy=false;render()}
}
entrances.addEventListener('click',()=>open({entrance:true}));refresh.addEventListener('click',load);document.addEventListener('visibilitychange',()=>{if(!document.hidden&&!busy)void load()});setInterval(()=>{if(grant&&grant.expiresAt<=Date.now())render()},1000);if(token)void load();else note('请从原始通行链接重新打开',true);
</script></body></html>`;
}
