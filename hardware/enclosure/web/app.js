// 通用參數化 OpenSCAD 編輯器
// 自動解析 SCAD 頭部嘅 Customizer 標註 → slider/checkbox/dropdown
// slider → 真 OpenSCAD (wasm) 用 -D override → STL → Three.js 預覽 + 下載
//
// SCAD 標註慣例 (放喺第一個 module/function 之前)：
//   /* [組名] */                        ← 分組 (或 // ===== 組名 ===== / // ----- 組名 -----)
//   name = 10;   // 標籤 [min:max]        ← slider (2 段 = min,max)
//   name = 10;   // 標籤 [min:step:max]   ← slider (3 段 = min,step,max)
//   flag = true; // 標籤                  ← checkbox
//   part = "a";  // 標籤 [a, b, c]        ← dropdown (part → 頂部 segmented)
//   name = 10;   // 標籤                  ← slider (自動範圍)
import OpenSCAD from './vendor/openscad.js';

const SCAD_URL = document.body.dataset.scad || './model.scad';
const SCAD_NAME = SCAD_URL.split('/').pop();

// ---- SCAD 參數解析 ----------------------------------------------------------
function guessStep(min,max){ const r=max-min;
  return r<=2?0.05 : r<=10?0.1 : r<=40?0.5 : 1; }
function num(s){ return /^-?\d+(\.\d+)?$/.test(s.trim()); }
function opts(spec){ return spec.split(',').map(s=>{ const [v,l]=s.split(':').map(x=>x.trim());
  return { val:v.replace(/^"|"$/g,''), label:(l||v).replace(/^"|"$/g,'') }; }); }

function parseParams(scad){
  const cut = scad.search(/^\s*(module|function)\s/m);
  const head = (cut>=0 ? scad.slice(0,cut) : scad).split('\n');
  const groups = []; let cur = null; let pending = null;
  const push = it => { if(!cur){ cur={title:'參數', items:[]}; groups.push(cur); } cur.items.push(it); };
  for (const raw of head){
    const line = raw.trim();
    let m;
    if ((m = line.match(/^\/\*\s*\[([^\]]+)\]\s*\*\/$/)) ||          // /* [Group] */
        (m = line.match(/^\/\/\s*[-=]{3,}\s*(.+?)\s*[-=]{3,}\s*$/))){ // // ==== Group ====
      cur = { title:m[1].trim(), items:[] }; groups.push(cur); pending=null; continue;
    }
    if (line.startsWith('//')){ const t=line.slice(2).trim();
      if (t && !t.startsWith('[')) pending=t; continue; }             // full-line label
    m = line.match(/^([A-Za-z_]\w*)\s*=\s*([^;]+);\s*(?:\/\/\s*(.*))?$/);
    if (!m){ pending=null; continue; }
    const name=m[1], vr=m[2].trim(); let trail=(m[3]||'').trim();
    let val,type;
    if (num(vr)){ val=parseFloat(vr); type='num'; }
    else if (vr==='true'||vr==='false'){ val=(vr==='true'); type='bool'; }
    else if (/^"[^"]*"$/.test(vr)){ val=vr.slice(1,-1); type='str'; }
    else { pending=null; continue; }                                   // 表達式 = 唔係參數
    // trailing 拆 range + label
    let spec=null; const rm = trail.match(/\[([^\]]*)\]/);
    if (rm){ spec=rm[1].trim(); trail = trail.replace(rm[0],'').trim(); }
    const label = trail || pending || name;
    const it = { name, label, val, type };
    if (type==='bool'){ it.widget='check'; }
    else if (type==='str'){ if(!spec){ pending=null; continue; } it.widget='select'; it.options=opts(spec); }
    else if (spec && spec.includes(',')){ it.widget='select'; it.options=opts(spec); it.numeric=true; }
    else if (spec){ const p=spec.split(':').map(parseFloat);
      it.widget='range'; if(p.length===3){[it.min,it.step,it.max]=p;} else {[it.min,it.max]=p; it.step=guessStep(p[0],p[1]);} }
    else { it.widget='range'; it.min=val>=0?0:val*2; it.max=val<=0?Math.max(1,-val):val*3||10; it.step=guessStep(it.min,it.max); }
    push(it); pending=null;
  }
  return groups.filter(g=>g.items.length);
}

