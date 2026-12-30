// The status icon from desktop.blood as a small ray-marched solid. No library:
// one fragment shader, drawn only while visible. The flat SVG stays without WebGL.
(() => {
const box = document.getElementById("tape"), canvas = box.querySelector("canvas");
const label = document.getElementById("state"), dot = document.getElementById("dot");
const captions = { idle: label.textContent, ...label.dataset };
const calm = matchMedia("(prefers-reduced-motion: reduce)");

const DARK = [.014,.018,.032], RED = [.8,.008,.024], BLUE = [.004,.1,.8], GREEN = [.008,.125,.035];
const states = {
  idle:       { color: DARK, css: "#8d95a5", wait: 2.5, next: "recording" },
  recording:  { color: RED,  css: "#e5342f", wait: 6,   next: "paused" },
  paused:     { color: RED,  css: "#e5342f", wait: 3,   next: "processing" },
  processing: { color: BLUE, css: "#2f7df0", wait: 6,   next: "ready" },
  ready:      { color: GREEN, css: "#1f8a46", wait: 4,   next: "recording" },
};
let state = "idle", since = 0, seconds = 0, auto = !calm.matches;
let color = [...DARK], reels = 0, speed = 0, bars = 0, yaw = -.5, pitch = .16, turn = 0;
let dragX = 0, dragY = 0, held = null;

function caption() {
  const time = `${String(Math.floor(seconds / 60)).padStart(2, "0")}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
  const text = { idle: captions.idle, recording: `${captions.recording} ${time}`, paused: `${captions.paused} ${time}`,
    processing: [captions.saving, captions.transcribing, captions.summarizing][Math.min(2, Math.floor(since / 2))],
    ready: captions.ready }[state];
  if (label.textContent !== text) label.textContent = text;
}
function enter(name) {
  if (name === "recording" && state !== "paused") seconds = 0;
  // Leave a spin at the nearest whole turn, facing the viewer.
  if (state === "processing" && name !== "processing") turn = Math.ceil(turn / (2 * Math.PI)) * 2 * Math.PI;
  state = name; since = 0;
  dot.style.background = states[name].css;
  caption();
}

const vertex = "attribute vec2 p; void main(){ gl_Position = vec4(p,0.,1.); }";
const fragment = `precision highp float;
uniform vec2 size; uniform vec2 pose; uniform vec3 accent; uniform float reel, bars, wound;
mat2 rot(float a){ float c=cos(a), s=sin(a); return mat2(c,-s,s,c); }
float rect(vec2 p, vec2 b, float r){ vec2 q=abs(p)-b+r; return length(max(q,0.))+min(max(q.x,q.y),0.)-r; }
float solid(float d, float z, float h, float r){ vec2 q=vec2(d,abs(z)-h)+r; return min(max(q.x,q.y),0.)+length(max(q,0.))-r; }
float capsule(vec2 p, vec2 b, float r){ return length(p-b*clamp(dot(p,b)/dot(b,b),0.,1.))-r; }
vec2 near(vec2 a, vec2 b){ return a.x<b.x ? a : b; }
// x is the distance, y is the material: 0 shell, 1 accent, 2 bright detail,
// 3 tape along the open edge, 4 tape wound on a reel.
vec2 map(vec3 p){
  // Both sides carry the same face, like a real cassette.
  float face=p.z<0. ? -1. : 1.; vec2 f=vec2(p.x*face,p.y); float z=abs(p.z);
  float window=rect(f-vec2(0.,.06),vec2(1.05,.49),.33);
  float lip=rect(f-vec2(0.,-.66),vec2(.7,.145),.1);
  float shell=solid(rect(p.xy,vec2(1.3,.8),.28),p.z,.2,.055);
  shell=max(shell,-solid(window,z-.2,.075,.02));
  // The two halves of the shell meet in a thin seam.
  shell=max(shell,-solid(abs(rect(p.xy,vec2(1.3,.8),.28))-.012,p.z,.004,.001));
  float x=abs(p.x);
  if(p.y<-.45){
    // The edge a tape head reaches into: one wide opening and two narrow ones.
    float gap=min(rect(vec2(p.x,p.y+.8),vec2(.27,.15),.03),rect(vec2(x-.56,p.y+.8),vec2(.15,.13),.03));
    gap=min(gap,rect(vec2(x-.86,p.y+.8),vec2(.07,.1),.03));
    shell=max(shell,-solid(gap,p.z,.118,.01));
  } else if(p.y>.6) shell=max(shell,-solid(rect(vec2(x-.98,p.y-.8),vec2(.085,.05),.01),p.z-.05,.07,.006));
  vec2 m=vec2(shell,0.);
  if(p.y<-.45){
    m=near(m,vec2(solid(rect(vec2(p.x,p.y+.752),vec2(1.,.007),.006),p.z,.098,.004),3.));
    m=near(m,vec2(solid(length(vec2(x-.56,p.y+.69))-.055,p.z,.108,.01),2.));
  }
  m=near(m,vec2(solid(window+.004,p.z,.13,.01),1.));
  m=near(m,vec2(solid(max(lip,-p.y-.79),z-.2,.035,.018),1.));
  vec2 holes=vec2(abs(f.x)-.415,f.y+.655);
  m=near(m,vec2(solid(length(holes)-.055,z-.22,.026,.01),2.));
  float side=f.x<0. ? -1. : 1.;
  vec2 c=rot(-reel*(side<0. ? 1. : 1.11)*face)*(f-vec2(.59*side,.06));
  // Tape leaves the left reel and gathers on the right one.
  float pack=mix(.335,.5,p.x<0. ? 1.-wound : wound);
  m=near(m,vec2(solid(max(length(c)-pack,window+.02),z-.13,.045,.01),4.));
  float spokes=min(capsule(c,vec2(0.,.205),.056),min(capsule(c,vec2(.1775,-.1025),.056),capsule(c,vec2(-.1775,-.1025),.056)));
  float disc=max(solid(length(c)-.31,z-.13,.075,.022),-solid(spokes,z-.205,.05,.012));
  m=near(m,vec2(disc,0.));
  m=near(m,vec2(solid(max(spokes,length(c)-.3),z-.13,.034,.004),1.));
  vec2 b=vec2(abs(f.x)-.125,f.y-.075);
  m=near(m,vec2(solid(rect(b,vec2(.075,.275*bars+.001),.04*bars),z-.13,.07*bars,.012*bars)+(1.-bars)*.08,2.));
  return m;
}
vec3 normal(vec3 p){ vec2 e=vec2(.0012,-.0012);
  return normalize(e.xyy*map(p+e.xyy).x+e.yyx*map(p+e.yyx).x+e.yxy*map(p+e.yxy).x+e.xxx*map(p+e.xxx).x); }
float shade(vec3 p, vec3 l){ float k=1., t=.03;
  for(int i=0;i<18;i++){ float d=map(p+l*t).x; k=min(k,11.*d/t); t+=clamp(d,.02,.12); if(k<.02||t>1.6) break; }
  return clamp(k,0.,1.); }
// A studio with one long soft box above and a dim one on the left.
float studio(vec3 r){ return smoothstep(.45,.75,r.y)*smoothstep(1.,.2,abs(r.x))*.9+smoothstep(.72,.95,-r.x)*.35; }
void main(){
  vec2 uv=(2.*gl_FragCoord.xy-size)/size.y;
  mat3 turn=mat3(1.,0.,0.,0.,cos(pose.y),-sin(pose.y),0.,sin(pose.y),cos(pose.y))*mat3(cos(pose.x),0.,sin(pose.x),0.,1.,0.,-sin(pose.x),0.,cos(pose.x));
  vec3 eye=vec3(0.,0.,6.4)*turn, ray=normalize(vec3(uv*1.42,-6.4))*turn;
  // Skip everything outside the bounding box.
  vec3 s=1./ray, a=(-vec3(1.34,.84,.26)-eye)*s, b=(vec3(1.34,.84,.26)-eye)*s;
  vec3 lo=min(a,b), hi=max(a,b); float t=max(max(lo.x,lo.y),lo.z), end=min(min(hi.x,hi.y),hi.z);
  if(t>end){ gl_FragColor=vec4(0.); return; }
  float pixel=2.84/size.y, edge=1e3, hit=0.; vec2 m;
  for(int i=0;i<72;i++){ m=map(eye+ray*t); edge=min(edge,m.x); if(m.x<.0009){ hit=1.; break; } t+=m.x*.9; if(t>end) break; }
  if(hit<.5){ gl_FragColor=vec4(0.); return; }
  vec3 p=eye+ray*t, n=normal(p), key=normalize(vec3(-.45,.85,.9))*turn, fill=normalize(vec3(.9,.1,.7))*turn;
  vec3 r=reflect(ray,n), world=turn*r;
  float ao=clamp(.35+.65*min(map(p+n*.05).x/.05,1.)*(.5+.5*min(map(p+n*.14).x/.14,1.)),0.,1.);
  float direct=max(dot(n,key),0.)*shade(p+n*.004,key), soft=max(dot(n,fill),0.);
  float rim=pow(1.-max(dot(n,-ray),0.),4.);
  vec3 base=m.y<.5 ? vec3(.86,.865,.88) : m.y<1.5 ? accent : m.y<2.5 ? vec3(.97) : vec3(.05,.03,.022);
  // Faint streaks make the running tape visible.
  if(m.y>2.5&&m.y<3.5) base+=vec3(.12,.08,.06)*smoothstep(.55,1.,sin((p.x-reel*.31)*26.)*sin((p.x-reel*.31)*9.+1.));
  if(m.y>3.5){ float side=p.x<0. ? -.59 : .59; base=accent*.3+.012*sin(length(p.xy-vec2(side,.06))*420.)*accent; }
  vec3 light=vec3(1.,.975,.94)*direct*.86+vec3(.72,.82,1.)*soft*.2+vec3(.3,.33,.4)*ao;
  float gloss=m.y<.5 ? .07 : m.y<1.5 ? .11 : m.y<2.5 ? .05 : m.y<3.5 ? .5 : .06;
  vec3 c=base*light*mix(.72,1.,ao)+studio(world)*gloss*ao+rim*.16*ao;
  if(m.y>.5&&m.y<1.5) c+=accent*.28;
  c=c/(1.+max(max(c.r,max(c.g,c.b))-.92,0.));
  gl_FragColor=vec4(pow(c,vec3(.4545)),1.);
}`;

const gl = canvas.getContext("webgl", { alpha: true, antialias: false, powerPreference: "low-power" });
let uniforms = null;
function build() {
  const program = gl.createProgram();
  for (const [kind, text] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
    const shader = gl.createShader(kind);
    gl.shaderSource(shader, text); gl.compileShader(shader); gl.attachShader(program, shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) { console.warn("Tape: flat cassette", gl.getProgramInfoLog(program)); return false; }
  gl.useProgram(program);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1,3,-1,-1,3]), gl.STATIC_DRAW);
  gl.enableVertexAttribArray(gl.getAttribLocation(program, "p"));
  gl.vertexAttribPointer(gl.getAttribLocation(program, "p"), 2, gl.FLOAT, false, 0, 0);
  uniforms = Object.fromEntries(["size","pose","accent","reel","bars","wound"].map(n => [n, gl.getUniformLocation(program, n)]));
  return true;
}
const solid = Boolean(gl) && build();
if (solid) box.classList.add("solid");

function draw() {
  // Supersampled on ordinary screens: edges are smoothed by the browser's scaling.
  const scale = Math.max(devicePixelRatio, 2) * quality;
  const w = Math.round(canvas.clientWidth * scale), h = Math.round(canvas.clientHeight * scale);
  if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
  gl.viewport(0, 0, w, h);
  gl.uniform2f(uniforms.size, w, h); gl.uniform2f(uniforms.pose, yaw + dragX, pitch + dragY);
  gl.uniform3fv(uniforms.accent, color); gl.uniform1f(uniforms.reel, reels); gl.uniform1f(uniforms.bars, bars);
  gl.uniform1f(uniforms.wound, .5 - .4 * Math.cos(reels * .035));
  gl.drawArrays(gl.TRIANGLES, 0, 3);
}

let visible = true, last = 0, clock = 0, slow = 0, quality = 1, frame = 0;
function step(now) {
  frame = 0;
  const gap = (now - last) / 1000, dt = Math.max(0, Math.min(gap, .05)); // A frame may be stamped before "last".
  last = now; clock += dt; since += dt;
  // A weak GPU gets fewer pixels instead of a stutter.
  if (gap > 0 && gap < .2) { slow = slow * .95 + gap * .05; if (slow > .03 && quality > .5) { quality *= .8; slow = .016; } }
  if (state === "recording") seconds += dt;
  if (auto && since > states[state].wait) enter(states[state].next);
  caption();
  const ease = rate => 1 - Math.exp(-rate * dt), still = calm.matches;
  for (let i = 0; i < 3; i++) color[i] += (states[state].color[i] - color[i]) * ease(7);
  speed += ((state === "recording" && !still ? 2.2 : 0) - speed) * ease(5); reels += speed * dt;
  bars += ((state === "paused" ? 1 : 0) - bars) * ease(11);
  if (state === "processing" && !still) turn += dt * 2.1;
  const sway = still ? -.42 : state === "paused" ? -.16 : state === "processing" ? 0 : -.18 + Math.sin(clock * .55) * .42;
  yaw += (turn + sway - yaw) * ease(state === "processing" ? 6 : 3);
  // Tilt back while recording: the tape runs along the open lower edge.
  const tilt = still ? .5 : state === "recording" ? .55 + Math.sin(clock * .7) * .2 : state === "processing" ? .3 : .22 + Math.sin(clock * .4) * .08;
  pitch += (tilt - pitch) * ease(2.5);
  if (!held) { dragX *= 1 - ease(3.5); dragY *= 1 - ease(3.5); }
  if (solid) draw();
  else for (const g of box.querySelectorAll(".reel")) g.style.transform = `rotate(${-reels}rad)`;
  if (!solid) box.style.setProperty("--accent", states[state].css === "#8d95a5" ? "#1b202c" : states[state].css);
  wake();
}
function wake() { if (visible && !document.hidden && !frame) frame = requestAnimationFrame(step); }

canvas.addEventListener("pointerdown", e => { held = [e.clientX - dragX * 160, e.clientY - dragY * 160]; canvas.setPointerCapture(e.pointerId); });
canvas.addEventListener("pointermove", e => { if (held) { dragX = (e.clientX - held[0]) / 160; dragY = Math.max(-1.3, Math.min(1.3, (e.clientY - held[1]) / 160)); } });
for (const name of ["pointerup", "pointercancel"]) canvas.addEventListener(name, () => { held = null; dragX %= 2 * Math.PI; });
canvas.addEventListener("webglcontextlost", e => { e.preventDefault(); box.classList.remove("solid"); visible = false; });
canvas.addEventListener("webglcontextrestored", () => { if (build()) { box.classList.add("solid"); visible = true; wake(); } });
new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; last = performance.now(); wake(); }).observe(box);
document.addEventListener("visibilitychange", () => { last = performance.now(); wake(); });
enter(calm.matches ? "recording" : "idle");
wake();
})();
