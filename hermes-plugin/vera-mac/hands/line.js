// «Линия» — облик Веры в роликах: одна живая розовая линия на тёмном (выбран владельцем 2026-12-04). Страница рисует кадр
// по номеру — frame(i) → jpeg; кадры снимает `Vera --frames`, время и сцены (TIME) даёт anim.py. Картинка — функция
// только времени: один и тот же кадр всегда одинаков. Сети и чужих картинок нет — всё нарисовано здесь.
//   сцены (TIME.scenes, S — начало, O — уход): wave — голосовая волна; devices — сервер, телефон и ноутбук на одной линии,
//   значки дел; draw — линия рисует контуры (SVG-пути в поле 100×100); word — крупное слово; logo — «Vera» и подпись;
//   chat — разговор пузырями; split — линия делится на агентов или сливается; world — точки данных связываются в карту;
//   face — линия проявляет лицо Веры (reveal — какая доля).
// Облик (TIME.look): line — тёмная туманность, как в первом ролике; cyber — до слова-события первой сцены как line, потом
// щелчок глитчем в чёрный экран с HUD, глитч только по углам, моно-субтитры, линия голоса внизу (выбран владельцем 07.12).
const W=1080,H=1920,cv=document.createElement('canvas');cv.width=W;cv.height=H;const g=cv.getContext('2d');
const {st,T,e:EN,lines,words:WT,scenes:SC}=TIME,LUX=TIME.lux||1,CY=TIME.look==='cyber',F='ui-rounded,-apple-system,system-ui,sans-serif';
const cl=x=>Math.max(0,Math.min(1,x)),E=x=>{x=cl(x);return x<.5?4*x*x*x:1-Math.pow(-2*x+2,3)/2},B=x=>{x=cl(x);const c=1.6;return 1+(c+1)*Math.pow(x-1,3)+c*Math.pow(x-1,2)},L=(a,b,k)=>a+(b-a)*k,r=(t,a,d)=>cl((t-a)/d),PI=Math.PI;
const hex=h=>[1,3,5].map(i=>parseInt(h.slice(i,i+2),16)),mix=(a,b,k)=>{a=hex(a);b=hex(b);return'#'+a.map((v,i)=>Math.round(L(v,b[i],k)).toString(16).padStart(2,'0')).join('')};
function rr(x,y,w,h,q){g.beginPath();g.roundRect(x,y,w,h,q)}
function dot(x,y,q,c){g.fillStyle=c;g.beginPath();g.arc(x,y,Math.max(0,q),0,7);g.fill()}
function text(s,x,y,size,o={}){g.font=`${o.w||800} ${size}px ${o.f||F}`;g.textAlign=o.a||'center';g.textBaseline='middle';g.fillStyle=o.c||'#17131a';g.fillText(s,x,y)}
const LYD=CY?1620:1150,TR=Math.max(.15,(TIME.st[0]?TIME.st[0][0]:1)-.95),TF0=()=>{const s=SC[0];return s&&s.cue!=null?cue(s,TR+.8):TR+.8};let TF=null;
const LY=t=>CY?L(860,LYD,E(r(t,TR,1.3))):860,AMP=t=>CY?L(1,.32,E(r(t,TR,1.3))):1,isCy=t=>CY&&t>=(TF??(TF=TF0()));
const cue=(s,d)=>s.cue!=null&&WT[s.i0]&&WT[s.i0][s.cue]?WT[s.i0][s.cue][0]:d;
const voice=t=>EN[Math.max(0,Math.min(EN.length-1,Math.round(t*30)))]||0;
async function frame(i){g.setTransform(1,0,0,1,0,0);g.globalAlpha=1;paint(i/30);return cv.toDataURL('image/jpeg',.95).split(',')[1]}
const CAPF=t=>!isCy(t)?F:'"SF Mono",Menlo,monospace',CAPW=t=>!isCy(t)?800:700,SUBX=480,SUBY=1290,TAGY=1185,GOLD='#ffc94a',PINK='#ff2a8d',PAPER='#f5f0e6',N=900,LW=15;
// то, что сейчас рисует сцена devices: моменты её частей (use)
let w1,w2,sv,fi,n0,items=[];const task=i=>i<items.length?st[n0+1+i][0]-.15:st[n0+items.length][1]+.3;
const box=(x,y,w,h,q,s)=>`H${x+w-q}Q${x+w} ${y} ${x+w} ${y+q}V${y+h-q}Q${x+w} ${y+h} ${x+w-q} ${y+h}H${x+q}Q${x} ${y+h} ${x} ${y+h-q}V${y+q}Q${x} ${y} ${x+q} ${y}H${s}`;
const p1='M-400 640H420V354Q420 330 444 330H636Q660 330 660 354V433H420V537H660V433V640H420',
 p2='M600 640V684Q600 708 624 708H881Q905 708 905 732V760'+box(800,760,210,455,34,905),
 p3='M480 640V684Q480 708 456 708H424Q400 708 400 732V800H114Q90 800 90 824V1190H52H748H710V824Q710 800 686 800H400';
const mk=d=>{const p=document.createElementNS('http://www.w3.org/2000/svg','path');p.setAttribute('d',d);return p},len=d=>mk(d).getTotalLength(),pts=(d,n=N)=>{const p=mk(d),l=p.getTotalLength();return Array.from({length:n},(_,i)=>{const q=p.getPointAtLength(l*i/(n-1));return[q.x,q.y]})};
const NET=[p1,p2,p3].map(d=>pts(d,Math.round(len(d)/2.7)));
const VP=pts('M430 640L540 900L650 640'),ERA=['M690 822H816C816 772 790 742 752 742C712 742 688 776 688 822C688 872 716 902 756 902C785 902 805 890 820 868','M862 745V900','M862 822C862 772 885 742 925 746','M1070 822C1070 776 1046 742 1010 742C974 742 948 776 948 822C948 868 974 902 1010 902C1046 902 1070 868 1070 822','M1070 745V900'].map(d=>pts(d,120));
let GL=26,CORE=[];
const flush=()=>{g.save();g.lineCap=g.lineJoin='round';g.strokeStyle='rgba(255,220,238,.62)';for(const[P,w,a]of CORE){g.globalAlpha=a;g.lineWidth=w;g.stroke(P)}g.restore();CORE=[]};
function stroke(P,a,b,w,c=PINK){const n=P.length-1,i=Math.ceil(a*n),j=Math.floor(b*n);if(j-i<1)return;g.save();g.lineWidth=w;g.strokeStyle=c;g.lineCap=g.lineJoin='round';const D=new Path2D();for(let k=i;k<=j;k++)k>i?D.lineTo(...P[k]):D.moveTo(...P[k]);
 if(c===PINK){g.shadowColor='rgba(255,42,141,.95)';g.shadowBlur=GL;g.stroke(D);g.shadowBlur=GL*2.6;g.stroke(D);CORE.push([D,w*.28,g.globalAlpha])}else{if(c==='#fff'){g.shadowColor='rgba(255,170,215,.9)';g.shadowBlur=16}g.stroke(D)}g.restore()}