// ---- state ------------------------------------------------------------------
const $ = s => document.querySelector(s);
let scadSource=null, groups=[], P={}, partItem=null, part=null, lastSTL=null, busy=false, pending=false;

// ---- UI ---------------------------------------------------------------------
function buildUI(){
  $('#title').textContent = SCAD_NAME;
  const seg = $('#partseg');
  if (partItem){ part = partItem.val;
    for (const o of partItem.options){ const b=document.createElement('button'); b.textContent=o.label;
      b.className = o.val===part?'on':''; b.onclick=()=>{ part=o.val;
        seg.querySelectorAll('button').forEach(x=>x.classList.toggle('on',x.textContent===o.label)); render(); };
      seg.appendChild(b); }
  } else seg.style.display='none';
  const box = $('#controls');
  for (const g of groups){
    if (g.items.every(it=>it===partItem)) continue;              // 跳過抽走 part 後變空嘅組
    const gd = document.createElement('div'); gd.className='grp'; gd.innerHTML=`<h2>${g.title}</h2>`;
    for (const it of g.items){
      if (it===partItem) continue;
      const row=document.createElement('div');
      if (it.widget==='check'){ row.className='row chk';
        const c=document.createElement('input'); c.type='checkbox'; c.checked=it.val; c.id='c_'+it.name;
        c.onchange=()=>{ it.val=c.checked; render(); };
        const l=document.createElement('label'); l.textContent=it.label; l.htmlFor='c_'+it.name;
        row.append(c,l);
      } else if (it.widget==='select'){ row.className='row';
        row.innerHTML=`<label>${it.label}</label>`; const s=document.createElement('select'); s.className='sel';
        for (const o of it.options){ const op=document.createElement('option'); op.value=o.val; op.textContent=o.label; if(o.val==String(it.val))op.selected=true; s.appendChild(op); }
        s.onchange=()=>{ it.val = it.numeric?parseFloat(s.value):s.value; render(); };
        row.appendChild(s);
      } else { row.className='row';
        row.innerHTML=`<label>${it.label}</label><span class="val" id="v_${it.name}">${it.val}</span>`;
        const r=document.createElement('input'); r.type='range'; r.min=it.min; r.max=it.max; r.step=it.step; r.value=it.val; r.id='r_'+it.name;
        r.oninput=()=>{ it.val=+r.value; $('#v_'+it.name).textContent=(+r.value).toFixed(it.step<1?2:0).replace(/\.?0+$/,''); };
        r.onchange=render; row.appendChild(r);
      }
      gd.appendChild(row);
    }
    box.appendChild(gd);
  }
}

// ---- render -----------------------------------------------------------------
function buildArgs(){
  const a=['/m.scad','-o','/out.stl'];
  if (partItem) a.push('-D',`${partItem.name}="${part}"`);
  for (const g of groups) for (const it of g.items){
    if (it===partItem) continue;
    if (it.type==='bool') a.push('-D',`${it.name}=${it.val?'true':'false'}`);
    else if (it.type==='str') a.push('-D',`${it.name}="${it.val}"`);
    else a.push('-D',`${it.name}=${it.val}`);
  }
  return a;
}

async function render(){
  if (busy){ pending=true; return; }
  busy=true; pending=false; $('#spin').classList.add('on'); $('#err').style.display='none';
  const t0=performance.now(); let log='';
  try{
    const inst = await OpenSCAD({ noInitialRun:true, print:s=>log+=s+'\n', printErr:s=>log+=s+'\n' });
    inst.FS.writeFile('/m.scad', scadSource);
    try { inst.callMain(buildArgs()); } catch(e){ log+='\n'+e; }
    let stl; try { stl=inst.FS.readFile('/out.stl'); } catch(e){ stl=null; }
    if (!stl||!stl.length) throw new Error(log||'無輸出 (參數可能令幾何非法)');
    lastSTL=stl; showSTL(stl);
    $('#status').textContent = `✓ ${part||'render'} · ${(stl.length/1024).toFixed(0)} KB · ${(performance.now()-t0).toFixed(0)} ms`;
  }catch(e){ $('#err').style.display='block'; $('#err').textContent=String(e.message||e).slice(0,700);
    $('#status').textContent='✗ render 失敗'; }
  finally{ busy=false; $('#spin').classList.remove('on'); if(pending) render(); }
}

