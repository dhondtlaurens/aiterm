import {logo, LOGOS} from "./logos.mjs"
import {FACE} from "./engine.mjs"

const f = n => +n.toFixed(3)
const paint = c => c.startsWith('@') ? 'url(#'+c.slice(1)+')' : c.startsWith('#') || c==='none' ? c : 'var(--'+c+')'
const path = (d,c,a='',o=1) => `<path d="${d}" fill="${paint(c)}" opacity="${f(o)}" ${a}/>`
const edge = (c,w,o=1) => `stroke="${paint(c)}" stroke-width="${w}" stroke-opacity="${o}" stroke-linejoin="round" stroke-linecap="round"`
const group = (t,s,o=1) => `<g transform="${t}" opacity="${f(o)}">${s}</g>`
const move = (x,y,s=1) => `translate(${f(x)} ${f(y)}) scale(${f(s)})`
const oval = (x,y,w,h,c,o=1,a='') => `<ellipse cx="${f(x)}" cy="${f(y)}" rx="${f(w)}" ry="${f(h)}" fill="${paint(c)}" opacity="${f(o)}" ${a}/>`
function grad(id,dir,stops) {
  const tag = dir.startsWith('c')?'radialGradient':'linearGradient'
  return `<${tag} id="${id}" ${dir}>`+stops.map(([p,c,o=1])=>`<stop offset="${p}" stop-color="${paint(c)}" stop-opacity="${o}"/>`).join('')+`</${tag}>`
}
const W='on-accent', T='text', M='muted', G='tertiary', B='field'
const diagonal='x2=".42" y2="1"'
let defs =
 grad('floor','x2=".95" y2=".6"',[[0,G,.96],[.41,'control-active',.96],[1,'surface-raised',.92]])+
 grad('lip','',[[0,T],[.1,M],[.47,G],[.5,M],[.54,'control-active'],[.93,'button'],[1,G]])+
 grad('rim','x2=".95" y2=".6"',[[0,W],[.29,T,.6],[.6,M,.35],[.88,W,.85],[1,M,.6]])+
 grad('side', 'x2=".31" y2="1"', [[0,W],[.095,T,.9],[.22,M,.73],[.32,G,.62],[.55,'surface-raised',.96],[.84,G,.74],[1,T]])+
 grad('facet','x2=".85" y2=".38"',[[0,W],[.22,M],[.28,T],[.61,G,.9],[.91,'control-active'],[1,M]])+
 grad('pearl','x2=".61" y2="1"',[[0,W,.98],[.35,T,.81],[.77,M,.49],[.94,T,.71],[1,W]])+
 grad('smoke',diagonal,[[0,M,.76],[.34,'control-active',.92],[.83,B,.9],[.97,G,.72],[1,M]])+
 grad('cut','x2=".6" y2="1"',[[0,W],[.3,T,.94],[.56,M,.58],[.79,W,.82],[1,W]])+
 grad('frost','x2=".7" y2="1"',[[0,W],[.38,T,.92],[.84,M,.86],[1,W]])+
 grad('window','x2=".12" y2="1"',[[0,W,.68],[.73,W,.06],[1,W,0]])+
 grad('shade','cx=".5" cy=".5"',[[0,'sidebar-footer'],[.58,B,.68],[1,B,0]])+
 grad('halo','cx=".5" cy=".5"',[[0,W,.91],[.54,T,.32],[1,T,0]])+
 '<filter id="soft" x="-80%" y="-200%" width="260%" height="500%"><feGaussianBlur stdDeviation="3"/></filter>'

const tint={claude:'#D97757',jira:'#2684FF',agy:'#749BFF',gitlab:'#FC6D26'}
for(const [id,color] of Object.entries(tint)) {
  defs+=grad('glow-'+id,'cx=".5" cy=".5"',[[0,color,.44],[.65,color,.27],[1,color,0]])
}

