import { SHAPE } from "./frame.mjs";

// Keep the header's easing and carry through the spring overshoot.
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
  const pos = ([x,y], back) => (x+(back ? dx : 0))+" "+(y+(back ? dy : 0));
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
const slope = .48/.86;
const sheet = "M95 108L228 34Q240 27 252 34L385 108Q399 116 385 124L252 198Q240 205 228 198L95 124Q81 116 95 108Z";
const leading = "M88 116Q88 120 95 124L228 198Q240 205 252 198L385 124Q392 120 392 116";
const defs = clip("floor",sheet)
  + grad("night",[[0,"tertiary",.44],[.38,"surface-raised"],[.88,dark]],.34,1)
  + grad("outline",[[0,"text"],[.34,"tertiary"],[.56,"control-active"],[.88,"tertiary"],[1,"muted"]])
  + grad("sheen",[[0,W],[.3,"muted"],[.52,"tertiary"],[.83,"muted"],[1,"text"]],.94,.37)
  + grad("lip",[[0,"tertiary"],[.04,"muted"],[.47,"tertiary"],[.495,"muted"],[.526,"control-active"],[.92,"button"],[1,"tertiary"]],1,0)
  + grad("edge",[[0,W],[.28,"muted"],[.52,W],[.76,"muted"],[1,"text"]],1,0)
  + grad("slate",[[0,"muted",.63],[.32,"control-active",.72],[.72,"surface-raised",.86],[1,"tertiary",.41]],1,.26)
  + grad("wall",[[0,"text"],[.13,"muted"],[.24,"muted",.75],[.34,"muted"],[.43,"control-active"],[.56,"button",.78],[.83,"control-active",.87],[.97,"tertiary",.84],[1,"muted"]],.06,1)
  + grad("smoke",[[0,"muted",.38],[.36,"button",.59],[.64,"tertiary",.33],[1,"control-active",.72]],.76,.92)
  + grad("rim",[[0,W],[.19,"muted"],[.33,"text"],[.57,"muted"],[.82,"text"],[.96,"muted"],[1,"text"]],.26,1)
  + grad("milk",[[0,W],[.35,"text",.98],[.61,W,.84],[.95,"text"]],.55,.9)
  + grad("bevel",[[0,"text"],[.12,"muted"],[.42,"muted"],[.57,"tertiary"],[.82,"tertiary"],[1,"muted"]],.12,.93)
  + grad("jade",[[0,"green"],[.09,"prompt"],[.32,"cursor"],[.57,"prompt"],[.7,"cursor"],[.85,"cursor"],[1,"green"]],.2,.95)
  + grad("lit",[[0,"green"],[.34,"green"],[.62,"prompt"],[1,"green"]],.52,.88)
  + grad("mint",[[0,W],[.2,W,.92],[.53,"green"],[.77,W],[1,W,.88]],.12,1)
  + radial("spill",[[0,"green"],[.44,"prompt",.57],[1,"green",0]])
  + [W,dark,"green"].map(c=>radial(c,[[0,c],[1,c,0]])).join("")
  + [4,9,16].map(n=>`<filter id="b${n}" x="-75%" y="-75%" width="250%" height="250%"><feGaussianBlur stdDeviation="${n}"/></filter>`).join("");

const night = path(SHAPE,dark)+path(SHAPE,"@night")+glow(400,326,410,382,W,.07);
const grid = rim("M40 1L440 231M440 1L40 231M40 65L440 295M440 65L40 295",W,.92,.13)
  +`<path d="M106 126V260M374 126V260M240 200V320" stroke="${paint(W)}" stroke-dasharray="4 4" opacity=".16"/>`;
const dashes = `<path d="${sheet}" transform="translate(240 116) scale(.86) translate(-240 -116)" fill="none" stroke="${paint("text")}" stroke-width="1.1" stroke-dasharray="5 5" opacity=".29"/>`;