// ---- Three.js viewer --------------------------------------------------------
let renderer,scene,camera,ctrl,mesh;
function initViewer(){
  const cv=$('#cv');
  renderer=new THREE.WebGLRenderer({canvas:cv,antialias:true}); renderer.setPixelRatio(Math.min(devicePixelRatio,2));
  scene=new THREE.Scene(); scene.background=new THREE.Color(0x0d1113);
  camera=new THREE.PerspectiveCamera(45,1,0.5,6000); camera.up.set(0,0,1); camera.position.set(120,-160,120);
  ctrl=new THREE.OrbitControls(camera,cv); ctrl.enableDamping=true;
  scene.add(new THREE.HemisphereLight(0xffffff,0x223033,1.05));
  const d=new THREE.DirectionalLight(0xffffff,0.7); d.position.set(80,-120,160); scene.add(d);
  const grid=new THREE.GridHelper(300,30,0x2a3330,0x1a2220); grid.rotation.x=Math.PI/2; scene.add(grid);
  resize(); addEventListener('resize',resize);
  (function loop(){ requestAnimationFrame(loop); ctrl.update(); renderer.render(scene,camera); })();
}
function resize(){ const v=$('#view'),w=v.clientWidth,h=v.clientHeight;
  renderer.setSize(w,h,false); camera.aspect=w/h; camera.updateProjectionMatrix(); }
function showSTL(u8){
  const buf=u8.buffer.slice(u8.byteOffset,u8.byteOffset+u8.byteLength);
  const geo=new THREE.STLLoader().parse(buf); geo.computeVertexNormals();  // 唔 recenter：用 SCAD 座標令 handle 對位
  geo.computeBoundingBox();
  if (mesh){ scene.remove(mesh); mesh.geometry.dispose(); mesh.material.dispose(); }
  mesh=new THREE.Mesh(geo,new THREE.MeshStandardMaterial({color:0x9fb4ad,metalness:0.1,roughness:0.75}));
  scene.add(mesh);
  const ctr=new THREE.Vector3(); geo.boundingBox.getCenter(ctr);
  if (!showSTL._f){ showSTL._f=true; const s=geo.boundingBox.getSize(new THREE.Vector3()).length();
    ctrl.target.copy(ctr); camera.position.set(ctr.x+s*0.55, ctr.y-s*0.75, ctr.z+s*0.55); }
  updateHandles();
}

// ---- 拖拽 handle：撳住 model 個面拉住改參數 --------------------------------
// STL 冇語意，所以喺已知面放 grip，各自綁一個參數 + 拖拽軸。放手先 render。
let hGroup, dragging=null, hlabel=null;
const V=(x,y,z)=>new THREE.Vector3(x,y,z);
function pv(n){ return P[n]?+P[n].val:0; }
function haveAll(...ns){ return ns.every(n=>n in P); }