const rnd=(i,k=1)=>{const q=Math.sin(i*91.7*k+k*13.1)*43758.5;return q-Math.floor(q)};
function halo(x,y,R,c,a){if(a<=.004)return;const q=g.createRadialGradient(x,y,0,x,y,R);q.addColorStop(0,`rgba(${c},${a})`);q.addColorStop(.35,`rgba(${c},${a*.45})`);q.addColorStop(.7,`rgba(${c},${a*.1})`);q.addColorStop(1,`rgba(${c},0)`);g.fillStyle=q;g.fillRect(x-R,y-R,2*R,2*R)}
const NOISE=(()=>{const c=document.createElement('canvas');c.width=c.height=256;const x=c.getContext('2d'),d=x.createImageData(256,256);let s=7;for(let i=0;i<65536;i++){s=(s*16807)%2147483647;const v=s%256;d.data.set([v,v,v,255],i*4)}x.putImageData(d,0,0);return c})();
// круг света и искры
function burst(x,y,k,c,R=150,n=12,seed=1){if(k<=0||k>=1||isCy(NOWT))return;const e=1-Math.pow(1-k,3);g.save();g.globalCompositeOperation='lighter';g.globalAlpha*=1-k;g.strokeStyle=`rgb(${c})`;g.lineWidth=6*(1-k)+1;g.beginPath();g.arc(x,y,R*.85*e,0,7);g.stroke();for(let i=0;i<n;i++){const a=i/n*2*PI+rnd(i,seed),q=R*e*(.75+.6*rnd(i,seed+3));dot(x+q*Math.cos(a),y+q*Math.sin(a),(2.5+4*rnd(i,seed+5))*(1-k),`rgb(${c})`)}g.restore()}
const wave=(t,v,TE)=>Array.from({length:N},(_,i)=>{const x=-40+1160*i/(N-1),q=Math.pow(Math.sin(PI*cl((x-30)/1020)),1.6);return[x,LY(t)+AMP(t)*q*(12*cl(t/.5)*cl((TE-.05-t)/.4)*Math.sin(x*.009-t*2.4)+v*(190*Math.sin(x*.021-t*11)+110*Math.sin(x*.047+t*17)+50*Math.sin(x*.083-t*23)))]});
const A=(a,f)=>{if(a<=.01)return;g.save();g.globalAlpha*=Math.min(1,a);f();g.restore()};
// значки приложений, поле 100×100
const tile=c=>{g.fillStyle=c;rr(-50,-50,100,100,23);g.fill()},poly=(c,...p)=>{g.fillStyle=c;g.beginPath();p.forEach((q,i)=>i?g.lineTo(...q):g.moveTo(...q));g.closePath();g.fill()};
const grad=(a,b)=>{const q=g.createLinearGradient(0,-50,0,50);q.addColorStop(0,a);q.addColorStop(1,b);return q};
const badge=k=>{if(k<=0)return;g.save();g.translate(42,-42);g.scale(k,k);dot(0,0,17,'#22b573');g.strokeStyle='#fff';g.lineWidth=4.5;g.lineCap=g.lineJoin='round';g.beginPath();g.moveTo(-7,0);g.lineTo(-2,6);g.lineTo(8,-6);g.stroke();g.restore()};
const ICON=[
u=>{tile(grad('#ff5aa8','#f0187c'));const b=-5*Math.abs(Math.sin(u*7))*cl(2-u);g.strokeStyle=g.fillStyle='#fff';g.lineWidth=6;g.lineJoin='round';g.beginPath();g.moveTo(-13,20+b);g.lineTo(-13,-20+b);g.lineTo(21,-27+b);g.lineTo(21,13+b);g.stroke();for(const[x,y]of[[-21,20],[13,13]]){g.beginPath();g.ellipse(x,y+b,11,8.5,-.3,0,7);g.fill()}g.lineWidth=9;g.beginPath();g.moveTo(-13,-17+b);g.lineTo(21,-24+b);g.stroke()},
u=>{tile('#fff');poly('#4285f4',[-33,-8],[-19,2],[-19,25],[-29,25],[-33,21]);poly('#34a853',[33,-8],[19,2],[19,25],[29,25],[33,21]);poly('#c5221f',[-33,-8],[-33,-17],[-27,-24],[-19,-19],[-19,3]);poly('#fbbc04',[33,-8],[33,-17],[27,-24],[19,-19],[19,3]);poly('#ea4335',[-19,-19],[0,-5],[19,-19],[19,3],[0,17],[-19,3]);},
u=>{tile('#e4002b');text('hh',0,-1,58,{c:'#fff',w:800});},
u=>{tile(grad('#37b5f0','#1d93d2'));g.save();const x=9*Math.sin(PI*2*r(u,.25,.9));g.translate(x,-x*.45);poly('#fff',[-32,0],[31,-25],[21,27],[2,13],[-7,22],[-11,7]);poly('#b9dff3',[-11,7],[22,-16],[-4,10],[-7,22]);g.restore()},
u=>{tile(grad('#ffc94a','#ff9f1c'));g.save();g.translate(0,-26);g.rotate(.38*Math.sin(u*17)*Math.exp(-u*1.3));g.fillStyle='#fff';g.beginPath();g.moveTo(-27,42);g.bezierCurveTo(-17,32,-20,0,0,0);g.bezierCurveTo(20,0,17,32,27,42);g.closePath();g.fill();dot(0,-1,5,'#fff');dot(0,49,6.5,'#fff');g.restore()},
u=>{tile('#dff0d8');g.save();rr(-50,-50,100,100,23);g.clip();g.strokeStyle='#fff';g.lineWidth=11;g.beginPath();g.moveTo(-60,-12);g.lineTo(60,-36);g.moveTo(-22,-60);g.lineTo(4,60);g.stroke();poly('#a8d8f5',[16,60],[60,8],[60,60]);const P=[[-32,34],[-12,26],[-16,2],[12,-4],[20,-14]],n=4*E(r(u,.2,.9));g.strokeStyle='#2f7bff';g.lineWidth=8;g.lineCap=g.lineJoin='round';g.beginPath();g.moveTo(...P[0]);for(let i=0;i<n;i++){const f=Math.min(1,n-i);g.lineTo(L(P[i][0],P[i+1][0],f),L(P[i][1],P[i+1][1],f))}g.stroke();g.restore();
 g.fillStyle=PINK;g.beginPath();g.moveTo(20,-12);g.bezierCurveTo(14,-21,7,-25,7,-32);g.arc(20,-32,13,PI,0);g.bezierCurveTo(33,-25,26,-21,20,-12);g.fill();dot(20,-32,5,'#fff');const h=B(r(u,1.35,.35));if(h>0){g.save();g.translate(-24,-22);g.scale(h,h);g.fillStyle='#ff3b5c';g.beginPath();g.moveTo(0,13);g.bezierCurveTo(-24,-4,-11,-19,0,-7);g.bezierCurveTo(11,-19,24,-4,0,13);g.fill();g.restore()}},
u=>{tile(grad('#9a6bff','#6a35e8'));const o=-.42*Math.abs(Math.sin(Math.min(u,1.35)*PI/.45))*cl(3-u);g.fillStyle='#fff';rr(-30,-8,60,38,7);g.fill();g.save();g.translate(-30,-11);g.rotate(o);rr(0,-13,60,13,4);g.fill();g.clip();g.fillStyle='#6a35e8';for(let i=0;i<4;i++)poly('#6a35e8',[6+i*16,0],[13+i*16,0],[19+i*16,-13],[12+i*16,-13]);g.restore();poly('#6a35e8',[-7,0],[-7,22],[12,11])}];
const IC=['255,61,154','190,215,255','255,41,69','55,181,240','255,181,46','95,208,138','154,107,255'];
// то, что вылетает из значка, пока Вера занята
const GLY=[i=>text(i%2?'♪':'♫',0,0,52,{c:'#ff8cc4'}),()=>{g.lineWidth=4;g.lineJoin='round';rr(-20,-14,40,28,5);g.fillStyle='#fff';g.fill();g.strokeStyle='#ea4335';g.beginPath();g.moveTo(-18,-11);g.lineTo(0,4);g.lineTo(18,-11);g.stroke()},()=>{g.fillStyle='#ff5a70';rr(-19,-10,38,26,5);g.fill();g.strokeStyle='#ff5a70';g.lineWidth=4;rr(-8,-18,16,12,4);g.stroke();g.fillStyle='#fff';g.fillRect(-19,0,38,3)},()=>{g.scale(.75,.75);poly('#8fdcff',[-32,0],[31,-25],[21,27],[2,13],[-7,22],[-11,7])},()=>{g.strokeStyle='#ffd37a';g.lineWidth=5;g.lineCap='round';for(const q of[11,22]){g.beginPath();g.arc(0,8,q,PI*1.2,PI*1.8);g.stroke()}},i=>{g.fillStyle=i%2?'#ff5a7a':'#ff2a8d';g.scale(1.1,1.1);g.beginPath();g.moveTo(0,15);g.bezierCurveTo(-27,-5,-12,-21,0,-8);g.bezierCurveTo(12,-21,27,-5,0,15);g.fill()},i=>{if(i%2)poly('#c8adff',[-12,-15],[-12,15],[15,0]);else poly('#ffe08a',...Array.from({length:10},(_,k)=>{const R=k%2?7:17,a=k*PI/5-PI/2;return[R*Math.cos(a),R*Math.sin(a)]}))}];
// значок дела: имя из списка или эмодзи
const NAMES=['music','mail','hh','telegram','bell','map','video'];
const EXTRA={notion:u=>{tile('#ffffff');g.strokeStyle='#111';g.lineWidth=5;g.strokeRect(-26,-30,52,60);text('N',0,3,50,{c:'#111',w:800,f:'Georgia,serif'})},
 calendar:u=>{tile('#ffffff');g.fillStyle='#ea4335';g.fillRect(-50,-50,100,30);text(String(7),0,14,52,{c:'#333',w:700})},
 drive:u=>{tile('#ffffff');poly('#0f9d58',[-30,18],[-12,-14],[0,8],[-14,32]);poly('#fbbc04',[-12,-14],[12,-14],[30,18],[6,18]);poly('#4285f4',[-14,32],[0,8],[36,8],[22,32])}};
const item=s=>{if(EXTRA[s])return{draw:EXTRA[s],rgb:'255,255,255',fly:()=>{}};const i=NAMES.indexOf(s);return i>=0?{draw:ICON[i],rgb:IC[i],fly:GLY[i]}:{draw:u=>{tile(grad('#6a5a9c','#3d3366'));text(s,0,4-4*Math.abs(Math.sin(u*6))*cl(1.6-u),60)},rgb:'255,110,180',fly:()=>text(s,0,0,46)}};
const use=s=>{sv=s.S;fi=s.O;[w1,w2]=s.at;n0=s.i0;items=s.icons.map(item)};
const DEV=[{z:1.28,cell:i=>{const n=items.length,a=Math.min(4,n),b=n-a;return i<4?[400+(i-(a-1)/2)*150,n>4?906:996]:[400+(i-4-(b-1)/2)*150,1086]}},
 {z:.8,cell:i=>{const n=items.length,R=Math.ceil(n/2);return[n%2&&i===n-1?905:905+(i%2?46:-46),987+(Math.floor(i/2)-(R-1)/2)*104]}}];
