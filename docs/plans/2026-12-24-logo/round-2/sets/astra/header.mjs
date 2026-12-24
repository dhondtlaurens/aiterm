import { SHAPE } from "./frame.mjs";

// Keep the header's easing and carry through the spring overshoot.
const f = n => String(+n.toFixed(2));
const mix = (a,b,t) => a + (b-a)*t;
const FROM = .08, CARRY = 1.5;
const progress = (u,late) => Math.max(0, Math.min(1, (u-FROM-late)/(1-FROM-late)));
function arrive(u,late=0) {
  if (u >= 1) {
    const e = u-1;
    return 1 + CARRY*e*Math.exp(-((e/.12)**2));
  }
  const r = progress(u,late), s = CARRY*(1-FROM-late);
  return r**3 * (10 - 15*r + 6*r*r + s*(-4 + 7*r - 3*r*r));
}
function swell(u,late=0) {
  const r = progress(u,late);
  return 16*r*r*(1-r)**2;
}

const paint = c => c === "none" ? c : c.startsWith("@") ? `url(#${c.slice(1)})` : `var(--${c})`;
const path = (d, c, opacity = 1, stroke = "none", w = 1) =>
  `<path d="${d}" fill="${paint(c)}" opacity="${opacity}" stroke="${paint(stroke)}" stroke-width="${w}" stroke-linejoin="round"/>`;
const rim = (d, c, width, opacity = 1) => path(d, "none", opacity, c, width);
const stops = ss => ss.map(([n,c,o=1]) => `<stop offset="${n}" stop-color="${paint(c)}" stop-opacity="${o}"/>`).join("");
const grad = (id, ss, x=1, y=1) => `<linearGradient id="${id}" x2="${x}" y2="${y}">${stops(ss)}</linearGradient>`;
const radial = (id, ss) => `<radialGradient id="${id}">${stops(ss)}</radialGradient>`;
const group = (tf, body, o=1) => `<g transform="${tf}" opacity="${o}">${body}</g>`;
const glow = (x,y,w,h,c,o) => `<ellipse cx="${x}" cy="${y}" rx="${w}" ry="${h}" fill="${paint('@'+c)}" opacity="${o}"/>`;
const clip = (id, d) => `<clipPath id="${id}"><path d="${d}"/></clipPath>`;
const inside = (id, svg) => `<g clip-path="url(#${id})">${svg}</g>`;
const blur = (id, svg, opacity=1) => `<g opacity="${opacity}" filter="url(#b${id})">${svg}</g>`;

// Trace a rounded polygon. Switch between its near and far edges where
// the tangent to a corner lines up with the projected thickness (dx, dy).
function outline(points, dx=0, dy=0) {
  const pos = ([x,y], back) => f(x+(back?dx:0))+" "+f(y+(back?dy:0));
  const blend = (p,q,t) => [mix(p[0],q[0],t),mix(p[1],q[1],t)];
  const far = (a,b) => (b[0]-a[0])*dy-(b[1]-a[1])*dx;
  let d = "";
  points.forEach((v,i) => {
    const cut = j => {
      const q = points[(i+j+points.length)%points.length];
      return blend(v,q,Math.min(.5,v[2]/Math.hypot(q[0]-v[0],q[1]-v[1])));
    };
    const a=cut(-1), b=cut(1), s=far(a,v), e=far(v,b);
    d += (i ? "L" : "M") + pos(a,s<0);
    if ((s<0) === (e<0)) d += "Q"+pos(v,s<0)+" "+pos(b,e<0);
    else {
      const t=s/(s-e), l=blend(a,v,t), r=blend(v,b,t), m=blend(l,r,t);
      d += "Q"+pos(l,s<0)+" "+pos(m,s<0)+"L"+pos(m,e<0)+"Q"+pos(r,e<0)+" "+pos(b,e<0);
    }
  });
  return d+"Z";
}