function derive(){
  const g={};
  g.ox_r=pv('pcb_w')/2+pv('mg_r'); g.ox_l=pv('pcb_w')/2+pv('mg_l');
  g.oy_t=pv('pcb_h')/2+pv('mg_t'); g.oy_b=pv('pcb_h')/2+pv('mg_b');
  g.z_glass=pv('recess'); g.z_pcb_back=pv('recess')+pv('module_h')+pv('pcb_t');
  g.z_walltop=g.z_pcb_back+pv('back_cav'); g.total_h=g.z_walltop+pv('back_t');
  g.midZ=(g.z_pcb_back+g.total_h)/2;
  return g;
}
// 每個面一個 handle：pos(SCAD座標)/axis(外向拖拽方向,單位)/param/scale(每mm→參數)/顏色/標籤
// 每邊獨立參數 → 可各自拖，非對稱。
function handleDefs(){
  const g=derive(), F=g.z_glass, d=[];
  const outer=haveAll('pcb_w','pcb_h','mg_r','mg_l','mg_t','mg_b','wall','recess','module_h','pcb_t','back_t');
  if (haveAll('back_cav') && outer)
    d.push({param:'back_cav', pos:V(0,0,g.total_h), axis:V(0,0,1), scale:1, color:0x18AD8E, label:'後腔深/總厚'});
  if (part==='back') return d;
  // 窗四邊 (各自)
  if (haveAll('win_xr')) d.push({param:'win_xr', pos:V(pv('win_xr'),0,F), axis:V(1,0,0), scale:1, color:0x4a9eff, label:'窗右邊'});
  if (haveAll('win_xl')) d.push({param:'win_xl', pos:V(-pv('win_xl'),0,F), axis:V(-1,0,0), scale:1, color:0x4a9eff, label:'窗左邊'});
  if (haveAll('win_yt')) d.push({param:'win_yt', pos:V(0,pv('win_yt'),F), axis:V(0,1,0), scale:1, color:0x4a9eff, label:'窗上邊'});
  if (haveAll('win_yb')) d.push({param:'win_yb', pos:V(0,-pv('win_yb'),F), axis:V(0,-1,0), scale:1, color:0x4a9eff, label:'窗下邊'});
  // 外壁四邊 (各自)
  if (outer){
    d.push({param:'mg_r', pos:V(g.ox_r, -g.oy_b*0.4, g.midZ), axis:V(1,0,0), scale:1, color:0xf5a623, label:'右壁'});
    d.push({param:'mg_l', pos:V(-g.ox_l, g.oy_t*0.4, g.midZ), axis:V(-1,0,0), scale:1, color:0xf5a623, label:'左壁'});
    d.push({param:'mg_t', pos:V(g.ox_r*0.4, g.oy_t, g.midZ), axis:V(0,1,0), scale:1, color:0xf5a623, label:'上壁'});
    d.push({param:'mg_b', pos:V(-g.ox_l*0.4, -g.oy_b, g.midZ), axis:V(0,-1,0), scale:1, color:0xf5a623, label:'下壁'});
  }
  return d;
}
function updateHandles(){
  if (!hGroup){ hGroup=new THREE.Group(); scene.add(hGroup); }
  while (hGroup.children.length) hGroup.remove(hGroup.children[0]);
  for (const def of handleDefs()){
    const geo=new THREE.SphereGeometry(2.6,20,16);
    const mat=new THREE.MeshBasicMaterial({color:def.color, depthTest:false, transparent:true, opacity:0.95});
    const m=new THREE.Mesh(geo,mat); m.position.copy(def.pos); m.renderOrder=999; m.userData=def;
    hGroup.add(m);
  }
}
// 拖拽軸上最近點：line(P0+s*A) 對 THREE.Ray(origin+t*direction)，回傳 s
function axisS(P0, A, ray){
  const w0=new THREE.Vector3().subVectors(P0, ray.origin);
  const b=A.dot(ray.direction), d=A.dot(w0), e=ray.direction.dot(w0), den=1-b*b;
  return Math.abs(den)<1e-6 ? 0 : (b*e - d)/den;
}
function pointerRay(ev){
  const r=$('#cv').getBoundingClientRect();
  const ndc=new THREE.Vector2(((ev.clientX-r.left)/r.width)*2-1, -((ev.clientY-r.top)/r.height)*2+1);
  const rc=new THREE.Raycaster(); rc.setFromCamera(ndc, camera); rc.params.Line={}; return rc;
}
function initHandleDrag(){
  const cv=$('#cv');
  hlabel=document.createElement('div'); hlabel.id='hlabel';
  Object.assign(hlabel.style,{position:'absolute',pointerEvents:'none',display:'none',zIndex:6,
    background:'#04110d',color:'#13c79f',font:'600 12px -apple-system',padding:'3px 8px',borderRadius:'6px'});
  $('#view').appendChild(hlabel);
  cv.addEventListener('pointerdown', ev=>{
    if (!hGroup) return;
    const rc=pointerRay(ev); const hit=rc.intersectObjects(hGroup.children,false)[0];
    if (!hit) return;
    ev.stopImmediatePropagation();                     // 阻 OrbitControls
    const def=hit.object.userData;
    dragging={ def, start:pv(def.param), s0:axisS(def.pos.clone(), def.axis, rc.ray), item:P[def.param] };
    ctrl.enabled=false; try{ cv.setPointerCapture(ev.pointerId); }catch(e){}
  }, true);                                            // capture 相
  addEventListener('pointermove', ev=>{
    if (!dragging) return;
    const rc=pointerRay(ev);
    const s=axisS(dragging.def.pos.clone(), dragging.def.axis, rc.ray);
    const it=dragging.item;
    let v=dragging.start + (s-dragging.s0)*dragging.def.scale;
    if (it.min!=null) v=Math.max(it.min, Math.min(it.max, v));
    v=Math.round(v/(it.step||0.1))*(it.step||0.1); v=+v.toFixed(3);
    it.val=v;
    const r=$('#r_'+it.name), vl=$('#v_'+it.name);
    if (r) r.value=v; if (vl) vl.textContent=(+v).toFixed(it.step<1?2:0).replace(/\.?0+$/,'');
    updateHandles();                                   // handle 即時郁 (STL 放手先更新)
    hlabel.style.display='block'; hlabel.style.left=(ev.clientX-$('#view').getBoundingClientRect().left+12)+'px';
    hlabel.style.top=(ev.clientY-$('#view').getBoundingClientRect().top+12)+'px';
    hlabel.textContent=`${dragging.def.label} ${v}`;
  });
  addEventListener('pointerup', ()=>{
    if (!dragging) return; dragging=null; ctrl.enabled=true; hlabel.style.display='none'; render();
  });
}