function icons(t){DEV.forEach((d,n)=>{for(let i=0;i<items.length;i++){const a=task(i);if(t<a)continue;const k=E(r(t,task(i+1)-.12,.3)),out=Math.pow(r(t,fi-.12+i*.025,.5),2.2);if(out>=1)continue;let[x,y]=d.cell(i);y+=2.5*Math.sin(t*2.1+i*1.1)*k;x=L(x,540,out);y=L(y,860,out)-170*Math.sin(PI*out)*(1-out);const z=d.z*B(r(t,a,.36))*L(1.1,1,k)*(1-.9*out),q=t-st[n0+1+i][1]-.1;
 g.save();g.globalCompositeOperation='lighter';halo(x,y,150*d.z,items[i].rgb,(.6*(1-k)+.16+.5*out)*r(t,a,.2));g.restore();
 A(1,()=>{g.translate(x,y);g.scale(z,z);g.rotate(out*2.2);items[i].draw(t-a);
  // блик по значку
  const gl=r(t,a+.3,.55);if(gl>0&&gl<1){g.save();rr(-50,-50,100,100,23);g.clip();const X=-110+220*gl,f=g.createLinearGradient(X-26,-20,X+26,20);f.addColorStop(0,'rgba(255,255,255,0)');f.addColorStop(.5,'rgba(255,255,255,.6)');f.addColorStop(1,'rgba(255,255,255,0)');g.fillStyle=f;g.fillRect(-50,-50,100,100);g.restore()}
  if(q>0){g.translate(-2,2);badge(B(r(q,0,.35)))}});
 burst(x,y,r(t,a+.04,.6),items[i].rgb,125*d.z,14,i+1);burst(x+40*z,y-40*z,r(q,0,.55),'80,240,150',62*d.z,9,i+20)}})}
function fly(t){for(let i=0;i<items.length;i++){const a=task(i);DEV.forEach((d,n)=>{const[x,y]=d.cell(i);for(let j=0;j<(n?3:6);j++){const k=r(t,a+.22+j*.17,1.05);if(k<=0||k>=1)continue;A(Math.sin(PI*Math.pow(k,.6))*.95,()=>{g.shadowColor=`rgb(${items[i].rgb})`;g.shadowBlur=18;g.translate(x+(rnd(j,i+2)-.5)*150*d.z*k+14*Math.sin(t*5+j),y-30*d.z-(230+60*rnd(j,i+4))*d.z*(1-Math.pow(1-k,1.7)));g.rotate((rnd(j,i+7)-.5)*.9+.2*Math.sin(t*4+j));const z=d.z*(.55+.45*rnd(j,i+9));g.scale(z,z);items[i].fly(j)})}})}}
function cam(t){const k=E(r(t,Math.min(w1,w2)-.55,.85));const p=E(r(t,task(0)-.3,Math.max(.2,(fi-task(0))*1.1)));return{z:L(1.9,1,k)+.028*p,y:L(500,800,k),k}}
const view=(t,f)=>{const c=cam(t);g.save();g.translate(540,800);g.scale(c.z,c.z);g.translate(-540,-c.y);f();g.restore()};
// экраны: нарисованы, а не сняты — чужих данных в ролике нет
const mini=(x,y,w,t)=>{g.strokeStyle=PINK;g.lineWidth=4;g.lineCap='round';g.beginPath();for(let i=0;i<=40;i++){const k=i/40;g.lineTo(x+w*k,y+w*.1*Math.sin(PI*k)*Math.sin(k*19-t*7)*(.35+voice(t)))}g.stroke()};
const card=(x,y,w,h,c='rgba(255,255,255,.09)')=>{g.fillStyle=c;rr(x,y,w,h,12);g.fill()};
function phoneUI(t){g.fillStyle='#171026';rr(803,763,204,449,32);g.fill();g.fillStyle='#000';rr(875,775,60,16,8);g.fill();text('Вера',905,832,30,{c:PAPER});mini(835,900,140,t);for(let i=0;i<4;i++){card(821,958+i*58,168,46);dot(843,981+i*58,9,i%2?GOLD:PINK);card(862,976+i*58,[96,74,104,60][i],9,'rgba(255,255,255,.25)')}}
function macUI(t){g.fillStyle='#171026';rr(94,804,612,384,20);g.fill();card(114,826,130,340);for(let i=0;i<5;i++)card(130,846+i*34,[84,60,92,70,54][i],10,i?'rgba(255,255,255,.2)':PINK);card(262,826,424,150);mini(292,901,364,t);for(let i=0;i<3;i++){card(262+i*144,994,136,172);dot(290+i*144,1024,10,[PINK,GOLD,'#7fb8ff'][i]);card(280+i*144,1056,92,9,'rgba(255,255,255,.25)');card(280+i*144,1078,62,9,'rgba(255,255,255,.18)')}}
function dark(t){const c=cam(t),S1=r(t,sv+.75,.3),v=voice(t);g.save();g.translate(540,800);g.scale(c.z,c.z);g.translate(-540,-c.y);
 g.save();g.globalCompositeOperation='lighter';halo(540,485,330,'255,42,141',(.20+.06*Math.sin(t*2.6)+.22*v)*r(t,sv+.5,.5));halo(400,996,430,'120,80,255',.22*r(t,w2+.45,.5));halo(905,987,320,'255,42,141',.2*r(t,w1+.55,.5));
 for(let i=0;i<3;i++){const k=r(t,sv+.95+i*.16,1);if(k>0&&k<1){g.strokeStyle=`rgba(255,90,170,${.5*(1-k)})`;g.lineWidth=4*(1-k)+.5;const m=150*k;rr(420-m,330-m,240+2*m,310+2*m,24+m*.7);g.stroke()}}g.restore();
 // солнце и луна ходят вокруг сервера: «всегда»
 A(S1*(1-c.k),()=>{const R=238,a=-2.5+(t-sv-.7)*1.35;g.setLineDash([1,9]);g.lineCap='round';g.lineWidth=2.5;g.strokeStyle='rgba(245,240,230,.4)';g.beginPath();g.arc(540,485,R,0,7);g.stroke();g.setLineDash([]);let x=540+R*Math.cos(a),y=485+R*Math.sin(a);halo(x,y,75,'255,190,70',.75);dot(x,y,13,GOLD);g.strokeStyle=GOLD;g.lineWidth=3;for(let i=0;i<8;i++){const q=i*PI/4+t*.8;g.beginPath();g.moveTo(x+18*Math.cos(q),y+18*Math.sin(q));g.lineTo(x+23*Math.cos(q),y+23*Math.sin(q));g.stroke()}x=540-R*Math.cos(a);y=485-R*Math.sin(a);halo(x,y,70,'140,170,255',.55);g.fillStyle='#dfe6ff';g.beginPath();g.arc(x,y,17,.35,PI*1.5-.1);g.quadraticCurveTo(x-4,y+6,x+16,y+6);g.fill()});
 // огни и решётки загораются полка за полкой
 for(let i=0;i<3;i++)A(r(t,sv+.62+i*.16,.15),()=>{const y=382+i*103;for(let j=0;j<3;j++)dot(450+j*22,y,5.5,Math.sin(t*(5+j*1.7)+i*2.3+j*2)>-.1?(j?PAPER:PINK):'rgba(245,240,230,.2)');for(let j=0;j<6;j++){const h=10+16*Math.abs(Math.sin(t*4+j*.8+i*1.9));g.fillStyle='rgba(245,240,230,.55)';rr(558+j*13,y-h/2,5,h,2.5);g.fill()}});
 A(r(t,w1+.6,.3),()=>{phoneUI(t)});
 A(r(t,w2+.5,.3),()=>{macUI(t)});
 A((items.length?.74:0)*r(t,task(0)-.25,.3),()=>{g.fillStyle='#141124';rr(94,804,612,384,20);g.fill();rr(803,763,204,449,32);g.fill()});
 // вспышка, когда провод дошёл до экрана
 for(const[a,x,y,w,h,q]of[[w1+.62,800,760,210,455,34],[w2+.55,90,800,620,390,24]]){const k=r(t,a,.7);if(k>0&&k<1){g.save();g.globalCompositeOperation='lighter';g.fillStyle=`rgba(255,120,190,${.36*Math.pow(1-k,3)})`;rr(x,y,w,h,q);g.fill();g.strokeStyle=`rgba(255,120,190,${.8*(1-k)})`;g.lineWidth=5*(1-k)+.5;const m=60*k;rr(x-m,y-m,w+2*m,h+2*m,q+m*.8);g.stroke();g.restore()}}
 g.restore()}
