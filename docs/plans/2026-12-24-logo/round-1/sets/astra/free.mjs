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
const glass = grad("ground", [[0,"tertiary"],[.29,"control-active"],[.81,"sidebar-footer"]], .53,1)
  + grad("borderLight", [[0,"text"],[.36,"tertiary"],[.6,"button"],[1,"muted"]])
  + grad("edge", [[0,white],[.23,"text",.78],[.52,"muted",.5],[.74,white],[1,"text",.53]],.83,.68)
  + [white,"sidebar-footer","accent"].map(c => radial(c,[[0,c],[1,c,0]])).join("")
  + [4,12].map(n => `<filter id="b${n}" x="-75%" y="-75%" width="250%" height="250%"><feGaussianBlur stdDeviation="${n}"/></filter>`).join("");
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

const plate = [[-216,-188,144],[216,-188,144],[216,188,144],[-216,188,144]];
const face = outline(plate);
const eyes = [-83,83].map(x => `M${x-46} -43a46 46 0 0 1 92 0v85a46 46 0 0 1 -92 0Z`).join("");
const defs = glass + clip("panel",face) + clip("eyes",eyes)
  + grad("frost", [[0,white],[.22,"text",.92],[.58,white,.96],[.87,"text",.9],[1,"muted",.8]],.73,.91)
  + grad("haze", [[0,"text",.85],[.44,"control-active",.73],[1,"field",.78]])
  + grad("light", [[0,white],[.34,"accent"],[.56,"accent",.83],[.87,"accent",.86],[1,"accent"]],.62,.92)
  + grad("wall0", [[0,"muted"],[.11,"tertiary"],[.24,"control-active"],[.85,"tertiary",.68],[1,"muted"]],.06,1)
  + grad("wall1", [[0,"text"],[.14,"accent"],[.4,"button"],[.66,"surface"],[.92,"accent"],[1,white]],0,1)
  + grad("wall2", [[0,white],[.09,"text"],[.23,"tertiary"],[.39,"control-active",.74],[.78,"field",.63],[.92,"muted"],[1,"text"]],.04,1)
  + grad("lens", [[0,"sidebar-footer"],[.7,"surface"],[1,"control-active"]],.32,1);

function panel(i,u) {
  const lag=(2-i)*.04, t=arrive(u,lag), angle=t*Math.PI/2;
  const a=mix(.82,1,t), b=mix(.43,.462,t), c=-.81*Math.cos(angle), d=.44*Math.cos(angle)+Math.sin(angle);
  // The gaps open as the stack turns about its middle pane.
  const x=mix(512,491,t)+(1-i)*114*Math.sin(angle);
  const y=mix(526,522,t)+(i-1)*(67*Math.sin(angle)-53*Math.cos(angle))-39*swell(u,lag);
  const dx=46*Math.sin(angle), dy=44*Math.cos(angle)-26*Math.sin(angle);
  // Bring the extrusion into the coordinate system of the turning pane.
  const h=(dx*d-dy*c)/(a*d-b*c), k=(dy*a-dx*b)/(a*d-b*c);
  const shell=outline(plate,h,k);
  const gleam=group(`translate(${(t-1)*330} 0)`,path("M-48 -250H103L-116 250H-267Z M245 -250H282L63 250H26Z",white,.115));
  const windows=path(eyes,"@lens",1,white,5)
    +inside("eyes",group(`translate(${h*.35} ${k*.35})`,rim(eyes,"muted",8,.17)));
  const body = path(shell,"@wall"+i,.95,"@edge",3)
    +group(`translate(${h} ${k})`,rim(face,white,3,.43))
    +path(face,["@haze","@light","@frost"][i])
    +inside("panel",blur(12,rim(face,i===2?"tertiary":"sidebar-footer",27,.55))
      +blur(4,rim(face,white,16,.47)) + (i===2?windows:"")
      + gleam + glow(-177,-141,159,121,white,.47)
      + (i===2 ? glow(239,24,101,255,"accent",.22) : ""))
    +rim(face,"@edge",7) + rim(face,white,2,.81);
  return group(`matrix(${a} ${b} ${c} ${d} ${x} ${y})`,body);
}
function draw(u) {
  const t=arrive(u);
  const pool=group(`rotate(${-19*t} 540 813)`,
    glow(540,813,276,51,white,.25) + glow(654,817,232,98,"accent",.35)
    + glow(509,828,118,16,white,.29), .2+.74*t);
  return ground + glow(556+163*t,563-35*t,462,407,"accent",.19)
    + glow(445,792,339,85,"sidebar-footer",1) + pool
    + panel(0,u) + glow(512+168*t,545,270,240,"accent",.38)
    + panel(1,u) + glow(498,597,213,268,"sidebar-footer",.68)
    + panel(2,u) + frame;
}
function small(px) {
  const tiny=px<=16;
  return path(SHAPE,"@ground",1,"tertiary",28)
    +group(tiny?"scale(64)":"scale(32)",
      path(tiny?"M6 4Q6 2 9 3L12 4Q14 5 14 7V9Q14 11 12 11L10 12Z":"M12 8Q12 4 16 6L25 9Q28 10 28 14V19Q28 22 24 22L20 24Z","muted")
      +path(tiny?"M4 5Q5 3 7 4L11 6Q12 6 12 8V10Q12 12 10 12L9 13Z":"M9 10Q9 6 13 8L21 11Q24 12 24 16V21Q24 25 20 24L18 26Z","accent")
      +path(tiny?"M3 7Q3 4 5 5L8 6Q10 7 10 9V12Q10 14 8 13L5 12Q3 11 3 10Z":"M5 13Q5 9 9 10L17 13Q20 14 20 18V23Q20 27 16 26L8 23Q5 22 5 18Z","text")
      +path(tiny?"M4 7H6V10H4Z M7 8H9V11H7Z":"M8 15Q8 13 10 14Q11 14 11 16V19Q11 21 9 20Q8 20 8 18Z M14 18Q14 16 16 17Q17 17 17 19V22Q17 24 15 23Q14 23 14 21Z","field"));
}
export default {
  name: "Operator Stack",
  idea: "The Operator looks out from the first of three glass panes, one face for a team of agents.",
  moves: "The panes tip upright and slide apart as the Operator comes forward.",
  motion: {response:.91,damping:.73}, defs, draw, small
};