// The sheet and the hinge share C4's 480-unit drawing. The pane stands
// at (225,124), slightly left of the sheet centre to allow for its depth.
const full = {scale : 2.54, origin : 63, zoom : 1.34, depth : 17};
const dock = {scale : 2.6, origin : 60, zoom : 1.42, depth : 13};

function stack(u, big, tiny) {
  const {scale,origin} = big ? full : dock;
  const depth = tiny ? 13 : 10, gap = big ? 40 : 32;
  const wall = leading+`v${depth}q0 4 -7 8L252 ${198+depth}q-12 7 -24 0L95 ${124+depth}q-7 -4 -7 -8Z`;
  const layer = (i,opacity) => group(`translate(0 ${i*gap})`,
    path(wall,"@lip",.95,"@sheen",big ? .74 : 0)
    +path(sheet,"@slate",1,"@sheen",big ? 1.15 : tiny ? 3.2 : 2)
    +rim(leading,"@edge",big ? 1.6 : tiny ? 5.2 : 3.15),opacity);
  const t = Math.min(1,arrive(u,.1));
  return group(`translate(512 512) scale(${scale}) translate(-240 ${-origin})`,
    (big ? grid+layer(2,.46):"")+layer(1,big ? .77 : .68)+layer(0,1)+(big ? dashes : "")
    +inside("floor",
      group("rotate(29.17 232 120)",
        glow(232,127,116,29,dark,.94)+glow(232,121,90,10,dark,.95)
        +glow(293,82,51,big ? 17 : 20,"spill",(big ? .96 : 1)*t)
        +glow(193,141,50,21,W,.17*t)+glow(260,143,45,19,"green",.15*t))
      +glow(240,116,137,78,dark,.72*(1-t))));
}

// Use the header's coordinates for the hinge, and projected pixels for
// the face paths. Undo the slope of each path before rotating it.
function pose(u, big, lag, depth, offset) {
  const t = arrive(u,lag), swing = arrive(u);
  const c = Math.cos(t*Math.PI/2), s = Math.sin(t*Math.PI/2);
  const lift = swell(u,lag), tall = 1+.1*lift;
  const layout = big ? full : dock;
  const {scale,origin,zoom} = layout;
  const k = zoom*scale;
  const y = mix(46,offset,t), thickness = depth*(.45+.55*t);
  const z = thickness*(1-t)+7*lift+6*Math.max(0,u-1)**2;
  const lying = 113 + layout.depth*.45*zoom/2;
  const x0 = 512 - 15*scale*swing - k*.86*y;
  const y0 = 512 + scale*(mix(lying,124,swing)-origin) + k*(.48*y-z);
  // Invert the face transform on the projected thickness so outline()
  // can trace the silhouette in the same coordinates as the front face.
  const a = -.86*c*tall, b = (.48*c+s)*tall;
  const dx = k*thickness*.86*s, dy = k*thickness*(c-.48*s);
  const v = ((1-a*slope)*dy-slope*(1-b)*dx)/(b-a*slope);
  return {t, h : dx-a*v, v, tf:`matrix(${1-a*slope} ${slope*(1-b)} ${a} ${b} ${x0} ${y0})`};
}

const slab = (x,y,w,height,r) => [[x,y,r],[x+w,y+w*slope,r],
  [x+w,y+w*slope+height,r],[x,y+height,r]];
function glass(u,big,tiny) {
  const {t,tf,h,v} = pose(u,big,0,(big ? full : dock).depth,-6);
  const width = big ? 328 : 356, height = big ? 313 : 340;
  const pane = slab(-width/2,-height-width*slope/2,width,height,big ? 65 : 70);
  const face = outline(pane), shell = outline(pane,h,v);
  return group(tf,clip("glass",face)
    +group(`translate(${h} ${v})`,path(face,"tertiary",big ? .27 : .2,"text",big ? 4 : 6))
    +`<path d="${shell+face}" fill-rule="evenodd" fill="url(#wall)" opacity=".92"/>`
    +rim(shell,"@sheen",big ? 3.5 : tiny ? 10 : 7,big ? .7 : .84)
    +path(face,"@smoke")
    +inside("glass",blur(16,rim(face,"text",30,.43))
      +group(`translate(${330*(t-1)} 0)`,path("M-54 -442H155L-148 124H-357Z",W,.15))
      +glow(-177,-345,116,210,W,.2)+glow(165,32,89,149,W,.16)
      +glow(152,6,74,78,"green",.17*t))
    +rim(face,"@rim",big ? 6 : tiny ? 15 : 10));
}