// субтитры: слово светится, пока звучит (WT — времена слов каждой фразы)
function sub(t,c){for(let i=0;i<lines.length;i++){const a=st[i][0]-.08,b=Math.min(st[i][1]+.35,i<lines.length-1?st[i+1][0]-.1:99);if(t<a||t>b)continue;const CF=CAPF(t),CW=CAPW(t),LN=lines[i];A(r(t,a,.12)*(1-r(t,b-.1,.1)),()=>{g.font=`${CW} 68px ${CF}`;const full=g.measureText(LN).width,mx=full>800?Math.max(full*.56,640):800,ls=[''];for(const w of LN.replace(/ (и|в|на|о) /g,' $1 ').split(' ')){const n=(ls.at(-1)+' '+w).trim();if(g.measureText(n).width>mx&&ls.at(-1))ls.push(w);else ls[ls.length-1]=n}if(LN.includes('|'))ls.splice(0,9,...LN.split('|'));g.font=`${CW} 68px ${CF}`;const FS=Math.floor(68*Math.min(1,800/Math.max(...ls.map(l=>g.measureText(l).width))));const ws=ls.map(s=>s.split(/[ \u00a0]/));let q=0;g.font=`${CW} ${FS}px ${CF}`;const sp=g.measureText(' ').width+3;ws.forEach((l,j)=>{let x=SUBX-l.reduce((q,w)=>q+g.measureText(w).width+sp,-sp)/2;for(const w of l){g.font=`${CW} ${FS}px ${CF}`;const m=g.measureText(w).width,[wa,wb]=WT[i][Math.min(q,WT[i].length-1)],on=cl((t-wa+.12)/.16),act=on*(1-cl((t-wb)/.2));A(.32+.68*on,()=>{g.translate(x+m/2,SUBY+j*FS*1.2-5*act);g.shadowColor='rgba(255,70,160,.9)';g.shadowBlur=30*act;text(w,0,0,FS,{c:mix(PAPER,'#ff9ccb',act),w:CW,f:CF})});x+=m+sp;q++}})})}}
// жёлтая надпись прямо над субтитрами
const gold=(s,a,y=TAGY,t=0)=>A(a,()=>{g.shadowColor='rgba(255,180,50,.85)';g.shadowBlur=26+10*Math.sin(t*5);g.font=`800 74px ${F}`;text(s,SUBX,y,74*Math.min(1,800/g.measureText(s).width),{c:GOLD})});
function tag(t,[a,b]){const on=r(t,sv+.9,.25)*(1-r(t,Math.min(task(0),fi)-.35,.25)),k=b?E(r(t,w1+.05,.4)):0;if(a)gold(a,on*(1-2*k),TAGY-40*k,t);if(b)gold(b,on*(2*k-1),TAGY+40*(1-k),t)}
const STARS=[[.5,900,180],...SC.flatMap((s,i)=>[[s.S+2.2,[260,980,620][i%3],[150,120,90][i%3]]])];
function back(t,v){const TE=T,o=(k,p=0)=>Math.sin(2*PI*k*t/TE+p);g.fillStyle='#0f0c1d';g.fillRect(0,0,W,H);g.save();g.globalCompositeOperation='lighter';
 halo(200+190*o(2),420+170*o(3,1),820,'150,30,130',(.30+.12*v)*LUX);halo(900+160*o(3,2),1150+210*o(2,.5),880,'60,50,200',.30*LUX);halo(420+260*o(2,4),1780+110*o(3,3),720,'190,30,110',(.20+.10*v)*LUX);g.restore();
 for(let i=0;i<120;i++){const z=.4+rnd(i,3),y=((rnd(i,2)*H-t/TE*H*(i%3?0:1))%H+H)%H;dot(rnd(i)*W,y,z*(1+.9*Math.abs(o(3+i%5,i))),`rgba(255,235,248,${.16+.34*Math.abs(o(2+i%4,i))})`)}
 for(const[a,x,y]of STARS){const k=r(t,a,.75);if(k>0&&k<1){const X=x-520*k,Y=y+260*k,f=g.createLinearGradient(X,Y,X+190,Y-95);f.addColorStop(0,`rgba(255,240,250,${Math.sin(PI*k)})`);f.addColorStop(1,'rgba(255,160,210,0)');g.strokeStyle=f;g.lineWidth=4;g.lineCap='round';g.beginPath();g.moveTo(X,Y);g.lineTo(X+190,Y-95);g.stroke()}}}
// голосовая волна: отголоски и искры
function voiceWave(t,v,a,b,lw,WV){if(v>.02){g.save();g.globalCompositeOperation='lighter';A(Math.min(1,v*1.6),()=>{stroke(wave(t-.13,v*1.25,T),a,b,5,'rgba(130,90,255,.75)');stroke(wave(t-.07,v*.7,T),a,b,5,'rgba(255,150,90,.6)');stroke(wave(t-.21,v*1.5,T),a,b,3,'rgba(80,190,255,.5)')});g.restore();halo(540,LY(t),620,'255,42,141',.28*v)}
 for(let i=0;i<46;i++){const life=1.1,q=t/life+rnd(i,4),k=q-Math.floor(q),e=voice(t-k*life)*Math.sin(PI*k);if(e>.05)dot(140+800*rnd(i+Math.floor(q)*7,5),LY(t)+(i%2?-1:1)*AMP(t)*(30+300*k*(.4+rnd(i,6))),(2+4*rnd(i,8))*(1-k*.6),`rgba(255,${130+90*rnd(i,9)|0},210,${.85*e})`)}
 stroke(WV,a,b,lw);flush()}
function devices(t,s,v){use(s);if(t<sv||t>fi+.8)return;A(1-r(t,fi-.05,.35),()=>{dark(t);tag(t,s.tags)});const lw=LW;
 if(t>=sv&&t<fi+.7){const c=cam(t),w=lw*L(1,.8,c.k),a=E(r(t,fi,.6)),at=[[sv+.12,.9,630/len(p1)],[w1+.02,.75,0],[w2-.05,.75,0]],J=NET.map(P=>P.map(([x,y])=>[540+(x-540)*c.z,800+(y-c.y)*c.z]));
  const K=J.map((P,n)=>L(at[n][2],1,E(r(t,at[n][0],at[n][1]))));J.forEach((P,n)=>{if(t>at[n][0])stroke(P,a,K[n],w)});flush();
  // голос — светлый сигнал: по серверу и дальше сразу по обоим проводам
  if(v>.03)A(Math.min(1,v*1.5),()=>J.forEach((P,n)=>{if(t<at[n][0])return;const M=P.length,S=240,o=((t-sv)*620)%S;for(let h=o-S;h<M;h+=S)for(const q of[0,18,34,46]){const A1=Math.max(a,(h+q)/M),B1=Math.min(K[n],(h+62)/M);if(B1>A1)A(.24,()=>stroke(P,A1,B1,w*.62,'#fff'))}}));
  J.forEach((P,n)=>{if(t>at[n][0]&&K[n]<1&&a===0){const q=P[Math.floor(K[n]*(P.length-1))];g.save();g.globalCompositeOperation='lighter';halo(q[0],q[1],110,'255,120,190',.9);g.restore();dot(q[0],q[1],13,'#fff')}})}
 if(items.length&&t>=task(0)&&t<fi+.6)view(t,()=>{icons(t);fly(t)})}
// контуры рисунка: поле 100×100 → кадр; первый замкнутый контур начинается с самой левой точки — к ней приходит линия
const SUB=d=>d.match(/M[^M]*/g)||[];
const SHAPE=new Map();
function shape(s){if(SHAPE.has(s))return SHAPE.get(s);const J=s.paths.flatMap(SUB).slice(0,24).map(d=>{const l=len(d);return pts(d,Math.max(24,Math.round(l*2.1)))}).map(P=>P.map(([x,y])=>[540+(x-50)*6,620+(y-50)*6]));
 const P=J[0],e=P.at(-1);if(Math.hypot(P[0][0]-e[0],P[0][1]-e[1])<8){const m=P.reduce((b,p,i)=>p[0]<P[b][0]?i:b,0);J[0]=[...P.slice(m),...P.slice(1,m+1)]}
 const[x,y]=J[0][0],M=Math.round((x+400)/2.7);J[0]=[...Array.from({length:M},(_,i)=>[-400+(x+400)*i/M,y]),...J[0]];J.lead=M/J[0].length;SHAPE.set(s,J);return J}
function drawing(t,s,v){if(t<s.S||t>s.O+.8)return;if(isCy(t)&&s.lines&&s.lines.length)termLines(t,s);if(s.icons&&s.icons.length)svcRow(t,s);const J=shape(s),z=1+.03*r(t,s.S,Math.max(1,s.O-s.S)),a=E(r(t,s.O,.6)),lw=LW*.9,d=Math.min(.4,1.1/J.length),end=cue(s,s.S+1.05+d*(J.length-1));
 g.save();g.globalCompositeOperation='lighter';halo(540,620,520,'255,42,141',(.14+.2*v)*r(t,s.S+.5,.6)*(1-a));halo(620,760,430,'120,80,255',.16*r(t,s.S+.5,.6)*(1-a));g.restore();
 const Q=J.map(P=>P.map(([x,y])=>[540+(x-540)*z,620+(y-620)*z])),K=Q.map((_,n)=>E(r(t,s.S+(n?.8+d*n:.1),n?d+.25:.95)));
 Q.forEach((P,n)=>{if(K[n]>0)stroke(P,a,K[n],lw)});flush();
 if(v>.03)A(Math.min(1,v*1.5),()=>Q.forEach((P,n)=>{const M=P.length,S=240,o=((t-s.S)*620)%S;if(K[n]>0)for(let h=o-S;h<M;h+=S)for(const q of[0,18,34,46]){const A1=Math.max(a,(h+q)/M),B1=Math.min(K[n],(h+62)/M);if(B1>A1)A(.24,()=>stroke(P,A1,B1,lw*.62,'#fff'))}}));
 Q.forEach((P,n)=>{if(K[n]>0&&K[n]<1&&a===0){const q=P[Math.floor(K[n]*(P.length-1))];g.save();g.globalCompositeOperation='lighter';halo(q[0],q[1],110,'255,120,190',.9);g.restore();dot(q[0],q[1],11,'#fff')}});
 burst(540,620,r(t,end,.8),'255,120,190',430,26,s.i0+3);if(s.tag)gold(s.tag,r(t,end-.2,.25)*(1-r(t,s.O-.3,.25)),TAGY,t)}
