import { SHAPE } from "./frame.mjs";
import { f, arrive, mix, swell } from "./glass.mjs";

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
const blur = (id, svg) => `<g filter="url(#b${id})">${svg}</g>`;
const white = "on-accent";
const glass = grad("ground", [[0,"tertiary"],[.38,"button"],[.87,"sidebar-footer"]], .53,1)
  + grad("borderLight", [[0,"text"],[.36,"tertiary"],[.6,"button"],[1,"muted"]])
  + grad("edge", [[0,white],[.23,"text",.78],[.52,"muted",.5],[.74,white],[1,"text",.53]],.83,.68)
  + [white,"sidebar-footer","green"].map(c => radial(c,[[0,c],[1,c,0]])).join("")
  + [4,12,24].map(n => `<filter id="b${n}" x="-75%" y="-75%" width="250%" height="250%"><feGaussianBlur stdDeviation="${n}"/></filter>`).join("");
const ground = path(SHAPE,"@ground") + glow(135,275,652,510,white,.1);
const frame = rim(SHAPE,"sidebar-footer",21,.4) + rim(SHAPE,"@borderLight",16);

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

// Face coordinates are relative to the centre of the command line.
const prompt = [[-296,-184,40],[-194,-286,40],[70,0,59],[-194,286,40],[-296,184,40],[-130,0,27]];
const cursor = [[155,-209,33],[290,-209,33],[290,186,33],[155,186,33]];
const caret = outline(prompt), bar = outline(cursor);
const floor = "M90 579L483 379Q512 364 541 379L934 579V767L557 872Q512 889 467 872L90 767Z";
const defs = glass + clip("stage",floor) + clip("chevron",caret) + clip("beam",bar)
  + grad("silver", [[0,"text"],[.04,"muted"],[.15,"tertiary"],[.39,"muted"],[.49,"muted"],[.525,"tertiary"],[.57,"control-active"],[.71,"button"],[.92,"tertiary"],[1,"text"]],.057,.94)
  + grad("opal", [[0,white],[.23,"text",.87],[.48,"text",.77],[.7,white,.95],[.94,"text",.94],[1,"muted",.84]],.43,.88)
  + grad("mint", [[0,white],[.19,"green",.91],[.54,"green",.76],[.85,"prompt",.96],[.99,"green"]],.8,.72)
  + grad("cut", [[0,white],[.07,"green"],[.127,"cursor"],[.58,"sidebar-footer",.55],[.78,"cursor"],[1,"green"]],.066,1)
  + grad("floor", [[0,"tertiary",.33],[.44,"control-active",.25],[.64,"sidebar-footer",.6],[1,"button",.35]],.95,.25);

function prism(u, green) {
  const t = arrive(u,green ? .12 : 0), bend = Math.PI*t/2;
  const a=mix(.66,1,t), b=mix(.31,.112,t), c=-.68*Math.cos(bend), d=.32*Math.cos(bend)+Math.sin(bend);
  const x=mix(508,479,t), y=mix(590,518,t)-26*swell(u);
  const dx=65*Math.sin(bend), dy=46*Math.cos(bend)-37*Math.sin(bend);
  // Bring the extrusion into the coordinate system of the turning prism.
  const h=(dx*d-dy*c)/(a*d-b*c), k=(dy*a-dx*b)/(a*d-b*c);
  const front=green?bar:caret, id=green?"beam":"chevron";
  const shell=outline(green?cursor:prompt,h,k);
  const body=path(shell,green?"@cut":"@silver",.95,"@edge",3)
    +group(`translate(${h} ${k})`,rim(front,white,3,.4) + rim(front,green?"green":"text",9,.09))
    +path(front,green?"@mint":"@opal",.95)
    +inside(id,blur(12,rim(front,green?"cursor":"tertiary",30,.38))
      +blur(4,rim(front,white,12,.46))
      +(green ? glow(240,-14,99,281,"green",.94)+glow(188,183,163,66,white,.48)
          +glow(192,-61,64,351,white,.32)
        : glow(-96,134,212,98,white,.51)+glow(31,35,67,119,"green",.16))
      +group(`translate(${(t-1)*383} 0)`,path("M-58 -310H78L-252 310H-388Z M342 -310H437L107 310H12Z",white,.15)))
    +rim(front,"@edge",7,.98) + rim(front,white,3,.84);
  return group(`matrix(${a} ${b} ${c} ${d} ${x} ${y})`,body);
}
function draw(u) {
  const t=arrive(u), q=arrive(u,.12);
  return ground + glow(213,331,294,370,white,.085)
    +glow(716,569,319,420,"green",.29*q)
    +path("M90 767L467 872Q512 889 557 872L934 767V798L557 903Q512 920 467 903L90 798Z","@borderLight",.34)
    +path(floor,"@floor",1,"border-strong",1.3)
    +inside("stage",glow(366,746,271,99,"sidebar-footer",.97*t)
      +glow(744,725,289,152,"green",.67*q)
      +blur(12,group("matrix(1 .112 -.22 -.68 521 854)",path(bar,"green"),.57*q*q)
        +group("matrix(1 .112 -.22 -.68 536 975)",path(caret,white),.33*t*t))
      +group("rotate(-17 298 769)",glow(298,769,115,22,white,.45*t))
      +group("rotate(-9 705 733)",glow(705,733,188,28,"green",q*.92)+glow(656,733,104,10,white,q*.4)))
    +rim("M90 767L467 872Q512 889 557 872L934 767","@edge",3,.57)
    +blur(24,group(`matrix(.66 .31 -.68 .32 ${508-9*t} ${653-10*t})`,
      path(caret,"sidebar-footer",.86*(1-t)**2)+path(bar,"green",.72*(1-q)**2)))
    +prism(u,false)+prism(u,true)+frame;
}
function small(px) {
  const tiny=px<=16;
  return path(SHAPE,"@ground",1,"tertiary",28)
    +group(tiny?"scale(64)":"scale(32)",
      path(tiny?"M3 5L5 3L9 7V9L5 13L3 11L6 8Z":"M6 10L10 6L19 15V17L10 26L6 22L12 16Z","text")
      +path(tiny?"M10 5H13V11H10Z":"M21 10H26V24H21Z","green"));
}
export default {
  name: "Live Cursor",
  idea: "A glass prompt points to an illuminated insertion cursor, ready for the next command.",
  moves: "The prompt lifts off the glass floor and the cursor swings up just behind it.",
  motion: {response:.87,damping:.73}, defs, draw, small
};
