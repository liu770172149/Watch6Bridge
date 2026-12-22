'use strict';
const base='/app/Watch6Gateway', $=id=>document.getElementById(id);
let current=null,draft=null,draftHash=null,busy=false,dirty=false,pairTimer=null;
const clone=o=>JSON.parse(JSON.stringify(o));
function message(text,kind=''){ $('notice').textContent=text; $('notice').className=kind; }
function changed(){dirty=true;$('dirty').textContent='有未保存修改';}
function el(tag,text,cls){const e=document.createElement(tag);if(text!==undefined)e.textContent=text;if(cls)e.className=cls;return e;}
function input(parent,obj,key,title,type='text',options=null){
 const l=el('label',title);let control;
 if(options){control=el('select');for(const [value,name] of options){const o=el('option',name);o.value=value;control.append(o);}}
 else {control=el('input');control.type=type;if(type==='number')control.step='1';}
 const val=obj[key];control.value=Array.isArray(val)?val.join(', '):(val??'');
 control.addEventListener('input',()=>{obj[key]=type==='number'?Number(control.value):key==='TrustedProxies'?control.value.split(',').map(x=>x.trim()).filter(Boolean).map(x=>x.includes('/')?x:x+(x.includes(':')?'/128':'/32')):control.value;changed();});
 l.append(control);parent.append(l);return control;
}
function button(parent,title,fn,cls=''){const b=el('button',title,cls);b.type='button';b.addEventListener('click',fn);parent.append(b);return b;}
function secure(){if(location.protocol!=='https:'){throw Error('请通过飞牛 HTTPS 管理入口操作（保护证书私钥、Token 与配对码）。');}}
async function api(path,body){
 const post=body!==undefined;
 const r=await fetch(base+'/api/'+path,{method:post?'POST':'GET',credentials:'same-origin',cache:'no-store',headers:post?{'Content-Type':'application/json','X-Watch-CSRF':current.csrf}:{},body:post?JSON.stringify(body):undefined});
 let d;try{d=await r.json();}catch{throw Error('网关响应异常，请重新打开飞牛应用。');}
 if(!r.ok)throw Error(d.error||d.code||('请求失败 '+r.status));
 return d;
}
async function action(fn){if(busy)return;busy=true;document.querySelectorAll('button').forEach(b=>b.disabled=true);try{await fn();}catch(e){message(e.message,'error');}finally{busy=false;document.querySelectorAll('button').forEach(b=>b.disabled=false);}}
function tab(name){document.querySelectorAll('.panel').forEach(p=>p.hidden=p.id!==name);document.querySelectorAll('[data-tab]').forEach(b=>b.classList.toggle('active',b.dataset.tab===name));if(name==='pair'&&current)action(loadDevices);}
document.querySelectorAll('[data-tab]').forEach(b=>b.onclick=()=>tab(b.dataset.tab));
function serviceStatus(){const s=$('status');s.textContent=current.ready?'网关运行中':'网关未运行';s.className='badge '+(current.ready?'ok':'fail');$('listen').textContent=current.config.Server.Listen;$('directory').textContent=current.directory;}
function resetSensitive(){for(const id of ['cert','key','token','cert-file','key-file'])$(id).value='';$('disable-tls').checked=false;}
async function load(force=false){const d=await api('config');current=d;serviceStatus();if(force||!dirty){draft=clone(d.config);draftHash=d.hash;resetSensitive();render();dirty=false;$('dirty').textContent='未修改';}if(d.message)message(d.message,'error');}
const types=[['metric_readonly','飞牛指标'],['ha_state','HA 只读状态'],['ha_switch','HA 灯光/开关'],['ha_scene','HA 场景'],['wol','网络唤醒 WOL']];
const icons=['','light','switch','scene','temp','humidity','sensor','cpu','mem','disk','server','power'].map(x=>[x,x||'默认']);
const risks=[['readonly','只读'],['low','低风险'],['medium','中风险（长按确认）']];
function render(){
 const n=$('network-fields');n.replaceChildren();
 input(n,draft.Server,'Listen','监听 IP 与端口（例如 192.168.1.10:8765）');
 input(n,draft.Server,'TrustedProxies','Lucky 私网 IP（可直接填写 IP，多个用逗号隔开）');
 $('tls-state').textContent=draft.Server.TLSCert?'已配置 TLS 证书':'内网 HTTP（无需证书；仅允许指定 Lucky）';
 const h=$('ha-fields');h.replaceChildren();input(h,draft.HA,'BaseURL','HA HTTP(S) 地址（例如 http://192.168.1.20:8123）');
 $('token-state').textContent=draft.HA.TokenFile?'Token 已配置，内容不可查看':'尚未配置 Token';
 const adv=$('advanced-fields');adv.replaceChildren();
 [['PairTTL','配对码有效期（秒）'],['TokenTTL','设备 Token 有效期（秒）'],['IdempotencyTTL','操作记录去重有效期（秒）'],['StaleAfter','状态过期时间（秒）'],['DashboardTimeout','仪表盘超时（毫秒）'],['ItemTimeout','单项超时（毫秒）']].forEach(([k,t])=>input(adv,draft.Server,k,t,'number'));
 renderGroups();renderPair();
}
function newItem(){return {ID:'',Title:'',Type:'metric_readonly',Icon:'',Risk:'readonly',EntityID:'',Provider:'cpu_percent',MountPath:'',MAC:'',Broadcast:'',ProbeAddr:''};}
function renderGroups(){
 const target=$('groups');target.replaceChildren();
 draft.Groups.forEach((g,gi)=>{
  const card=el('article',undefined,'group'),head=el('div',undefined,'card-title');head.append(el('h3','分组 '+(gi+1)));button(head,'删除分组',()=>{if(confirm('删除该分组及其所有项目？')){draft.Groups.splice(gi,1);changed();renderGroups();}},'danger');card.append(head);
  const grid=el('div',undefined,'grid');input(grid,g,'ID','分组 ID');input(grid,g,'Title','显示名称');card.append(grid);
  g.Items.forEach((it,i)=>{
   const row=el('div',undefined,'item'),bar=el('div',undefined,'card-title');bar.append(el('strong','项目 '+(i+1)));button(bar,'删除',()=>{g.Items.splice(i,1);changed();renderGroups();},'danger');row.append(bar);
   const fields=el('div',undefined,'grid');
   input(fields,it,'ID','项目 ID');input(fields,it,'Title','显示名称');input(fields,it,'Icon','图标','text',icons);
   const type=input(fields,it,'Type','类型','text',types);
   type.addEventListener('change',()=>{it.EntityID='';it.Provider='';it.MountPath='';it.MAC='';it.Broadcast='';it.ProbeAddr='';it.Risk=it.Type==='ha_switch'?'low':['ha_scene','wol'].includes(it.Type)?'medium':'readonly';if(it.Type==='metric_readonly')it.Provider='cpu_percent';renderGroups();});
   const riskOptions=it.Type==='ha_switch'?risks.slice(1):['ha_scene','wol'].includes(it.Type)?risks.slice(2):risks.slice(0,1);
   input(fields,it,'Risk','风险等级','text',riskOptions);
   if(it.Type.startsWith('ha_'))input(fields,it,'EntityID','HA entity_id（如 light.study）');
   if(it.Type==='metric_readonly'){
    const metric=input(fields,it,'Provider','指标类型','text',[['cpu_percent','CPU'],['mem_percent','内存'],['gateway_status','网关状态'],['disk_usage','磁盘使用率']]);
    metric.addEventListener('change',()=>{if(it.Provider!=='disk_usage')it.MountPath='';renderGroups();});
    if(it.Provider==='disk_usage')input(fields,it,'MountPath','实际挂载路径（如 /vol1）');
   }
   if(it.Type==='wol'){input(fields,it,'MAC','目标 MAC');input(fields,it,'Broadcast','固定 IPv4 广播地址');input(fields,it,'ProbeAddr','可选 TCP 探测（IP:端口）');}
   row.append(fields);card.append(row);
  });
  button(card,'＋ 添加项目',()=>{g.Items.push(newItem());changed();renderGroups();});target.append(card);
 });
}
function cards(){return current.config.Groups.flatMap(g=>g.Items.map(it=>({id:it.ID,title:g.Title+' / '+it.Title,risk:it.Risk})));}
function choices(container,selected){container.replaceChildren();for(const item of cards()){const l=el('label',item.title+' · '+item.risk),c=el('input');c.type='checkbox';c.value=item.id;c.checked=selected.includes(item.id);l.prepend(c);container.append(l);}}
function selected(container){return [...container.querySelectorAll('input:checked')].map(c=>c.value);}
function renderPair(){choices($('pair-items'),cards().filter(x=>x.risk==='readonly').map(x=>x.id));}
async function loadDevices(){
 const d=await api('devices'),target=$('devices');target.replaceChildren();
 if(!d.devices?.length){target.append(el('p','暂无配对设备'));return;}
 for(const dev of d.devices){const c=el('article',undefined,'device');c.append(el('h3',dev.deviceName||'未命名设备'));c.append(el('p',dev.deviceId+' · '+(dev.revokedAt?'已撤销':'有效期至 '+new Date(dev.expiresAt*1000).toLocaleString())));if(!dev.revokedAt){const box=el('div',undefined,'choices');choices(box,Object.keys(dev.grants||{}));c.append(box);
  button(c,'保存此设备授权',()=>action(async()=>{secure();if(!confirm('更新此设备的控制权限？'))return;await api('devices/'+dev.deviceId+'/grant',{items:selected(box)});message('设备授权已更新','success');await loadDevices();}));
  button(c,'撤销设备',()=>action(async()=>{secure();if(!confirm('撤销后设备必须重新配对，继续？'))return;await api('devices/'+dev.deviceId+'/revoke',{});message('设备已撤销','success');await loadDevices();}),'danger');}
 target.append(c);}
}
$('add-group').onclick=()=>{if(draft){draft.Groups.push({ID:'',Title:'新分组',Items:[newItem()]});changed();renderGroups();}};
for(const [file,text] of [['cert-file','cert'],['key-file','key']])$(file).onchange=()=>action(async()=>{secure();const f=$(file).files[0];if(f){if(f.size>131072)throw Error('文件过大');$(text).value=await f.text();changed();}});
for(const id of ['cert','key','token','disable-tls'])$(id).oninput=changed;
$('refresh').onclick=()=>action(async()=>{await load();message('状态已更新','success');});
$('discard').onclick=()=>action(async()=>{if(!dirty||confirm('放弃未保存修改？'))await load(true);});
$('restart').onclick=()=>action(async()=>{if(!confirm('重启网关？未保存的修改不会应用。'))return;await api('restart',{});await load();message('网关已重启','success');});
$('save').onclick=()=>action(async()=>{if(!draft)return;secure();if(!confirm('保存配置并重启网关？手表连接会短暂中断。'))return;
 await api('save',{Config:draft,Hash:draftHash,Token:$('token').value.trim(),Certificate:$('cert').value.trim(),PrivateKey:$('key').value.trim(),DisableTLS:$('disable-tls').checked});
 await load(true);message('已保存并应用配置','success');});
$('ha-probe').onclick=()=>action(async()=>{secure();await api('ha-probe',{});message('HA 连接及 Token 验证成功','success');});
$('devices-refresh').onclick=()=>action(loadDevices);
$('pair-create').onclick=()=>action(async()=>{secure();if(dirty)throw Error('请先保存项目配置');const items=selected($('pair-items'));if(!items.length)throw Error('请选择至少一个项目');if(!confirm('生成新的配对码？旧配对码将失效。'))return;const d=await api('pair-codes',{items});$('pair-code').textContent=d.pairCode;clearTimeout(pairTimer);pairTimer=setTimeout(()=>{$('pair-code').textContent='配对码已过期';},current.config.Server.PairTTL*1000);});
window.addEventListener('beforeunload',e=>{if(dirty){e.preventDefault();e.returnValue='';}});
action(()=>load(true));