// крупное слово или число неоном, под ним — линия
function word(t,s,v){if(t<s.S||t>s.O+.8)return;const a=E(r(t,s.O,.6)),c0=cue(s,s.S+.45),k=r(t,c0-.12,.4),y=700;g.save();g.globalCompositeOperation='lighter';halo(540,y,600,'255,42,141',(.2+.25*v)*k*(1-a));g.restore();
 if(isCy(t)){if(k>0)cyBig(t,s,v,k*(1-r(t,s.O-.05,.3)),y+50)}else if(!CY)A(k*(1-r(t,s.O-.05,.3)),()=>{g.font=`800 400px ${F}`;const z=400*Math.min(1,900/g.measureText(s.big).width);g.translate(540,y);g.scale(B(k)*(1+.02*v),B(k)*(1+.02*v));g.shadowColor='rgba(255,42,141,.95)';g.shadowBlur=40+40*v;text(s.big,0,0,z,{c:'#ffd9ec'});g.shadowBlur=14;text(s.big,0,0,z,{c:'#fff1f8'})});
 if(!CY){const P=Array.from({length:500},(_,i)=>{const x=-40+1160*i/499;return[x,960+v*26*Math.sin(x*.02-t*11)*Math.sin(PI*cl(x/1080))]});stroke(P,a,E(r(t,s.S+.05,.7)),LW*.9);flush()}
 burst(540,y,r(t,c0-.07,.8),'255,120,190',470,30,s.i0+9)}
// волна: из центра (после другой сцены), уходит вправо или складывается в «Vera»
function waving(t,s,v,first,logo){if(CY&&isCy(t)&&(!logo||t<logo.S))return;const end=s.O,x=E(r(t,end,.55));if(t>end+.6&&!logo)return;const WV=wave(t,v,T);if(!first){burst(540,860,r(t,s.S+.36,.75),'255,90,170',420,26,40);if(t<s.S+.35)return}
 const h=first?.5:E(r(t,s.S+.38,.5))/2;if(!logo){voiceWave(t,v,Math.max(.5-h,x),.5+h,LW,WV);return}
 const nm=logo.S,TE=T,lw=LW;if(t<nm){voiceWave(t,v,.5-h,.5+h,lw,WV);return}
 const m=E(r(t,nm,.55))*(1-E(r(t,TE-.5,.45))),sh=-178*E(r(t,nm+1.35,.5))*(1-E(r(t,TE-.5,.45))),z=.85,X=x=>540+(x-540)*z+sh,Y=y=>860+(y-790)*z;
  const lit=E(r(t,nm+.9,.8))*(1-r(t,TE-.8,.5));g.save();g.globalCompositeOperation='lighter';halo(540,820,620,'255,42,141',.34*lit*(1+.18*Math.sin(t*3)));g.restore();
  if(m===0)voiceWave(t,v,.5-h,.5+h,lw,WV);else stroke(WV.map((p,i)=>[L(p[0],X(VP[i][0]),m),L(p[1],Y(VP[i][1]),m)]),0,1,L(lw,22,m));
  let q=nm+.55;const D=[.32,.12,.14,.28,.12],un=r(t,TE-.72,.25);ERA.forEach((P,i)=>{const k=r(t,q,D[i]);q+=D[i]*.9;if(k>0&&un<1)A(1-un,()=>stroke(P.map(([x,y])=>[X(x),Y(y)]),0,k,22))});
  flush();
  // блик по слову и искры, когда дописано
  const gk=[r(t,nm+1.95,.8),r(t,nm+3,.7)].find(k=>k>0&&k<1);if(gk){const x=140+800*gk,f=g.createLinearGradient(x-90,0,x+90,40);f.addColorStop(0,'rgba(255,255,255,0)');f.addColorStop(.5,'rgba(255,255,255,.95)');f.addColorStop(1,'rgba(255,255,255,0)');for(const P of[VP,...ERA])stroke(P.map(([x,y])=>[X(x),Y(y)]),0,1,20,f)}
  burst(540,820,r(t,nm+1.8,.95),'255,120,190',430,34,60);
  A(r(t,nm+1.75,.35)*(1-un),()=>{logo.text.forEach((s,i)=>text(s,540,1085+i*82,70,{c:PAPER}))})}
// светящийся штрих любого цвета (не розовый — у других агентов и у человека свой цвет)
function glow(P,a,b,w,rgb,al=1){const n=P.length-1,i=Math.ceil(a*n),j=Math.floor(b*n);if(j-i<1||al<=.01)return;g.save();g.globalAlpha*=al;g.lineWidth=w;g.lineCap=g.lineJoin='round';const D=new Path2D();for(let k=i;k<=j;k++)k>i?D.lineTo(...P[k]):D.moveTo(...P[k]);
 g.strokeStyle=`rgb(${rgb})`;g.shadowColor=`rgba(${rgb},.95)`;g.shadowBlur=GL*.9;g.stroke(D);g.shadowBlur=0;g.lineWidth=w*.3;g.strokeStyle='rgba(255,255,255,.55)';g.stroke(D);g.restore()}
const lead=(x,y)=>{const M=Math.round((x+400)/2.7);return Array.from({length:M},(_,i)=>[-400+(x+400)*i/M,y])};
// голос бежит светлым сигналом по готовым линиям
function signal(Q,K,t0,lw,a=0){A(.24,()=>Q.forEach((P,n)=>{const M=P.length,S=240,o=((t0)*620)%S;if(K[n]>0)for(let h=o-S;h<M;h+=S)for(const q of[0,18,34,46]){const A1=Math.max(a,(h+q)/M),B1=Math.min(K[n],(h+62)/M);if(B1>A1)stroke(P,A1,B1,lw*.62,'#fff')}}))}
function head(P,k,R=110){const q=P[Math.floor(cl(k)*(P.length-1))];g.save();g.globalCompositeOperation='lighter';halo(q[0],q[1],R,'255,120,190',.9);g.restore();dot(q[0],q[1],11,'#fff')}

// chat — разговор пузырями: человек справа (белый), ИИ слева (его пузырь обводит линия); ответы человек носит руками
const bub=(x,y,w,h,left)=>{const q=28,tx=left?x+40:x+w-40,ty=y+h;return`M${x+q} ${y}H${x+w-q}Q${x+w} ${y} ${x+w} ${y+q}V${y+h-q}Q${x+w} ${y+h} ${x+w-q} ${y+h}`+(left?`H${tx+26}L${tx-14} ${ty+36}L${tx} ${y+h}H${x+q}`:`H${tx}L${tx+14} ${ty+36}L${tx-26} ${y+h}H${x+q}`)+`Q${x} ${y+h} ${x} ${y+h-q}V${y+q}Q${x} ${y} ${x+q} ${y}`};
const CHF=()=>CY?'"SF Mono",Menlo,monospace':F,wrap=(s,size,mx)=>{g.font=`700 ${size}px ${CHF()}`;const ls=[''];for(const w of s.split(' ')){const n=(ls.at(-1)+' '+w).trim();if(g.measureText(n).width>mx&&ls.at(-1))ls.push(w);else ls[ls.length-1]=n}return ls};
const CHAT=new Map();
function chatLayout(s){if(CHAT.has(s))return CHAT.get(s);const H0=s.bubbles.reduce((q,b)=>q+wrap(b,54,600).length*66+50+70,-70);let y=Math.max(300,760-H0/2);const L0=s.bubbles.map((b,k)=>{const left=k%2===1,ls=wrap(b,54,600),w=Math.max(...ls.map(l=>{g.font=`700 54px ${CHF()}`;return g.measureText(l).width}))+84,h=ls.length*66+50,x=left?80:915-w,o={x,y,w,h,left,ls,P:left?pts(bub(x,y,w,h,true),Math.round((2*w+2*h)/2.4)):null};y+=h+70;return o});CHAT.set(s,L0);return L0}
function chat(t,s,v){if(t<s.S||t>s.O+.8)return;const B0=chatLayout(s),n=B0.length,a=E(r(t,s.O,.6)),d=Math.max(.5,(s.O-s.S-1.2)/n),lift=Math.max(0,B0.at(-1).y+B0.at(-1).h-1180);
 g.save();g.globalCompositeOperation='lighter';halo(540,760,560,'255,42,141',(.12+.18*v)*r(t,s.S+.3,.6)*(1-a));g.restore();
 A(1-a,()=>{g.translate(0,-lift*E(r(t,s.S+.4+d*(n-1),.6)));B0.forEach((b,k)=>{const at=s.S+.4+k*d,p=r(t,at,.45);if(p<=0)return;const z=B(p);
  g.save();g.translate(b.x+b.w/2,b.y+b.h/2);g.scale(z,z);g.translate(-b.x-b.w/2,-b.y-b.h/2);
  if(!b.left){g.fillStyle='rgba(245,240,230,.10)';g.beginPath();g.roundRect(b.x,b.y,b.w,b.h,CY?6:28);g.fill();g.strokeStyle='rgba(245,240,230,.55)';g.lineWidth=3;g.stroke()}
  else{g.fillStyle='rgba(255,42,141,.07)';g.beginPath();g.roundRect(b.x,b.y,b.w,b.h,CY?6:28);g.fill();stroke(b.P,0,E(r(t,at,.8)),9);flush()}if(b.left&&s.who&&s.who.length){const nm=s.who[Math.floor(k/2)%s.who.length];g.save();g.font=`700 28px "SF Mono",Menlo,monospace`;g.fillStyle='#29e3ff';g.textAlign='left';g.textBaseline='middle';g.fillText('◆ '+nm,b.x+6,b.y-26);g.restore()}
  // текст печатается
  const all=b.ls.join(' ').length,c=Math.floor(all*cl((t-at-.15)/(b.left?.9:.6)));let used=0;b.ls.forEach((l,j)=>{const sh=l.slice(0,Math.max(0,c-used));used+=l.length+1;g.font=`700 54px ${CHF()}`;g.textAlign='left';g.textBaseline='middle';g.fillStyle=b.left?'#ffd9ec':PAPER;g.fillText(sh,b.x+42,b.y+58+j*66)});
  g.restore();
  // ответ ИИ человек переносит сам: кусочек текста летит из левого пузыря вправо
  if(b.left&&s.copy){for(let j=0;j<3;j++){const k=r(t,at+1+j*.28,.75);if(k>0&&k<1)A(Math.sin(PI*k),()=>{const x=L(b.x+b.w*.6,960,E(k)),y=L(b.y+b.h/2,b.y+b.h+120,E(k))-120*Math.sin(PI*k);g.fillStyle='rgba(255,200,230,.9)';g.shadowColor='rgba(255,120,190,1)';g.shadowBlur=20;g.beginPath();g.roundRect(x-34,y-12,68,24,8);g.fill()})}}
 })});if(s.tag)gold(s.tag,r(t,s.S+1,.25)*(1-r(t,s.O-.3,.25)),TAGY,t)}