// Screen-space cuts keep the lower arm from widening under shear.
const arrow = [[-123,-302,14],[-80,-337,14],[22,-211,21],[-83,-130,14],[-116,-173,14],[-56,-219,10]];
const bold = [[-123,-319,15],[-73,-361,15],[49,-222,21],[-80,-129,15],[-118,-181,15],[-46,-233,10]];
function prompt(u,big,tiny,cursor) {
  const {t,tf,h,v} = pose(u,big,cursor ? .17 : .1,big ? 6 : 5,big ? 1 : 2);
  const q = arrive(u,.25);
  const bar = big ? slab(9,-91,52+61*q,51,26) : slab(12,tiny ? -128 : -122,65+71*q,66,33);
  const pts = cursor ? bar : (big ? arrow : bold);
  const face = outline(pts), shell = outline(pts,h,v), id = cursor ? "bar" : "arrow";
  const weight = cursor ? (big ? 4.3 : tiny ? 11 : 7) : (big ? 5 : tiny ? 18 : 11);
  const inner = cursor
    ? blur(9,rim(face,"cursor",20,.6)) + blur(4,rim(face,W,7,.7))
    : blur(9,rim(face,"tertiary",24,.5)) + blur(4,rim(face,W,10,.88));
  const shine = group(`translate(${315*(t-1)} 0)`,
    path("M5 -450H104L-198 110H-297Z M213 -450H279L-23 110H-89Z",W,cursor ? (big ? .19 : .08) : .34));
  return group(tf,clip(id,face)
    +group(`translate(${h+4} ${v+14})`,blur(9,path(face,dark,.75)))
    +path(shell,cursor ? "@jade" : "@bevel",1,cursor ? "@mint" : "@sheen",big ? 2.6 : 3)
    +path(face,cursor ? "@lit" : "@milk")
    +inside(id,(big ? inner : "")+shine)
    +rim(face,cursor ? "@mint" : W,weight));
}

function draw(u,px=1024) {
  const big = px > 200, tiny = px <= 64, fade = Math.min(1,u/.45);
  return night+stack(u,big,tiny)
    +group("translate(0 0)",glass(u,big,tiny)+prompt(u,big,tiny,false)+prompt(u,big,tiny,true),
      .42+.58*fade**3*(10-15*fade+6*fade**2))
    +rim(SHAPE,"@outline",big ? 12 : tiny ? 30 : 20);
}

function small(px) {
  const tiny = px <= 16;
  return night+group(tiny ? "scale(64)" : "scale(32)",tiny ?
    path("M4 4H6V5H7V6H8V7H9V8H8V9H7V10H6V11H4V9H5V8H6V7H5V6H4Z",W)
    +path("M9 9H13V11H9Z","green")+path("M2 12H14V13H2Z","muted")
    : rim("M8.25 9L15 15L8.25 21",W,3.65)
    +`<rect x="17" y="19" width="8" height="3" rx=".75" fill="${paint("green")}"/>`
    +rim("M3 22L16 28.5L29 22","@edge",1.4))
    +rim(SHAPE,"@outline",tiny ? 40 : 28);
}

export default {
  name : "Sunk",
  idea : "A milky chevron and a green glass cursor glow above a stack of smoked glass.",
  moves : "The pane swings up, the chevron follows and the cursor stretches along the glass.",
  motion:{response : .92,damping : .76}, defs, draw, small
};