// ---- buttons ----------------------------------------------------------------
function wireButtons(){
  $('#render').onclick=render;
  $('#reset').onclick=()=>{ groups=parseParams(scadSource); collect(); rebuild(); render(); };
  $('#dl').onclick=()=>{ if(!lastSTL)return; const b=new Blob([lastSTL],{type:'model/stl'});
    const a=document.createElement('a'); a.href=URL.createObjectURL(b);
    a.download=SCAD_NAME.replace(/\.scad$/,'')+'_'+(part||'model')+'.stl'; a.click(); URL.revokeObjectURL(a.href); };
  $('#copy').onclick=()=>{ const out=[]; for(const g of groups){ for(const it of g.items){
      out.push(`${it.name} = ${it.type==='str'?`"${it.val}"`:it.type==='bool'?(it.val?'true':'false'):it.val};`); } }
    navigator.clipboard.writeText(out.join('\n')).then(()=>$('#status').textContent='✓ 參數已複製'); };
}
function collect(){ P={}; partItem=null;
  for (const g of groups) for (const it of g.items){ P[it.name]=it; if(it.name==='part'&&it.widget==='select') partItem=it; } }
function rebuild(){ $('#partseg').innerHTML=''; $('#partseg').style.display=''; $('#controls').innerHTML=''; buildUI(); }

// ---- boot -------------------------------------------------------------------
// debug / 自動化 hook (無害)
window.enclosureEditor = { camera:()=>camera, handles:()=>hGroup, params:()=>P, render, derive:()=>derive() };

(async function(){
  initViewer(); initHandleDrag(); wireButtons();
  try{ scadSource=await (await fetch(SCAD_URL,{cache:'no-store'})).text(); }
  catch(e){ $('#status').textContent='✗ 攞唔到 SCAD (要由 serve.sh 開)'; return; }
  groups=parseParams(scadSource); collect(); buildUI();
  $('#status').textContent='引擎預熱…'; render();
})();