// split — линия делится на несколько агентов (цвета свои, головы бегут) или они сливаются обратно в одну
const AG=['255,42,141','150,110,255','70,200,255','255,190,70','80,230,150','255,120,90'];
function strandsAt(t,s,p,k,n){const c=(k-(n-1)/2),ph=k*1.7+.6;if(s.smooth)return Array.from({length:300},(_,i)=>{const x=-40+1160*i/299,e=Math.pow(Math.sin(PI*cl((x+40)/1160)),1.2);return[x,860+e*p*c*74+38*Math.sin(x*.006-t*1.1)*e+6*p*Math.sin(x*.02-t*2+k)]});return Array.from({length:300},(_,i)=>{const x=-40+1160*i/299,e=Math.pow(Math.sin(PI*cl((x+40)/1160)),.8);
 return[x,860+e*p*(c*95+130*Math.sin(x*(.006+.0021*k)-t*(1.3+.37*k)+ph)+60*Math.sin(x*.017+t*(2.1-.3*k)+k))]})}
function split(t,s,v){if(t<s.S||t>s.O+.8)return;const n=s.n,a=E(r(t,s.O,.6)),merge=s.mode==='merge',T0=merge?s.S+.35:cue(s,s.S+.35)-.15,T1=merge?cue(s,s.O-.9)+.1:T0+1.35,
 p=merge?1-E(r(t,T0+.4,T1-T0)):E(r(t,T0,T1-T0)),drawn=E(r(t,s.S,.5));
 g.save();g.globalCompositeOperation='lighter';halo(540,860,640,'255,42,141',(.14+.2*v)*(1-a));if(p>.05)halo(540,860,560,'120,80,255',.18*p*(1-a));g.restore();
 for(let k=n-1;k>=0;k--){const P=strandsAt(t,s,Math.max(p,merge?0:0),k,n),rgb=s.colors&&s.colors[k]?s.colors[k]:k===0?'255,42,141':AG[k%AG.length],al=(k===0?1:cl(p*1.6))*(1-a);
  if(k===0&&p<.25){stroke(P,a,drawn,LW*L(1,.75,p));flush()}else glow(P,a,drawn,LW*L(1,.62,p),rgb,al);
  // голова агента бежит по своей линии
  if(p>.3&&k>0||p>.3&&k===0){const u=s.smooth?(.16+.17*k+.02*Math.sin(t+k)):((t*.23+k*.19)%1),q=P[Math.floor(L(.08,.92,u)*(P.length-1))];A(cl((p-.3)*3)*(1-a),()=>{g.save();g.globalCompositeOperation='lighter';halo(q[0],q[1],80,rgb,.8);g.restore();if(s.icons&&s.icons[k]&&s.icons[k].length>2&&!NAMES.includes(s.icons[k]))pill(s.icons[k],q[0],q[1],rgb);else if(s.icons&&s.icons[k]){g.save();g.translate(q[0],q[1]-6);g.scale(.62,.62);item(s.icons[k]).draw(t);g.restore()}else dot(q[0],q[1],10,'#fff')})}}
 if(merge){burst(540,860,r(t,T1+.35,.9),'255,120,190',520,34,s.i0+11)}else burst(540,860,r(t,T0,.8),'170,140,255',420,24,s.i0+12);
 if(s.tag)gold(s.tag,r(t,s.S+.9,.25)*(1-r(t,s.O-.3,.25)),TAGY,t)}

// world — точки данных; линия Веры проходит через подписанные и связывает их в карту твоего мира
const WORLD=new Map();
function worldOf(s){if(WORLD.has(s))return WORLD.get(s);const m=s.labels.length,N0=s.labels.map((l,k)=>{const a=-PI/2+k*2*PI/m+(rnd(k,31)-.5)*.5,R=280+70*rnd(k,32);return[540+R*Math.cos(a)*1.12,760+R*Math.sin(a)]}),
 D=Array.from({length:70},(_,i)=>[90+900*rnd(i,41),330+860*rnd(i,42),rnd(i,43)]);let d=`M-400 760L${N0[0][0].toFixed(1)} ${N0[0][1].toFixed(1)}`;for(let k=1;k<m;k++){const[x0,y0]=N0[k-1],[x1,y1]=N0[k];d+=`Q${(540+(x0+x1-1080)*.9).toFixed(1)} ${(760+(y0+y1-1520)*.9).toFixed(1)} ${x1.toFixed(1)} ${y1.toFixed(1)}`}
 const P=pts(d,Math.round(len(d)/2.4)),at=N0.map(q=>{let b=0,bi=0;P.forEach((p,i)=>{const h=-Math.hypot(p[0]-q[0],p[1]-q[1]);if(i===0||h>b){b=h;bi=i}});return bi/(P.length-1)});const o={N0,D,P,at};WORLD.set(s,o);return o}
function world(t,s,v){if(t<s.S||t>s.O+.8)return;const W0=worldOf(s),a=E(r(t,s.O,.6)),go=s.link?E(r(t,s.S+.9,Math.max(1,(s.O-s.S)*.55))):0,rot=.04*Math.sin(t*.4),cx=540,cy=760;
 const R=([x,y])=>{const c=Math.cos(rot),q=Math.sin(rot);return[cx+(x-cx)*c-(y-cy)*q,cy+(x-cx)*q+(y-cy)*c]};
 g.save();g.globalCompositeOperation='lighter';halo(cx,cy,620,'120,80,255',.2*r(t,s.S,.8)*(1-a));halo(cx,cy,420,'255,42,141',(.1+.25*go+.15*v)*(1-a));g.restore();
 A(1-a,()=>{W0.D.forEach(([x,y,z],i)=>{const k=r(t,s.S+z*1.2,.4);if(k<=0)return;const[X,Y]=R([x,y]);dot(X,Y,(2+3*z)*k*(1+.4*Math.sin(t*3+i)),`rgba(255,235,248,${.25+.4*z})`);
  // когда карта связана — каждая точка тянется к ближайшему узлу
  if(go>.6){let b=0;W0.N0.forEach((q,j)=>{if(Math.hypot(q[0]-x,q[1]-y)<Math.hypot(W0.N0[b][0]-x,W0.N0[b][1]-y))b=j});const[QX,QY]=R(W0.N0[b]);g.strokeStyle=`rgba(255,140,200,${.22*cl((go-.6)*2.5)})`;g.lineWidth=1.5;g.beginPath();g.moveTo(X,Y);g.lineTo(QX,QY);g.stroke()}});
  if(go>.95){const m=W0.N0.length;for(let i=0;i<m;i++)for(let j=i+2;j<m;j++){if((i+j)%2)continue;const[x0,y0]=R(W0.N0[i]),[x1,y1]=R(W0.N0[j]);g.strokeStyle=`rgba(190,160,255,${.25*cl((go-.95)*20)})`;g.lineWidth=2;g.beginPath();g.moveTo(x0,y0);g.lineTo(x1,y1);g.stroke()}}
  const P=W0.P.map(R),tl=W0.at[0]*E(r(t,s.S+.9+Math.max(1,(s.O-s.S)*.55),.7));if(go>0){stroke(P,tl,go,LW*.8);flush();if(v>.03)signal([P],[go],t-s.S,LW*.8);if(go<1)head(P,go)}
  W0.N0.forEach((q,k)=>{const ap=s.S+.25+k*.22,k1=s.link?Math.max(r(t,ap,.4)*.55,go>=W0.at[k]?1:0):r(t,ap,.4),[x,y]=R(q);if(k1<=0)return;
   const lit=s.link&&go>=W0.at[k];g.save();g.globalCompositeOperation='lighter';halo(x,y,lit?120:70,lit?'255,42,141':'190,170,255',lit?.8:.4);g.restore();dot(x,y,lit?13:9,lit?'#fff':'rgba(235,225,255,.9)');
   if(lit)burst(x,y,r(t,s.S+.9+W0.at[k]*Math.max(1,(s.O-s.S)*.55),.6),'255,120,190',110,10,k+50);
   A(k1,()=>text(s.labels[k],x,y+(y<cy?-48:52),40,{c:lit?'#ffd9ec':'rgba(235,225,255,.75)',w:700}))})});
 if(s.tag)gold(s.tag,r(t,s.S+1.2,.25)*(1-r(t,s.O-.3,.25)),TAGY,t)}