const W = "on-accent", dark = "sidebar-footer";
const pane = [[-201,-258.5,73],[201,-57.5,73],[201,258.5,73],[-201,57.5,73]];
// Cut the two arms in screen space so the pane's shear doesn't fatten the lower arm.
const arrow = [[-149,-143,15],[-101,-185,15],[24,-55,23],[-106,54,15],[-149,9,15],[-72,-58,11]];
const windowD = outline(pane), arrowD = outline(arrow);
const diamond = "M167 539L474 385Q512 366 550 385L857 539Q895 558 857 577L550 731Q512 750 474 731L167 577Q129 558 167 539Z";
const leading = "M148 558Q148 567.5 167 577L474 731Q512 750 550 731L857 577Q876 567.5 876 558";
const defs = clip("glass",windowD)+clip("arrow",arrowD)+clip("floor",diamond)
  + grad("night",[[0,"tertiary",.44],[.38,"surface-raised"],[.88,dark]],.34,1)
  + grad("outline",[[0,"text"],[.34,"tertiary"],[.56,"control-active"],[.88,"tertiary"],[1,"muted"]])
  + grad("sheen",[[0,W],[.3,"muted"],[.52,"tertiary"],[.83,"muted"],[1,"text"]],.94,.37)
  + grad("lip",[[0,"tertiary"],[.04,"muted"],[.47,"tertiary"],[.495,"muted"],[.526,"control-active"],[.92,"button"],[1,"tertiary"]],1,0)
  + grad("edge",[[0,W],[.28,"muted"],[.52,W],[.76,"muted"],[1,"text"]],1,0)
  + grad("slate",[[0,"muted",.63],[.32,"control-active",.72],[.72,"surface-raised",.86],[1,"tertiary",.41]],1,.26)
  + grad("wall",[[0,"text"],[.12,"muted"],[.32,"muted"],[.4,"control-active"],[.52,"button"],[.83,"control-active"],[1,"muted"]],.05,1)
  + grad("smoke",[[0,"muted",.38],[.36,"button",.67],[.64,"tertiary",.37],[1,"control-active",.72]],.76,.92)
  + grad("rim",[[0,W],[.19,"muted"],[.33,"text"],[.57,"muted"],[.8,"text"],[1,"muted"]],.26,1)
  + grad("milk",[[0,W],[.35,"text",.98],[.61,W,.84],[.95,"text"]],.55,.9)
  + grad("bevel",[[0,"text"],[.12,"muted"],[.42,"muted"],[.57,"tertiary"],[.82,"tertiary"],[1,"muted"]],.12,.93)
  + [W,dark].map(c=>radial(c,[[0,c],[1,c,0]])).join("")
  + [4,9,16].map(n=>`<filter id="b${n}" x="-75%" y="-75%" width="250%" height="250%"><feGaussianBlur stdDeviation="${n}"/></filter>`).join("");

function base(px) {
  return path(SHAPE,dark)+path(SHAPE,"@night")+glow(728,352,382,383,W,.04)
    + (px>=256 ? rim("M72 583L952 143 M952 583L72 143 M72 533L952 973 M952 533L72 973","muted",2,.2)
      +`<path d="M148 296V766M876 296V766M512 90V942" stroke="var(--muted)" stroke-dasharray="9 13" stroke-width="2.5" opacity=".21"/>`
      +rim("M136 558h24M148 546v24M864 558h24M876 546v24M136 740h24M148 728v24M864 740h24M876 728v24","muted",3,.56) : "");
}

function stack(px) {
  // At 64 px two deeper sheets leave room for a dark gap between rims.
  const fine = px >= 256, depth = px <= 64 ? 34 : 22;
  const wall=leading+`v${depth}q0 9.5 -19 19l-307 154q-38 19 -76 0L167 ${577+depth}Q148 ${567.5+depth} 148 ${558+depth}Z`;
  const sheet=(i)=>group(`translate(0 ${i*(px<=64?86:56)})`,
    path(wall,"@lip",.95,"@sheen",fine?1.8:0)
    +path(diamond,"@slate",1,"@sheen",fine?3:px<=64?8:5)
    +(i===0&&px>=512 ? `<path d="${diamond}" transform="translate(512 558) scale(.86) translate(-512 -558)" fill="none" stroke="var(--text)" stroke-width="3" stroke-dasharray="12 10" opacity=".26"/>`:"")
    +rim(leading,"@edge",fine?4:px<=64?15:8),
    [1, .73, .42][i]);
  return (px <= 64 ? "" : sheet(2))+sheet(1)+sheet(0);
}

// Coordinates describe the projected faces at rest. Take out their
// downward slope before turning them about the horizontal glass edge.
function pose(u,lag,depth,offset) {
  const t=arrive(u,lag), s=Math.sin(t*Math.PI/2), c=Math.cos(t*Math.PI/2);
  const k=mix(.82,1,t), a=-.86*c, b=.43*c+s;
  const dx=depth*.86*s, dy=depth*(c-.43*s);
  const x=mix(512,487,t)-offset*.86*s, y=mix(513,407,t)-47*swell(u,lag)-offset*(c-.43*s);
  // Express the projected thickness in face coordinates for outline().
  return {t, tf:`matrix(${k*(1-a/2)} ${k*(.5-b/2)} ${k*a} ${k*b} ${x} ${y})`,
    h:(dx*b-dy*a)/(.86*c+s), v:(dy*(1-a/2)-dx*(.5-b/2))/(.86*c+s)};
}