function plate() {
  const lip='M88 116V125Q88 130 95 134L228 208Q240 215 252 208L385 134Q392 130 392 125V116Q392 120 385 124L252 198Q240 205 228 198L95 124Q88 120 88 116Z'
  return path(lip,'@lip',edge(M,1,.46),.87)+path(FACE,'@floor',edge('@rim',1.65))+
    path('M95 124L228 198Q240 205 252 198L385 124','none',edge('@rim',2.2,.73))
}

// Curves in each part's own upright plane. Its origin is the foot of the hinge.
const box=(x,y,w,h,r)=>[[x+r,y],[x+w-r,y],[x+w,y,x+w,y+r],[x+w,y+h-r],[x+w,y+h,x+w-r,y+h],[x+r,y+h],[x,y+h,x,y+h-r],[x,y+r],[x,y,x+r,y]]
const circle=(x,y,r)=> {
  const k=.552285*r
  return [[x,y-r],[x+k,y-r,x+r,y-k,x+r,y],[x+r,y+k,x+k,y+r,x,y+r],[x-k,y+r,x-r,y+k,x-r,y],[x-r,y-k,x-k,y-r,x,y-r]]
}
const outline=a=>a.map((v,i)=>(i?['','','L','','Q','','C'][v.length]:'M')+v.map(f).join(' ')).join('')+'Z'
function points(a) {
  const pts=[a[0]]
  for(const seg of a.slice(1)){
    const p=pts.at(-1), n=seg.length===6?8:seg.length===4?5:1
    for(let i=1;i<=n;i++){
      const t=i/n,h=1-t
      pts.push([0,1].map(j=>n===1?seg[j]:n===5?h*h*p[j]+2*h*t*seg[j]+t*t*seg[j+2]:
        h*h*h*p[j]+3*h*h*t*seg[j]+3*h*t*t*seg[j+2]+t*t*t*seg[j+4]))
    }
  }
  return pts
}
const shapes={}
function shape(id,a) {
  const p=points(a)
  const [x,y]=[0,1].map(j=>Math.min(...p.map(v=>v[j])))
  const [w,h]=[0,1].map(j=>Math.max(...p.map(v=>v[j]))-[x,y][j])
  shapes[id]={d:outline(a),p,reflection:sweep=>outline([[x,y],[x+w*(.64+sweep),y],[x+w*(.16+sweep),y+h],[x,y+h]])}
  defs+=`<clipPath id="c-${id}"><path d="${outline(a)}"/></clipPath>`
}
shape('chat',[[-32,-84],[32,-84],[53,-84,53,-63],[53,-40],[53,-19,32,-19],[-5,-19],[-26,-1,-27,-1],[-30,1,-30,-4],[-30,-19],[-53,-19,-53,-40],[-53,-63],[-53,-84,-32,-84]])
shape('gem',box(-46,-92,92,92,24))
shape('node',circle(0,0,17))
function stem(reach){return [[-34,-16],[-34,-81],[-20,-81],[-20,-49],[-12,-54,0,-55,9,-59],[18,-63,20,-68,20,-82],[34,-82],[34,-59,28,-52,14,-46],[2,-41,-20,-40,-20,-25],[-20,-16]].map(row=>row.map((v,i)=>i%2?v+(row[i-1]>0?reach*16:0):v>0?v+6-reach*9:v-2))}