// face — лицо Веры одной линией: линия приходит слева, проводит бровь, нос, губы, потом овал лица; reveal — какая доля
// проведена, остальное едва видно пунктиром; глаза — свет: зажигаются, когда проведена бровь, и моргают; губы — от голоса
const FACE='M37 42C40 40 44 40 47 41.5C49.5 44 50 50 49 56C48.6 58 47.2 59 46.6 60C48 61.6 51 61.6 53 59.6C52.2 62.4 49 64 45 67.6C47.5 66 49 65.6 50 66.6C51 65.6 52.5 66 55 67.6C52.5 70.8 47.5 70.8 45 67.6C43 70 44 74 47 77C50 79.5 54 79 57 76.5C64 70 69.5 57 69.5 42C69.5 22 60 12 49 12C37 12 30 22 30 38C30 54 35 68 43 75';
let FP=null,FL=0;const FZ=6.2,FY=650,fz=([x,y])=>[540+(x-50)*FZ,FY+(y-50)*FZ];
function face(t,s,v){if(t<s.S||t>s.O+.8)return;if(!FP){const P=pts(FACE,Math.round(len(FACE)*7)).map(fz),l=lead(...P[0]);FL=l.length/(l.length+P.length);FP=[...l,...P]}
 const a=E(r(t,s.O,.6)),dur=Math.max(1.6,Math.min(3.2,s.O-s.S-1.6)),full=FL+(1-FL)*cl(s.reveal),b=1+.01*Math.sin(t*1.7)+.012*v;
 const K=t<s.S+.9?FL*E(r(t,s.S,.9)):FL+(full-FL)*E(r(t,s.S+.9,dur)),tail=FL*E(r(t,s.S+1.3,.8));
 g.save();g.globalCompositeOperation='lighter';halo(540,FY,480,'255,42,141',(.12+.2*v)*r(t,s.S+.4,.6)*(1-a));halo(540,FY-40,300,'150,110,255',.14*r(t,s.S+.8,.8)*(1-a));g.restore();
 g.save();g.translate(540,FY);g.scale(b,b);g.translate(-540,-FY);
 // ещё не проведённое — едва видным пунктиром: лицо угадывается
 A(.15*r(t,s.S+1.2,1.2)*(1-a),()=>{const i0=Math.floor(Math.max(K,FL)*(FP.length-1));if(i0>=FP.length-2)return;g.setLineDash([2,14]);g.lineCap='round';g.lineWidth=4;g.strokeStyle='rgba(255,170,215,1)';const D=new Path2D();for(let i=i0;i<FP.length;i++)i>i0?D.lineTo(...FP[i]):D.moveTo(...FP[i]);g.stroke(D);g.setLineDash([])});
 // нижняя губа шевелится от голоса
 const lx=540-5*FZ,ly=FY+17.8*FZ,Q=FP.map(([x,y])=>x>lx&&x<lx+10*FZ&&y>ly&&y<ly+3.4*FZ?[x,y+v*10*Math.sin(PI*cl((x-lx)/(10*FZ)))]:[x,y]);
 if(K>0){stroke(Q,Math.max(a,tail),K,LW*.62);flush();if(v>.03)signal([Q],[K],t-s.S,LW*.55,Math.max(a,tail));if(K<full-.002&&a===0)head(Q,K,80)}
 // глаза — свет: зажигаются после брови и моргают
 const eo=r(t,s.S+.9+dur*.1,.7);for(const[n,ex,ey]of[[0,42.2,48.6],[1,57.4,48.6]]){if(eo<=0)continue;const bl=Math.pow(Math.abs(Math.sin((t*.8+n*.3)*1.1)),60),[x,y]=fz([ex,ey]);
  A(eo*(1-a),()=>{g.save();g.globalCompositeOperation='lighter';halo(x,y,38+16*v,'255,120,190',.7);g.restore();g.save();g.translate(x,y);g.scale(1,1-bl*.92);g.strokeStyle='#ffd9ec';g.shadowColor='rgba(255,42,141,1)';g.shadowBlur=16;g.lineWidth=3;g.beginPath();g.arc(0,0,6.5,0,7);g.stroke();dot(0,0,3,'#fff');g.restore()})}
 g.restore();
 burst(540,FY,r(t,s.S+.9+dur+.2,.9),'255,120,190',400,26,s.i0+21);
 if(s.tag)gold(s.tag,r(t,s.S+1.4,.25)*(1-r(t,s.O-.3,.25)),TAGY,t)}

// яркость (TIME.lux > 1): размытая копия кадра поверх него светом — неон светится сильнее, тёмное не светлеет
const BL=[4,16].map(k=>{const c=document.createElement('canvas');c.width=W/k;c.height=H/k;return c});
function bloom(){if(LUX<=1)return;let s=cv;for(const c of BL){const x=c.getContext('2d');x.imageSmoothingQuality='high';x.clearRect(0,0,c.width,c.height);x.drawImage(s,0,0,c.width,c.height);s=c}
 g.save();g.setTransform(1,0,0,1,0,0);g.globalCompositeOperation='lighter';g.imageSmoothingQuality='high';g.globalAlpha=Math.min(1,(LUX-1)*.9);g.drawImage(BL[1],0,0,W,H);g.globalAlpha=Math.min(1,(LUX-1)*.6);g.drawImage(BL[0],0,0,W,H);g.restore()}
const now=t=>{let k=0;for(let i=0;i<SC.length;i++)if(SC[i].S<=t)k=i;return SC[k]};
const RGB=document.createElement('canvas');RGB.width=W;RGB.height=H;
function split3(t){const s=now(t),k=t-s.S,a=s===SC[0]?0:k>0&&k<.35?(1-k/.35):0;if(a<=.02)return;const x=RGB.getContext('2d'),o=Math.round(14*a);
 x.globalCompositeOperation='copy';x.drawImage(cv,0,0);x.globalCompositeOperation='multiply';x.fillStyle='#ff0040';x.fillRect(0,0,W,H);x.globalCompositeOperation='destination-in';x.drawImage(cv,0,0);
 g.save();g.globalCompositeOperation='lighter';g.globalAlpha=.55*a;g.drawImage(RGB,-o,0);g.restore();
 x.globalCompositeOperation='copy';x.drawImage(cv,0,0);x.globalCompositeOperation='multiply';x.fillStyle='#2060ff';x.fillRect(0,0,W,H);x.globalCompositeOperation='destination-in';x.drawImage(cv,0,0);
 g.save();g.globalCompositeOperation='lighter';g.globalAlpha=.55*a;g.drawImage(RGB,o,0);g.restore()}
// облик cyber (TIME.look): чёрный экран, HUD по краям, маджента-глитч — рваные полосы, сдвиги срезов, пиксельный шум;
// крупные числа — рублеными цифрами в две строки. Розовая линия Веры — та же. Всё в безопасной зоне Shorts.
const MONO='"SF Mono",ui-monospace,Menlo,monospace',HUDC='rgba(205,95,150,',MAG='#ff1a9c';
const fr=t=>Math.floor(t*30),jit=(t,k=3)=>Math.floor(t*30/k);
function glitchAmt(t,v){const s=now(t),k=t-s.S,hit=s===SC[0]?0:k>0&&k<.6?Math.exp(-k*6):0;const w=SC.find(b=>b.kind==='word'&&t>=cue(b,b.S)-.15&&t<cue(b,b.S)+.5);const wh=w?Math.exp(-Math.max(0,t-cue(w,w.S)+.15)*5):0;
 const tf=TF??TF0();return Math.min(1,.18+.5*v*v+1.2*hit+1.1*wh+1.6*Math.exp(-Math.abs(t-tf)*9))}
function cyBack(t,v){g.fillStyle='#050307';g.fillRect(0,0,W,H);g.save();g.globalCompositeOperation='lighter';halo(540,860,900,'255,26,156',.07+.06*v);g.restore();
 g.fillStyle='rgba(255,255,255,.025)';for(let y=(fr(t)*2)%6;y<H;y+=6)g.fillRect(0,y,W,1)}
function hudText(s,x,y,sz=26,a='left',al=1){g.font=`600 ${sz}px ${MONO}`;g.textAlign=a;g.textBaseline='middle';g.fillStyle=HUDC+(.75*al)+')';g.fillText(s,x,y)}
function hud(t,v){const tc=n=>String(n).padStart(2,'0'),f=fr(t),ss=Math.floor(t),code=`00:${tc(ss)}:${tc(f%30)}`;g.save();g.strokeStyle=HUDC+'.7)';g.lineWidth=3;
 // уголки и рамка безопасной зоны
 for(const[x,y,dx,dy]of[[60,190,1,1],[1020,190,-1,1],[60,1570,1,-1],[880,1570,-1,-1]]){g.beginPath();g.moveTo(x,y+dy*60);g.lineTo(x,y);g.lineTo(x+dx*60,y);g.stroke()}
 for(const[x,y]of[[300,300],[300,1100],[760,700]]){g.beginPath();g.moveTo(x-18,y);g.lineTo(x+18,y);g.moveTo(x,y-18);g.lineTo(x,y+18);g.stroke()}
 hudText('◂ DATA_STREAMS',90,220);hudText(code,90,280,54);hudText('VERA//CORE  ▮▮ ▮',90,330,20,'left',.7);
 const err=f%45<30;hudText('SYS.RUN',700,280,28);if(err)hudText('SYS_ERR_0'+(1+jit(t,45)%9),850,280,28);
 // шкалы по краю: заполнение — голос
 for(let k=0;k<22;k++){const on=k/22<.25+v*.75;g.fillStyle=HUDC+(on?.75:.18)+')';g.fillRect(30,420+k*16,22,9)}
 for(let k=0;k<10;k++){const on=rnd(k+jit(t,4),5)<.5+v*.5;g.fillStyle=HUDC+(on?.6:.12)+')';g.fillRect(70+k*14,1530,8,20)}
 hudText(String(1000+jit(t,6)*37%9000).padStart(4,'0')+'.'+tc(jit(t,2)%97),700,1540,20,'left',.7);g.restore()}