function glass(u,px) {
  const {t,tf,h,v}=pose(u,0,45,0), shell=outline(pane,h,v);
  const fine=px>=256;
  return group(tf,
    group(`translate(${h} ${v})`,path(windowD,"tertiary",.29,"text",4))
    +`<path d="${shell+windowD}" fill-rule="evenodd" fill="url(#wall)" opacity=".91"/>`
    +rim(shell,"@sheen",fine?3.5:px<=64?10:7,.65)
    +path(windowD,"@smoke")
    +inside("glass",blur(16,rim(windowD,"text",29,.43))
      +group(`translate(${330*(t-1)} 0)`,path("M-62 -310H169L-174 312H-405Z",W,.15))
      +glow(-220,-204,124,214,W,.19)
      +glow(184,210,89,167,W,.16))
    +rim(windowD,"@rim",fine?6:px<=64?16:10));
}

function milk(u,px,cursor) {
  const fine=px>=256, depth=fine?18:10;
  const {t,tf,h,v} = pose(u, cursor ? .16 : .092, depth, depth+1);
  const length=55+83*arrive(u,.45);
  const pts=cursor ? [[29,46,29],[29+length,46+length/2,29],[29+length,102+length/2,29],[29,102,29]] : arrow;
  const face=outline(pts), shell=outline(pts,h,v);
  const id=cursor?"cursor":"arrow";
  return group(tf,(cursor?clip(id,face):"")
    +group(`translate(${h+4} ${v+13})`,blur(9,path(face,dark,.72)))
    +path(shell,"@bevel",1,"@sheen",fine?2.5:3)
    +path(face,"@milk")
    +inside(id,(fine?blur(9,rim(face,"tertiary",24,.52))+blur(4,rim(face,W,10,.88)):"")
      +group(`translate(${315*(t-1)} 0)`,path("M-48 -300H70L-259 310H-377Z M230 -300H302L-27 310H-99Z",W,.34)))
    +rim(face,W,fine?5:px<=64?19:12));
}

function draw(u,px=1024) {
  const t=arrive(u);
  const zoom = px <= 64 ? 1.09 : px <= 128 ? 1.045 : 1;
  const down = px <= 64 ? 18 : px <= 128 ? 6 : 0;
  return base(px)+group(`translate(0 ${down})`,stack(px)
    +inside("floor",group("rotate(26.56 487 565)",glow(487,600,344,75,dark,1)
      +glow(487,571,253,29,dark,1)+glow(655,548,166,45,W,.48*t)
      +glow(365,622,99,64,W,.095*t)+glow(559,641,133,66,W,.17*t))
      +blur(16,group(`matrix(1.172 .234 -.705 .353 512 ${557+10*t})`,path(windowD,dark,.72)),(1-t)**2)))
    +group(`translate(541 401) scale(${zoom}) translate(-541 -401)`,
      glass(u,px)+milk(u,px,false)+milk(u,px,true))
    +rim(SHAPE,"@outline",px>=256?11:px<=64?32:21);
}

// Draw the smallest sizes directly on each pixel grid.
function small(px) {
  const tiny=px<=16;
  return path(SHAPE,dark)+path(SHAPE,"@night",1,"tertiary",30)
    +group(tiny?"scale(64)":"scale(32)",tiny ?
      path("M3 10L8 13L13 10V11L8 14L3 11Z","muted",.82)
      +path("M3 3H5L12 5Q13 5 13 6V12L3 10Z","control-active")
      +path("M6 3L13 5V6L7 4Z","tertiary")
      +path("M3 5L5 3L9 7L5 11L3 9L6 7Z M9 9H13V11H9Z",W)
      :path("M4 19L16 13L28 19L16 25Z","tertiary",.68)
      +path("M4 21L16 26L28 21V23L16 28L4 23Z","muted")
      +path("M6 8Q6 3 10 5L23 10Q26 11 26 14V20Q26 25 22 23L8 19Q6 18 6 15Z","button",1,"muted",1)
      +path("M8 9L10 7L16 12L10 17L8 15L12 12Z M17 14L23 16V19L17 17Z",W));
}
export default {
  name:"Silver Stack",
  idea:"I enlarged the smoked pane and balanced the chevron’s arms to keep the prompt clear at Dock sizes.",
  moves:"The pane swings up from the top sheet, the chevron follows and the cursor extends along the glass.",
  motion:{response:.92,damping:.76}, defs, draw, small
};
