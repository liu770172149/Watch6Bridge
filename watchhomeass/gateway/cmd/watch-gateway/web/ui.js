'use strict';
const base='/app/Watch6Gateway', $=id=>document.getElementById(id);
let current=null,draft=null,draftHash=null,busy=false,dirty=false,pairTimer=null;
let haGeneration=0;
let haState={loaded:false,loading:false,configured:false,error:'',entities:[]};
let haSearch=new WeakMap(),haManual=new WeakMap(),haAuto=new WeakMap();
const clone=o=>JSON.parse(JSON.stringify(o));
function message(text,kind=''){ $('notice').textContent=text; $('notice').className=kind; }
function changed(){dirty=true;$('dirty').textContent='有未保存修改';}
function el(tag,text,cls){const e=document.createElement(tag);if(text!==undefined)e.textContent=text;if(cls)e.className=cls;return e;}
function portFromListen(listen){
 const s=String(listen||'').trim(),idx=s.lastIndexOf(':');
 const n=idx>=0?Number(s.slice(idx+1)):Number(s);
 return Number.isInteger(n)&&n>=1024&&n<=65535?n:8765;
}
function rawPortText(listen){
 const s=String(listen||'').trim(),idx=s.lastIndexOf(':');
 return idx>=0?s.slice(idx+1):s;
}
function isLegacyLoopback(listen){
 const s=String(listen||'').trim();
 return s.startsWith('127.0.0.1:')||s.startsWith('[::1]:');
}
function trimRunes(s,max){return [...String(s||'')].slice(0,max).join('');}
function slugifyEntityID(entityId,selfItem){
 let s=String(entityId||'').toLowerCase().replace(/[^a-z0-9_-]+/g,'_').replace(/^_+|_+$/g,'');
 if(!/^[a-z0-9]/.test(s))s='ha_'+s;
 s=s.slice(0,44);
 const used=new Set();
 for(const g of (draft?.Groups||[])){
  if(g.ID)used.add(g.ID);
  for(const x of (g.Items||[]))if(x!==selfItem&&x.ID)used.add(x.ID);
 }
 if(!used.has(s))return s;
 for(let n=2;n<1000;n++){const cand=s.slice(0,48-String(n).length-1)+'_'+n;if(!used.has(cand))return cand;}
 return s;
}
function input(parent,obj,key,title,type='text',options=null){
 const l=el('label',title);let control;
 if(options){control=el('select');for(const [value,name] of options){const o=el('option',name);o.value=value;control.append(o);}}
 else {control=el('input');control.type=type;if(type==='number')control.step='1';}
 const val=obj[key];control.value=val??'';
 control.addEventListener('input',()=>{obj[key]=type==='number'?Number(control.value):control.value;changed();});
 l.append(control);parent.append(l);return control;
}
function button(parent,title,fn,cls=''){const b=el('button',title,cls);b.type='button';b.addEventListener('click',fn);parent.append(b);return b;}
async function api(path,body){
 const post=body!==undefined;
 const r=await fetch(base+'/api/'+path,{method:post?'POST':'GET',credentials:'same-origin',cache:'no-store',headers:post?{'Content-Type':'application/json','X-Watch-CSRF':current.csrf}:{},body:post?JSON.stringify(body):undefined});
 let d;try{d=await r.json();}catch{throw Error('网关响应异常，请重新打开飞牛应用。');}
 if(r.status===409&&d.code==='card_changed'){await loadFlashTab();throw Error('闪卡已更新，请核对后重新确认。');}
 if(!r.ok)throw Error(d.error||d.code||('请求失败 '+r.status));
 return d;
}
async function action(fn){if(busy)return;busy=true;document.querySelectorAll('button').forEach(b=>b.disabled=true);try{await fn();}catch(e){message(e.message,'error');}finally{busy=false;document.querySelectorAll('button').forEach(b=>b.disabled=false);}}
function activeTab(){const b=document.querySelector('[data-tab].active');return b?b.dataset.tab:'network';}
function tab(name){
 document.querySelectorAll('.panel').forEach(p=>p.hidden=p.id!==name);
 document.querySelectorAll('[data-tab]').forEach(b=>b.classList.toggle('active',b.dataset.tab===name));
 if(name==='pair'&&current)action(loadDevices);
 if(name==='flash'&&current)action(loadFlashTab);
 if(name==='items'&&current&&!haState.loaded&&!haState.loading)loadHAEntities(false);
}
document.querySelectorAll('[data-tab]').forEach(b=>b.onclick=()=>tab(b.dataset.tab));
function serviceStatus(){
 const s=$('status');s.textContent=current.ready?'网关运行中':'网关未运行';s.className='badge '+(current.ready?'ok':'fail');
 const port=portFromListen(current.config.Server.Listen);
 $('listen').textContent=isLegacyLoopback(current.config.Server.Listen)?('端口 '+port+'（旧版仅本机）'):('端口 '+port+'（局域网私网转发）');
 $('directory').textContent=current.directory;
}
function resetSensitive(){$('token').value='';$('disable-tls').checked=false;if($('mail163-password'))$('mail163-password').value='';}
function updateLuckyGuide(){
 const guide=$('lucky-guide');
 const raw=rawPortText(draft?.Server?.Listen),n=Number(raw);
 const valid=Number.isInteger(n)&&n>=1024&&n<=65535;
 const port=valid?String(n):raw||'8765';
 const ips=(current?.lanIPs||[]);
 const targets=ips.length?ips.map(ip=>'http://'+ip+':'+port).join(' 或 '):('http://<飞牛局域网IP>:'+port);
 guide.replaceChildren();
 guide.className=valid?'help':'warn';
 if(!valid){guide.append(el('strong','端口号需为 1024–65535 之间的整数。'));return;}
 guide.append(el('strong','Lucky Web 转发配置参考：'));
 guide.append(el('div','后端目标地址填写 '+targets+'（公网开启 HTTPS，仅放行 /watch/v1/ 路径）。'));
 guide.append(el('div','无需在飞牛端填写 Lucky 私网 IP 或上传证书；不要将端口 '+port+' 直接映射到公网，也不要转发飞牛管理页面。'));
}
function renderHAStatus(){
 const box=$('ha-entities-status');if(!box)return;
 box.className='ha-banner';
 if(!haDraftMatchesSaved()){box.textContent='HA 地址或 Token 已修改，请保存后再拉取实体列表。';return;}
 if(haState.loading){box.textContent='正在从 Home Assistant 拉取实体列表…';return;}
 if(haState.error){box.className='ha-banner warn';box.textContent='HA 实体获取失败（'+haState.error+'）。已保留现有配置，可点击「刷新 HA 实体」重试或切换手动填写。';return;}
 if(!haState.loaded){box.textContent=current?.config?.HA?.BaseURL?'等待拉取 Home Assistant 实体列表…':'尚未配置 Home Assistant：请先在「Home Assistant」页填写地址与 Token 并保存，再回到此页下拉选择实体。';return;}
 if(!haState.configured){box.textContent='尚未配置 Home Assistant：请先在「Home Assistant」页填写地址与 Token 并保存，即可自动拉取实体下拉选择。';return;}
 const avail=haState.entities.filter(e=>e.available).length;
 box.className='ha-banner ok';
 box.textContent='已从 Home Assistant 加载 '+haState.entities.length+' 个受支持实体（其中 '+avail+' 个当前在线；涵盖灯光、开关、场景与传感器）。';
}
function invalidateHAEntities(){
 haGeneration++;
 haState={loaded:false,loading:false,configured:false,error:'',entities:[]};
 renderHAStatus();renderGroups();
}
function haDraftMatchesSaved(){
 return Boolean(current&&draft&&draftHash===current.hash&&draft.HA.BaseURL===current.config.HA.BaseURL&&!$('token').value.trim());
}
async function loadHAEntities(notify=false){
 if(haState.loading||!haDraftMatchesSaved())return;
 const generation=++haGeneration,hash=current.hash;
 const isCurrent=()=>generation===haGeneration&&current?.hash===hash&&haDraftMatchesSaved();
 haState.loading=true;haState.error='';renderHAStatus();
 try{
  const d=await api('ha-entities');
  if(!isCurrent())return;
  haState={loaded:true,loading:false,configured:Boolean(d.configured),error:'',entities:Array.isArray(d.entities)?d.entities:[]};
  renderHAStatus();renderGroups();
  if(notify)message(haState.configured?('已刷新 '+haState.entities.length+' 个 HA 实体'):'尚未配置 Home Assistant','success');
 }catch(e){
  if(!isCurrent())return;
  haState={loaded:true,loading:false,configured:Boolean(current?.config?.HA?.BaseURL),error:e.message||'请求失败',entities:[]};
  renderHAStatus();renderGroups();
  if(notify)message(e.message,'error');
 }
}
async function load(force=false){
 const d=await api('config');const hashChanged=current?.hash!==d.hash;current=d;serviceStatus();
 if(force||!dirty){
  draft=clone(d.config);draftHash=d.hash;
  haSearch=new WeakMap();haManual=new WeakMap();haAuto=new WeakMap();
  resetSensitive();if(hashChanged||force)invalidateHAEntities();render();dirty=false;$('dirty').textContent='未修改';
 }
 if(hashChanged&&dirty)invalidateHAEntities();
 if(activeTab()==='items'&&!haState.loaded&&!haState.loading)loadHAEntities(false);
 if(d.message)message(d.message,'error');
}
const types=[['metric_readonly','飞牛指标'],['ha_state','HA 只读状态'],['ha_switch','HA 灯光/开关'],['ha_scene','HA 场景'],['wol','网络唤醒 WOL']];
const icons=['','light','switch','scene','temp','humidity','sensor','cpu','mem','disk','server','power'].map(x=>[x,x||'默认']);
const risks=[['readonly','只读'],['low','低风险'],['medium','中风险（长按确认）']];
function render(){
 const n=$('network-fields');n.replaceChildren();
 const portLabel=el('label','转发端口号（1024–65535，默认 8765）');
 const portInput=el('input');portInput.type='number';portInput.min='1024';portInput.max='65535';portInput.step='1';
 portInput.value=String(portFromListen(draft.Server.Listen));
 portInput.addEventListener('input',()=>{
  const p=portInput.value.trim();
  draft.Server.Listen=':'+p;
  draft.Server.TrustedProxies=[];
  changed();updateLuckyGuide();
 });
 portLabel.append(portInput);n.append(portLabel);
 $('legacy-loopback-note').hidden=!isLegacyLoopback(current.config.Server.Listen);
 updateLuckyGuide();
 const hasLegacyTLS=Boolean(draft.Server.TLSCert);
 $('legacy-tls-box').hidden=!hasLegacyTLS;
 if(hasLegacyTLS)$('tls-state').textContent='检测到旧版配置了内网 TLS 证书。如已改由 Lucky 负责公网 HTTPS 转发，建议勾选下方选项清除旧证书。';
 const h=$('ha-fields');h.replaceChildren();const haURL=input(h,draft.HA,'BaseURL','HA HTTP(S) 地址（例如 http://192.168.1.20:8123）');
 haURL.addEventListener('input',()=>invalidateHAEntities());
 $('token-state').textContent=draft.HA.TokenFile?'Token 已配置，内容不可查看':'尚未配置 Token';
 if(!draft.Mail163)draft.Mail163={Enabled:false,Username:'',PasswordFile:'',IMAPAddr:'',PollIntervalSec:300};
 if($('mail163-enabled')){$('mail163-enabled').checked=Boolean(draft.Mail163.Enabled);}
 if($('mail163-fields')){
  const mf=$('mail163-fields');mf.replaceChildren();
  input(mf,draft.Mail163,'Username','163 邮箱地址（例如 name@163.com）');
  if(!draft.Mail163.PollIntervalSec)draft.Mail163.PollIntervalSec=300;
  input(mf,draft.Mail163,'PollIntervalSec','轮询间隔（秒，默认 300）','number');
 }
 if($('mail163-state'))$('mail163-state').textContent=draft.Mail163.PasswordFile?'授权码已配置（0600 私有文件，不可查看）':'尚未配置授权码';
 const adv=$('advanced-fields');adv.replaceChildren();
 [['PairTTL','配对码有效期（秒）'],['TokenTTL','设备 Token 有效期（秒）'],['IdempotencyTTL','操作记录去重有效期（秒）'],['StaleAfter','状态过期时间（秒）'],['DashboardTimeout','仪表盘超时（毫秒）'],['ItemTimeout','单项超时（毫秒）']].forEach(([k,t])=>input(adv,draft.Server,k,t,'number'));
 renderHAStatus();renderGroups();renderPair();
}
function newItem(){return {ID:'',Title:'',Type:'metric_readonly',Icon:'',Risk:'readonly',EntityID:'',Provider:'cpu_percent',MountPath:'',MAC:'',Broadcast:'',ProbeAddr:''};}
function formatEntityOption(e){
 const kind=e.classLabel?(e.domain==='sensor'||e.domain==='binary_sensor'?e.classLabel+e.domainLabel:e.domainLabel+'·'+e.classLabel):e.domainLabel;
 return e.friendlyName+'（'+kind+' · '+e.stateLabel+'） ['+e.entityId+']';
}
function roleHintForType(t){
 if(t==='ha_switch')return '手表端：新鲜态单击开/关，陈旧态先刷新';
 if(t==='ha_scene')return '手表端：长按 800ms 触发场景';
 return '手表端：仅只读展示状态/数值';
}
function renderEntityDescription(descEl,it){
 const matched=haState.entities.find(e=>e.entityId===it.EntityID);
 const roleHint=roleHintForType(it.Type);
 descEl.className='entity-desc';
 if(matched){
  descEl.textContent=matched.description+' ｜ '+roleHint;
  if(!matched.available){descEl.className='entity-desc warn';descEl.textContent+='（当前离线/不可用，仍可保存）';}
  return;
 }
 if(it.EntityID){
  const reason=haState.error?'HA 暂不可达':(haState.configured?'未在当前 HA 实体列表中找到':'尚未配置 HA');
  descEl.className='entity-desc warn';
  descEl.textContent='当前已配置：'+it.EntityID+'（'+reason+'） ｜ '+roleHint;
  return;
 }
 const scope=it.Type==='ha_switch'?'仅列灯光 light / 开关 switch':it.Type==='ha_scene'?'仅列场景 scene':'支持传感器 sensor / 状态传感器 binary_sensor / 灯光 / 开关';
 descEl.textContent='请从下拉框选择 Home Assistant 实体（'+scope+'）。';
}
function populateEntitySelect(sel,it,query){
 sel.replaceChildren();
 const placeholder=el('option','-- 请选择 Home Assistant 实体 --');placeholder.value='';sel.append(placeholder);
 const q=String(query||'').trim().toLowerCase();
 const eligible=haState.entities.filter(e=>Array.isArray(e.itemTypes)&&e.itemTypes.includes(it.Type));
 const filtered=q?eligible.filter(e=>(e.friendlyName+' '+e.entityId+' '+e.domainLabel+' '+(e.classLabel||'')+' '+e.description).toLowerCase().includes(q)):eligible;
 let hasCurrent=false;
 for(const e of filtered){
  if(e.entityId===it.EntityID)hasCurrent=true;
  const o=el('option',formatEntityOption(e));o.value=e.entityId;sel.append(o);
 }
 if(it.EntityID&&!hasCurrent){
  const existing=eligible.find(e=>e.entityId===it.EntityID);
  const o=el('option',existing?formatEntityOption(existing):(it.EntityID+'（当前已配置 · 未在 HA 列表中找到）'));
  o.value=it.EntityID;sel.append(o);
 }
 sel.value=it.EntityID||'';
}
function renderGroups(){
 const target=$('groups');target.replaceChildren();
 draft.Groups.forEach((g,gi)=>{
  const card=el('article',undefined,'group'),head=el('div',undefined,'card-title');head.append(el('h3','分组 '+(gi+1)));button(head,'删除分组',()=>{if(confirm('删除该分组及其所有项目？')){draft.Groups.splice(gi,1);changed();renderGroups();}},'danger');card.append(head);
  const grid=el('div',undefined,'grid');input(grid,g,'ID','分组 ID');input(grid,g,'Title','显示名称');card.append(grid);
  g.Items.forEach((it,i)=>{
   const row=el('div',undefined,'item'),bar=el('div',undefined,'card-title');bar.append(el('strong','项目 '+(i+1)));button(bar,'删除',()=>{g.Items.splice(i,1);changed();renderGroups();},'danger');row.append(bar);
   const fields=el('div',undefined,'grid');
   const idInput=input(fields,it,'ID','项目 ID');
   const titleInput=input(fields,it,'Title','显示名称');
   const iconInput=input(fields,it,'Icon','图标','text',icons);
   const type=input(fields,it,'Type','类型','text',types);
   type.addEventListener('change',()=>{
    it.EntityID='';it.Provider='';it.MountPath='';it.MAC='';it.Broadcast='';it.ProbeAddr='';
    it.Risk=it.Type==='ha_switch'?'low':['ha_scene','wol'].includes(it.Type)?'medium':'readonly';
    if(it.Type==='metric_readonly')it.Provider='cpu_percent';
    haSearch.delete(it);haAuto.delete(it);
    renderGroups();
   });
   const riskOptions=it.Type==='ha_switch'?risks.slice(1):['ha_scene','wol'].includes(it.Type)?risks.slice(2):risks.slice(0,1);
   input(fields,it,'Risk','风险等级','text',riskOptions);
   if(it.Type==='metric_readonly'){
    const metric=input(fields,it,'Provider','指标类型','text',[['cpu_percent','CPU'],['mem_percent','内存'],['gateway_status','网关状态'],['disk_usage','磁盘使用率']]);
    metric.addEventListener('change',()=>{if(it.Provider!=='disk_usage')it.MountPath='';renderGroups();});
    if(it.Provider==='disk_usage')input(fields,it,'MountPath','实际挂载路径（如 /vol1）');
   }
   if(it.Type==='wol'){input(fields,it,'MAC','目标 MAC');input(fields,it,'Broadcast','固定 IPv4 广播地址');input(fields,it,'ProbeAddr','可选 TCP 探测（IP:端口）');}
   row.append(fields);
   if(it.Type.startsWith('ha_')){
    const picker=el('div',undefined,'ha-picker');
    const top=el('div',undefined,'card-title');
    top.append(el('span','Home Assistant 实体选择','ha-picker-title'));
    const fallbackAllowed=Boolean(haManual.get(it))||Boolean(haState.error)||!haState.configured;
    button(top,haManual.get(it)?'返回下拉选择':'手动填写 entity_id',()=>{haManual.set(it,!haManual.get(it));renderGroups();},'link-btn');
    picker.append(top);
    const controls=el('div',undefined,'ha-picker-grid');
    const searchLabel=el('label','搜索实体（中文名 / 类型 / entity_id）');
    const searchInput=el('input');searchInput.type='search';searchInput.placeholder='输入关键字过滤，如 书房、温度、light';searchInput.value=haSearch.get(it)||'';
    searchLabel.append(searchInput);
    const selLabel=el('label','选择 HA 实体');
    const sel=el('select');
    selLabel.append(sel);
    controls.append(searchLabel,selLabel);
    picker.append(controls);
    const descEl=el('div',undefined,'entity-desc');
    picker.append(descEl);
    populateEntitySelect(sel,it,searchInput.value);
    renderEntityDescription(descEl,it);
    searchInput.addEventListener('input',()=>{
     haSearch.set(it,searchInput.value);
     populateEntitySelect(sel,it,searchInput.value);
    });
    sel.addEventListener('change',()=>{
     it.EntityID=sel.value;
     const matched=haState.entities.find(e=>e.entityId===sel.value);
     if(matched){
      const prev=haAuto.get(it)||{};
      const nextID=slugifyEntityID(matched.entityId,it);
      const nextTitle=trimRunes(matched.friendlyName,24);
      const nextIcon=matched.suggestedIcon||'';
      if(!it.ID||it.ID===prev.id){it.ID=nextID;idInput.value=nextID;}
      if(!it.Title||it.Title===prev.title){it.Title=nextTitle;titleInput.value=nextTitle;}
      if(!it.Icon||it.Icon===prev.icon){it.Icon=nextIcon;iconInput.value=nextIcon;}
      haAuto.set(it,{id:nextID,title:nextTitle,icon:nextIcon});
     }
     renderEntityDescription(descEl,it);
     changed();
    });
    if(fallbackAllowed){
     const manualBox=el('div',undefined,'ha-manual');
     const manualInput=input(manualBox,it,'EntityID','降级手动输入 HA entity_id（如 light.study）');
     manualInput.addEventListener('input',()=>{populateEntitySelect(sel,it,searchInput.value);renderEntityDescription(descEl,it);});
     picker.append(manualBox);
    }
    row.append(picker);
   }
   card.append(row);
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
 for(const dev of d.devices){
  const isPhone=dev.role==='phone';
  const c=el('article',undefined,'device');
  c.append(el('h3',(dev.deviceName||'未命名设备')+(isPhone?' [手机 · 仅闪卡]':' [手表]')));
  c.append(el('p',dev.deviceId+' · '+(dev.revokedAt?'已撤销':'有效期至 '+new Date(dev.expiresAt*1000).toLocaleString())));
  if(!dev.revokedAt){
   if(!isPhone){
    const box=el('div',undefined,'choices');choices(box,Object.keys(dev.grants||{}));c.append(box);
    button(c,'保存此设备授权',()=>action(async()=>{if(!confirm('更新此设备的控制权限？'))return;await api('devices/'+dev.deviceId+'/grant',{items:selected(box)});message('设备授权已更新','success');await loadDevices();}));
   }
   button(c,'撤销设备',()=>action(async()=>{if(!confirm('撤销后设备必须重新配对，继续？'))return;await api('devices/'+dev.deviceId+'/revoke',{});message('设备已撤销','success');await loadDevices();}),'danger');
  }
  target.append(c);
 }
}
const flashCatLabel={parcel:'快递',train:'高铁',movie:'电影',hospital:'医院',note:'闪卡'};
const flashSrcLabel={phone_auto:'手机自动',phone_share:'手机分享',mail_163:'163邮箱'};
function renderMail163Status(st){
 const box=$('mail163-status');if(!box)return;
 if(!st||!st.enabled){box.textContent='未启用';return;}
 const t=st.lastSyncAt?new Date(st.lastSyncAt*1000).toLocaleString():'尚未同步';
 const res=st.running?'同步中':st.lastResult==='ok'?('成功（本次处理 '+st.syncedCount+' 条）'):st.lastResult==='partial'?('部分完成（'+st.syncedCount+' 条）'+(st.lastError==='card_limit_pending'?'，闪卡已满，释放空间后自动重试':st.lastError==='invalid_card_skipped'?'，已跳过格式异常的行程':'，邮件读取失败，已安排重试')):st.lastResult==='error'?('已处理 '+st.syncedCount+' 条，失败：'+(st.lastError||'未知错误')):'等待首次同步';
 box.textContent='最近同步：'+t+' · '+res;
}
async function loadFlashTab(){
 if($('mail163-status')){try{const ms=await api('mail163/status');renderMail163Status(ms.mail163);}catch{}}
 const target=$('flash-cards');if(!target)return;
 const d=await api('cards');target.replaceChildren();
 const list=d.flashCards||[];
 if(!list.length){target.append(el('p','当前没有活跃闪卡'));return;}
 for(const card of list){
  const box=el('article',undefined,'device');
  box.append(el('h3','['+(flashCatLabel[card.category]||'闪卡')+'] '+card.title+' · '+card.primaryCode));
  const meta=(card.detail?card.detail+' · ':'')+'来源：'+(flashSrcLabel[card.source]||card.source)+' · 过期：'+new Date(card.expiresAt*1000).toLocaleString();
  box.append(el('p',meta));
  button(box,'销毁此闪卡',()=>action(async()=>{if(!confirm('确定立即销毁该临时闪卡？'))return;if(!card.version)throw Error('请先升级网关并刷新');await api('cards/'+card.id+'/delete',{version:card.version});message('闪卡已销毁','success');await loadFlashTab();}),'danger');
  target.append(box);
 }
}
$('add-group').onclick=()=>{if(draft){draft.Groups.push({ID:'',Title:'新分组',Items:[newItem()]});changed();renderGroups();}};
$('ha-entities-refresh').onclick=()=>action(async()=>{await loadHAEntities(true);});
$('token').oninput=()=>{changed();invalidateHAEntities();};
$('disable-tls').oninput=changed;
if($('mail163-enabled'))$('mail163-enabled').onchange=()=>{if(draft){if(!draft.Mail163)draft.Mail163={};draft.Mail163.Enabled=$('mail163-enabled').checked;changed();}};
if($('mail163-password'))$('mail163-password').oninput=changed;
if($('mail163-sync'))$('mail163-sync').onclick=()=>action(async()=>{if(dirty)throw Error('请先保存 163 邮箱配置');let d;try{d=await api('mail163/sync',{});}catch(e){await loadFlashTab();throw e;}renderMail163Status(d.mail163);message('163 邮箱 12306 同步完成','success');await loadFlashTab();});
if($('cards-refresh'))$('cards-refresh').onclick=()=>action(loadFlashTab);
$('refresh').onclick=()=>action(async()=>{await load();message('状态已更新','success');});
$('discard').onclick=()=>action(async()=>{if(!dirty||confirm('放弃未保存修改？'))await load(true);});
$('restart').onclick=()=>action(async()=>{if(!confirm('重启网关？未保存的修改不会应用。'))return;await api('restart',{});await load();message('网关已重启','success');});
$('save').onclick=()=>action(async()=>{
 if(!draft)return;
 if(!confirm('保存配置并重启网关？手表连接会短暂中断。'))return;
 const saveDraft=clone(draft);
 if(!String(saveDraft.Server.Listen||'').startsWith(':')){saveDraft.Server.Listen=':'+portFromListen(saveDraft.Server.Listen);}
 saveDraft.Server.TrustedProxies=[];
 invalidateHAEntities();
 const payload={Config:saveDraft,Hash:draftHash,Token:$('token').value.trim(),DisableTLS:$('disable-tls').checked};
 const mp=$('mail163-password')?$('mail163-password').value.trim():'';
 if(mp)payload.Mail163Password=mp;
 await api('save',payload);
 await load(true);
 if(activeTab()==='items')loadHAEntities(false);
 if(activeTab()==='flash')loadFlashTab();
 message('已保存并应用配置','success');
});
$('ha-probe').onclick=()=>action(async()=>{await api('ha-probe',{});message('HA 连接及 Token 验证成功','success');});
$('devices-refresh').onclick=()=>action(loadDevices);
$('pair-create').onclick=()=>action(async()=>{if(dirty)throw Error('请先保存项目配置');const items=selected($('pair-items'));if(!items.length)throw Error('请选择至少一个项目');if(!confirm('生成新的手表配对码？旧配对码将失效。'))return;const d=await api('pair-codes',{role:'watch',items});$('pair-code').textContent='手表配对码：'+d.pairCode;clearTimeout(pairTimer);pairTimer=setTimeout(()=>{$('pair-code').textContent='配对码已过期';},current.config.Server.PairTTL*1000);});
if($('pair-phone-create'))$('pair-phone-create').onclick=()=>action(async()=>{if(!confirm('生成手机闪卡配对码（仅限闪卡权限）？旧配对码将失效。'))return;const d=await api('pair-codes',{role:'phone',items:[]});$('pair-code').textContent='手机闪卡配对码：'+d.pairCode;clearTimeout(pairTimer);pairTimer=setTimeout(()=>{$('pair-code').textContent='配对码已过期';},current.config.Server.PairTTL*1000);});
$('http-warn').hidden=location.protocol==='https:';
window.addEventListener('beforeunload',e=>{if(dirty){e.preventDefault();e.returnValue='';}});
action(()=>load(true));