// рубленые цифры: «2026» → 20 / 26, каждая строка — во всю ширину безопасной зоны
function cyBig(t,s,v,k,y){const str=String(s.big),two=/^\d{4}$/.test(str),rows=two?[str.slice(0,2),str.slice(2)]:[str];g.save();g.font=`700 100px "DIN Alternate",Impact,sans-serif`;
 const wm=Math.max(...rows.map(q=>g.measureText(q).width)),sz=Math.min(two?390:340,100*600/wm),lh=sz*.84,y0=y-(rows.length-1)*lh/2,G=glitchAmt(t,v);
 k=k<1?(rnd(fr(t),77)<k*1.3?1:.12):1;rows.forEach((q,i)=>{const yy=y0+i*lh+sz*.36,dx=(rnd(jit(t,2)+i,7)-.5)*60*G;g.font=`700 ${sz}px "DIN Alternate",Impact,sans-serif`;g.textAlign='center';g.textBaseline='alphabetic';
  g.globalAlpha=k*.75;g.fillStyle=MAG;g.fillText(q,470+dx+5,yy);g.globalAlpha=k;g.fillStyle='#fff';g.fillText(q,470,yy);
  // цифры прошиты маджента-блоками и пиксельными кластерами — плотнее, когда глитч сильнее
  const f=jit(t,2),bw=g.measureText(q).width,x0=470-bw/2,top=yy-sz*.72,hh=sz*.72;
  for(let j=0;j<Math.round(9*spike(t)+3*Math.max(0,G-.4));j++){const u=rnd(j,f*3+i+41),w=30+rnd(j,f+i+42)*bw*.6,h=6+rnd(j,f+i+43)*36,x=x0-60+u*(bw+120)-w/2,yb=top+rnd(j,f+i+44)*hh;g.globalAlpha=k*(.55+.45*rnd(j,f+45));g.fillStyle=rnd(j,f+46)<.82?MAG:'#fff';g.fillRect(x,yb,w,h)}
  for(let c=0;c<(spike(t)>.3?2:0);c++){const cx=x0+rnd(c,f+i+51)*bw,cy=top+rnd(c,f+i+52)*hh;for(let j=0;j<Math.round(8+30*G);j++){const q2=10*(1+Math.floor(rnd(j,c+53)*2));g.globalAlpha=k*.9;g.fillStyle=rnd(j,f+c+54)<.7?MAG:'#fff';g.fillRect(cx+Math.round((rnd(j,f+c+55)-.5)*12)*10,cy+Math.round((rnd(j,f+c+56)-.5)*8)*10,q2,q2)}}});g.restore()}
// пиксельный шум и рваные полосы: детерминированно по кадру, сильнее на смене сцен и на крупных словах
const SL=document.createElement('canvas');SL.width=W;SL.height=H;
// глитч не ложится на контент: полосы и пиксели — по углам кадра; сдвиги срезов — тонкие, сильные только в миг щелчка
const CORN=[[40,180,300,560],[780,180,1040,560],[40,1180,300,1470],[640,1180,1040,1470]];
const spike=t=>{const tf=TF??TF0();return Math.exp(-Math.abs(t-tf)*9)};
function glitch(t,v){const G=glitchAmt(t,v),S=spike(t),f=jit(t,2),x=SL.getContext('2d');x.globalCompositeOperation='copy';x.drawImage(cv,0,0);
 const n=Math.round(1+3*G+10*S);for(let i=0;i<n;i++){const y=rnd(i,f+11)*1500+150,h=3+rnd(i,f+12)*(10+40*S),dx=(rnd(i,f+13)-.5)*(14+150*S);g.drawImage(SL,0,y,W,h,dx,y,W,h)}
 g.save();for(let i=0;i<Math.round(3+10*G);i++){const c=CORN[i%4],w=30+rnd(i,f+22)*(c[2]-c[0]-30),x0=c[0]+rnd(i,f+23)*(c[2]-c[0]-w),y=c[1]+rnd(i,f+21)*(c[3]-c[1]);g.fillStyle=i%5?MAG:'#fff';g.globalAlpha=.2+.5*rnd(i,f+24);g.fillRect(x0,y,w,1+Math.floor(rnd(i,f+25)*3))}
 for(let i=0;i<Math.round(6+14*G);i++){const c=CORN[(i+1)%4],cx=c[0]+rnd(i,f+31)*(c[2]-c[0]),cy=c[1]+rnd(i,f+32)*(c[3]-c[1]),q=6+Math.floor(rnd(i,f+33)*3)*6;g.fillStyle=rnd(i,f+34)<.6?MAG:'#fff';g.globalAlpha=.7;g.fillRect(cx,cy,q,q)}g.restore()}

// щелчок в киберпанк: за миг до него старый кадр уже рвётся
function flip(t){const tf=TF??TF0();if(t>tf-.16&&t<tf){glitch(t,voice(t));split3(t)}}
function termLines(t,s){const a=1-E(r(t,s.O,.5)),t0=s.S+1.1,ls=s.lines;g.save();g.globalAlpha*=a;g.font=`600 40px "SF Mono",Menlo,monospace`;g.textAlign='left';g.textBaseline='middle';
 let at=t0;ls.forEach((l,k)=>{const n=Math.floor(cl((t-at)/(.035*l.length+.15))*l.length);at+=.035*l.length+.35;if(n<=0)return;const sh=l.slice(0,n),y=1000+k*56,ok=/\[(OK|ГОТОВО|ДА)\]/.exec(sh);
  g.fillStyle=k===0?'#ffffff':'rgba(255,190,225,.85)';g.fillText(sh,130,y);if(ok){const x=130+g.measureText(sh.slice(0,ok.index)).width;g.fillStyle='#3df0c0';g.fillText(ok[0],x,y)}
  if(n<l.length||k===ls.length-1&&fr(t)%20<10){const x=130+g.measureText(sh).width+6;g.fillStyle=MAG;g.fillRect(x,y-20,22,40)}});g.restore()}
// подпись-капсула на голове агента: имя модели моноширинным, рамка — цвет его линии
function pill(s,x,y,rgb){g.save();g.font=`700 30px "SF Mono",Menlo,monospace`;const w=g.measureText(s).width+30;x=Math.max(60+w/2,Math.min(900-w/2,x));g.fillStyle=`rgba(${rgb},.92)`;g.beginPath();g.roundRect(x-w/2,y-24,w,48,6);g.fill();
 g.strokeStyle=`rgb(${rgb})`;g.lineWidth=3;g.shadowColor=`rgba(${rgb},.9)`;g.shadowBlur=14;g.stroke();g.shadowBlur=0;g.fillStyle='#fff';g.textAlign='center';g.textBaseline='middle';g.fillText(s,x,y+1);g.restore()}
function svcRow(t,s){const ic=s.icons,n=ic.length,t0=cue(s,s.S+1.3)-.6*0,a=1-E(r(t,s.O,.5));for(let i=0;i<n;i++){const k=B(r(t,s.S+1.1+i*.28,.4));if(k<=0)continue;const x=470+(i-(n-1)/2)*150,y=1040+6*Math.sin(t*2+i);
 g.save();g.globalAlpha*=a;g.translate(x,y);g.scale(.95*k,.95*k);item(ic[i]).draw(t-s.S-1.1-i*.28);g.restore()}}
let NOWT=0;
function paint(t){NOWT=t;const v=voice(t);GL=(20+26*v)*Math.sqrt(LUX)*(CY?.55:1);if(isCy(t))cyBack(t,v);else back(t,v);
 SC.forEach((s,i)=>{if(s.kind==='devices')devices(t,s,v);else if(s.kind==='draw')drawing(t,s,v);else if(s.kind==='word')word(t,s,v);else if(s.kind==='chat')chat(t,s,v);else if(s.kind==='split')split(t,s,v);else if(s.kind==='world')world(t,s,v);else if(s.kind==='face')face(t,s,v);else if(s.kind==='wave')waving(t,s,v,i===0,SC[i+1]?.kind==='logo'?SC[i+1]:null)});
 {const LG=SC.at(-1);if(LG?.kind==='logo'&&SC.at(-2)?.kind!=='wave')waving(t,{S:0,O:LG.S},v,true,LG)}   // логотип после любой сцены: складывается волна голоса
 bloom();if(isCy(t)){glitch(t,v);hud(t,v)}if(CY)flip(t);if(CY&&t>TR){const lg=SC.find(b=>b.kind==='logo');if(!lg||t<lg.S){voiceWave(t,v,0,1,LW,wave(t,v,T));stroke(wave(t,v,T),0,1,LW*.8);flush()}}sub(t,PAPER);
 g.save();g.globalCompositeOperation='overlay';g.globalAlpha=.07;const f=Math.round(t*30),p=g.createPattern(NOISE,'repeat');g.translate(-(f*73%256),-(f*131%256));g.fillStyle=p;g.fillRect(0,0,W+256,H+256);g.restore()}