shape('arrow',[[-37,-20],[-37,-67],[-50,-67],[-56,-67,-52,-73],[-33,-97],[-29,-102,-25,-97],[-5,-73],[-1,-67,-8,-67],[-21,-67],[-21,-57],[9,-57,37,-56,37,-18],[21,-18],[21,-42,10,-42,-21,-42],[-21,-20]])
shape('terminal',box(-54,-81,108,81,15))
const check=[[-52,-32],[-56,-37,-52,-41],[-41,-53],[-37,-57,-33,-53],[-14,-33],[34,-89],[38,-94,43,-90],[55,-79],[59,-75,55,-70],[-7,-3],[-13,3,-19,-3]]
shape('dial',circle(0,-46,46))
shape('ping',circle(0,-14,14))
function arc(r){
  const k=.74*r, h=.67*r, inner=r-14
  const i=.74*inner, j=.67*inner
  return [[-k,-h],[-.34*r,-1.11*r,.34*r,-1.11*r,k,-h],[k+6,-h+6,i+5,-j+5,i,-j],[.34*inner,-1.11*inner,-.34*inner,-1.11*inner,-i,-j],[-i-5,-j+5,-k-6,-h+6,-k,-h]]
}
shape('echo',arc(48))
shape('wave',arc(76))
shape('bot',box(-22,-36,44,36,11))
shape('tab',[[-50,-8],[-50,-74],[-50,-82,-42,-82],[-21,-82],[-15,-82,-12,-78],[-4,-69],[42,-69],[50,-69,50,-61],[50,-8],[50,0,42,0],[-42,0],[-50,0,-50,-8]])
shape('leaf',box(-46,-62,92,58,8))
shape('pocket',[[-47,0],[-54,0,-54,-9],[-58,-43],[-59,-51,-50,-51],[42,-51],[51,-51,50,-43],[46,-8],[45,0,39,0]])
shape('bin',box(-43,-55,86,55,9))
shape('lid',box(-49,-80,98,20,5))
shape('jack',[[-36,-65],[36,-65],[36,-43],[36,-27,25,-21],[10,-14],[10,-4],[10,0,6,0],[-6,0],[-10,0,-10,-4],[-10,-14],[-25,-21],[-36,-27,-36,-43]])
shape('pin',box(-6,-98,12,39,4))
shape('collar',box(-41,-69,82,13,5))
shape('handle',[[-19,-75],[-19,-94],[-19,-107,-7,-107],[7,-107],[19,-107,19,-94],[19,-75],[11,-75],[11,-94],[11,-99,5,-99],[-5,-99],[-11,-99,-11,-94],[-11,-75]])
shape('bag',[[-37,-10],[-37,-51],[-37,-91,37,-91,37,-51],[37,-10],[37,0,27,0],[-27,0],[-37,0,-37,-10]])
shape('pouch',box(-30,-40,60,37,9))
shape('rule',box(-57,-54,114,18,6))
shape('tile',box(-15,-21,30,21,6))
shape('crest',[[0,-98],[40,-84],[45,-82,45,-77],[45,-55],[45,-30,29,-12,4,-1],[0,1,-4,-1],[-29,-12,-45,-30,-45,-55],[-45,-77],[-45,-82,-40,-84]])
const stroke=(d,c,w)=>path(d,'none',edge(c,w))
const clamp=x=>Math.min(1,Math.max(0,x))
const pulse=t=>Math.sin(Math.PI*clamp(t))**2
// A shallow continuation outside the endpoints leaves room for spring travel.
const phase=(u,delay=0)=>{
  const t=u<=0?0:u>1?1+.068*Math.tanh((u-1)/.055)*Math.exp(-5*(u-1)):u**1.24
  return t-delay*Math.sin(Math.PI*clamp(t))
}
// Project the sheet axes after turning the sign 20 degrees towards the reader.
const A=1.102, H=.288, D=.515, K=.615
function draw(name,u) {
  const t=phase(u), wave=pulse(t), heft=.19+.81*clamp(t)**1.55
  let art=''
  let width=48, foot=0
  // y is down the glass, depth is positive towards the viewer.
  function plane(time,depth=0,x=0,y=0,base=0) {
    const theta=time*Math.PI/2, c=Math.cos(theta), s=Math.sin(theta)
    const b=-D*c, e=K*c+s, dx=-D*s*heft, dy=(K*s-c)*heft
    const l=(32+13*clamp(t))*c+base
    const X=240-D*l+dx*depth+A*x+b*y
    const Y=129+K*l+dy*depth+H*x+e*y-10*c*heft
    return {dx,dy,m:'matrix('+[A,H,b,e,X,Y].map(f).join(' ')+')'}
  }
  function layer(s,time=t,depth=10,x=0,y=0,base=0) {
    art+=group(plane(time,depth,x,y,base).m,s)
  }
  function glass(id,time=t,depth=0,thick=20,x=0,y=0,fill='pearl',detail='',base=0,shine=true) {
    const {d,p,reflection}=typeof id==='string'?shapes[id]:{d:outline(id),p:points(id)}, z=depth+thick/2
    const front=plane(time,z,x,y,base), back=plane(time,z-thick,x,y,base)
    const c=Math.cos(time*Math.PI/2), det=A*(K*c+Math.sin(time*Math.PI/2))+H*D*c
    const v=(H*front.dx-A*front.dy)*thick/det, h=(-front.dx*thick+D*c*v)/A
    // Sweep each contour edge back by the projected thickness.
    const wall=p.map(([a,b],i)=>{
      const [r,s]=p[(i+1)%p.length]
      // A rear-facing edge mustn't cancel the opposite side when their
      // projections overlap. Collapse its sweep along the tangent instead.
      const ex=r-a, ey=s-b
      const cut=Math.max(0,ex*v-ey*h)/(ex*ex+ey*ey || 1)
      const dx=h+ey*cut, dy=v-ex*cut
      return 'M'+[a,b,r,s,r+dx,s+dy,a+dx,b+dy].map(f).join(' ')+'Z'
    }).join('')
    const shallow=['lid','rule','collar','tile','wave','echo'].includes(id)
    art+=group(back.m,path(d,'@smoke',edge(T,2.6,.7)))+
      group(front.m,path(wall,shallow?'@facet':'@side','',.94)+path(d,'@'+fill,edge('@cut',3.6))+detail+
      (shine?`<g clip-path="url(#c-${id})">`+path(reflection(.54*pulse(phase(u,.095))),'@window','',fill==='smoke'?.49:.88)+'</g>':''))
  }
  if(name==='chat'){
    glass('chat',phase(u,.025))
    for(let i=-1;i<=1;i++) {
      const q=phase(u,.09+i*.055)
      layer(oval(0,0,8,8,B,1,edge(T,1.5,.56)),q,10+4*wave,i*24-8*pulse(q),-51+8*pulse(q))
    }
    foot=-24; width=25
  }else if(LOGOS.includes(name)){
    const q=phase(u,.14)
    const light=tint[name]?oval(0,0,15,15,'@glow-'+name):''
    glass('gem',t,0,22,0,0,'smoke',group(move(0,-46+10*pulse(q),2.94-.97*pulse(q)),light+logo(name)))
  }else if(name==='branch'){
    glass(stem(wave),t,-2,12,0,0,'frost','',0,false)
    for(const [x,y,delay] of [[-29,-17,-.05],[-29,-82,.035],[33,-83,.076]]){
      const q=phase(u,delay)
      glass('node',q,2,15,x-(x>0?wave*9:0),y+(x>0?wave*16:0),'frost',oval(0,0,7.8,7.8,B,1,edge(T,1.6,.65)),0,false)
    }
    foot=-29; width=24
  }else if(name==='merge'){
    glass('arrow',phase(u,.065),-1,15,0,7*wave,'frost')
    for(const i of [-1,1]) glass('node',phase(u,i*.04),2,15,i*29,-17,'frost',oval(0,0,7.8,7.8,B,1,edge(T,1.6,.65)),0,false)
    width=44
  }else if(name==='prompt'){
    glass('terminal',t,0,20,0,0,'smoke')
    layer(stroke('M-30 -59L-10 -41L-30 -23',W,10),phase(u,.055),10,5*wave,5*wave)
    layer(stroke('M3 -24H31',W,10),phase(u,.1),10,-3*wave,2*wave)
  }else if(name==='done'){
    // The short arm rises first. The longer one draws out from the elbow.
    const tuck=15*pulse(phase(u,.08))
    const tick=check.map(row=>row.map((v,i)=>row[i-i%2]>0?v+(i%2?tuck:-tuck):v))
    glass(tick,phase(u,.04),0,22,0,0,'frost','',0,false)
    width=28; foot=-12
  }else if(name==='clock'){
    glass('dial',t)
    const wind=-85*pulse(phase(u,.14))
    layer(group('rotate('+f(wind)+' 0 -46)',stroke('M0 -75V-46',B,9))+stroke('M0 -46L19 -35',B,9)+oval(0,-46,6,6,B),t)
    width=33
  }else if(name==='signal'){
    glass('wave',phase(u,.11),-2,16,0,-13+11*wave,'frost')
    glass('echo',phase(u,.045),0,16,0,-13+5*wave,'frost')
    glass('ping',phase(u,-.04),1,19,0,0,'frost')
    width=25
  }else if(name==='agents'){
    for(const [x,y,d,delay] of [[0,-42,-4,.12],[-26,0,1,-.035],[26,0,1,.04]]){
      const visor=path(outline(box(-17,-29,34,22,7)),B)+stroke('M-7 -21V-15M7 -21V-15',W,5.5)
      glass('bot',phase(u,delay),d,16,x*(1+.23*wave),y-15*wave*delay, 'pearl',visor)
    }
  }else if(name==='folder'){
    glass('tab',phase(u,-.07),-16,9,0,0,'frost')
    glass('leaf',phase(u,.018),-2,5,0,-6*wave,'smoke','',0,false)
    glass('pocket',phase(u,.125),12,11,0,0,'pearl')
  }else if(name==='archive'){
    glass('bin',t,0,29,0,0,'pearl')
    layer(stroke('M-14 -33H14',B,9),t,14.5)
    glass('lid',phase(u,.085),0,34,0,-16*wave,'frost')
  }else if(name==='plug'){
    for(const i of [-1,1]) glass('pin',phase(u,.1+i*.047),0,12,19*i,11*wave,'frost','',0,false)
    glass('jack',t,0,18)
    glass('collar',phase(u,.045),1,22,0,5*wave,'frost','',0,false)
    width=27
  }else if(name==='panels'){
    glass('terminal',t,0,20,0,0,'pearl')
    layer(path(outline(box(-9,-71,53,61,7)),'@smoke',edge(W,1.8,.6)),t,10,5*wave)
    layer(stroke('M-38 -59H-23M-38 -44H-28',B,7),phase(u,.075),10,0,10*wave)
  }else if(name==='backpack'){
    glass('handle',phase(u,.105),0,8,0,9*wave,'frost','',0,false)
    glass('bag',t,-3,26,0,0,'pearl',stroke('M-14 -57H14',B,7))
    glass('pouch',phase(u,.08),16,14,0,3*wave,'frost',stroke('M-18 -26H10',B,5))
    width=40
  }else if(name==='divider'){
    for(const i of [-1,1]) for(const j of [0,1])
      glass('tile',phase(u,.04*i+.12*j),-2,14,i*(24+5*wave),-69*j,'smoke','',0,false)
    glass('rule',t,2,20,0,0,'frost')
  }else if(name==='shield'){
    glass('crest',t)
    layer(group(move(0,-52+8*wave,1-.28*pulse(phase(u,.12))),stroke('M-20 0L-6 14L21 -15',B,11)),t)
    width=30
  }
  const a=clamp(t), contact=1-Math.cos(a*Math.PI/2)
  const ground=group('matrix('+[A,H,-D,K,240+A*foot*contact,129+H*foot*contact].map(f).join(' ')+')',
    oval(21*a,-13*a,58+(width-41)*a,54-32*a,'@shade',.86)+
    oval(0,0,58+(width-50)*contact,42-30*a,'@shade')+
    oval(17,15, width*1.25,12,'@halo',.73*a)+
    path(`M${-width*.7} 10Q10 21 ${width+12} 12Q20 30 ${-width*.7} 10Z`,W,'filter="url(#soft)"',.63*a))
  return {face:'',canvas:group('translate(0 0)',ground+art,.16+.84*Math.sin(a*Math.PI/2))}
}

export default {
  name:"Cloud Crystal",
  idea:"A polished clear edge wraps a layer of milky glass that pools light at its foot.",
  moves:"The glass rolls upright from its lower edge as the smaller pieces lift and settle into it.",
  motion:{response:.86,damping:.73}, defs, plate, draw
}
