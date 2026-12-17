// Page logic: scroll scenes, pointer/keyboard input, colours, thumbnails, UI state.
var TB_COLORS={white:'#F2F2F2',graphite:'#3A3D42',red:'#E5484D',orange:'#F76B15',yellow:'#F5C518',green:'#30A46C',blue:'#0B6BF2',pink:'#FF5FA2'},TB_COLOR_NAMES={stock:'Stock grey',white:'White',graphite:'Graphite',red:'Red',orange:'Orange',yellow:'Yellow',green:'Green',blue:'Blue',pink:'Pink',mix:'Mix and match',silver:'Silver metallic'};
function tbSwatch(c){return c==='mix'?'conic-gradient(#E5484D, #F5C518, #30A46C, #0B6BF2, #FF5FA2, #E5484D)':c==='silver'?'linear-gradient(135deg, #F4F5F7 0%, #8E939B 45%, #E3E5E8 60%, #6F747C 100%)':TB_COLORS[c]||'#8A9096';}
// What can be ordered. The ids, and the colours', are checked against src/items.ts by the tests.
var TB_ITEMS=[
  {id:'bot',thumb:'bot',name:'Fully assembled',about:'Ready to run',price:'$899'},
  {id:'base',thumb:'base',name:'TinyBase',about:'The base on its own, assembled',price:'$159'},
  {id:'spine',thumb:'spine',name:'TinySpine',about:'Lift, clavicle and neck',price:'$69'},
  {id:'head',thumb:'head',name:'TinyHead',about:'With Orbbec 336 and Orange Pi Zero 3W',price:'$499'},
  {id:'arm',thumb:'arm',name:'TinyArm',about:'One arm and gripper',price:'$114 each'},
  {id:'parts',thumb:'none',name:'3D printed parts kit',about:'38 printed parts only. Buy motors and hardware separately',price:'$114'},
  {id:'part',thumb:'none',name:'Replacement parts',about:'Any single 3D printed part',price:'$3 each'}];
// Hero figure, after Vitruvius. Arms out, the grippers reach the sides of a square; arms up, they reach a circle.
// Both stand on the floor in the robot's front plane (z, in metres from its centre).
var TB_VIT={z:0.155,r:0.403,half:0.345,tall:0.5435,out:{L1:1.05,L2:0,L3:0,R1:-1.05,R2:0,R3:0},up:{L1:1.05,L2:0,L3:-0.6,R1:-1.05,R2:0,R3:-0.6}};
class Component extends DCLogic {
  get ui() { if (!this._ui) this._ui = { sel: 'L3', hover: null, hoverPart: null, mouse: null, keys: {}, gripT: null, w: 1, v: 0, u1: 0, ux: 0, uxo: 0, ex: 0, u2: 0, env: 0, dark: -1, oyaw: 0, opitch: 0, manualUntil: 0, spin: {}, ikT: null }; return this._ui; }
  joint(id) { for (var i = 0; i < TB_JOINTS.length; i++) if (TB_JOINTS[i].id === id) return TB_JOINTS[i]; return TB_JOINTS[0]; }
  select(id) { this.ui.sel = id; }
  paint(id) { // body colour for the visitor's robot
    if (id === 'stock') return null; if (!this.pal) { this.pal = {}; var P = TB_COLORS; for (var k in P) this.pal[k] = tbSrgb(P[k]); this.mixList = ['red', 'orange', 'yellow', 'green', 'blue', 'pink', 'white', 'graphite'].map(function (k) { return tbSrgb(TB_COLORS[k]); }); }
    if (id === 'silver') return { mode: 'silver' }; if (id === 'mix') return { mode: 'mix', mix: this.mixList, seed: this.ui.mixSeed || 3 };
    return { mode: 'solid', col: this.pal[id] };
  }
  thumbs() { // small renders of the whole robot and the base, in the chosen colour, for every buying option
    var self = this, cvs = document.querySelectorAll('[data-tb-thumb]'), st = this.state || {}, want = function (c) { return c.getAttribute('data-tb-thumb') + (c.getAttribute('data-tb-paint') || st.color || 'stock') + (self.ui.mixSeed || 0); };
    cvs = [].filter.call(cvs, function (c) { return c.tbDrawn !== want(c); }); if (!cvs.length || !this.R) return; // only the ones that changed
    var W = 480, H = 360, kinds = { bot: { target: [0, 0.29, 0], yaw: 0.6, pitch: 0.16, dist: 1.02 }, base: { target: [0, 0.05, 0], yaw: 0.7, pitch: 0.34, dist: 0.5, only: ['base'] }, spine: { target: [0, 0.22, -0.02], yaw: 0.6, pitch: 0.16, dist: 0.72, only: ['spine', 'clav'] }, head: { target: [0, 0.465, 0.01], yaw: 0.6, pitch: 0.12, dist: 0.36, only: ['head'] }, arm: { target: [0.125, 0.43, 0.06], yaw: 1.15, pitch: 0.2, dist: 0.74, only: ['armL', 'gripL'] } }, imgs = {};
    var draw = function (k, color) { if (imgs[k + color]) return imgs[k + color]; var q = kinds[k], px = tbGLFrame(self.R, self.bot2, tbCam(q, W, H), [{ px: 0, pz: 0, heading: 0, vals: { L3: -0.21, R3: -0.21, lift: -0.01 } }], { boxes: [], cyls: [] }, null, null, { target: { w: W, h: H, only: q.only || null }, paint: self.paint(color) });
      var tmp = document.createElement('canvas'); tmp.width = W; tmp.height = H; var id = new ImageData(W, H), y; for (y = 0; y < H; y++) id.data.set(px.subarray((H - 1 - y) * W * 4, (H - y) * W * 4), y * W * 4); tmp.getContext('2d').putImageData(id, 0, 0); return imgs[k + color] = tmp; };
    for (var i = 0; i < cvs.length; i++) { var cv = cvs[i], g = cv.getContext('2d'); cv.tbDrawn = want(cv); g.clearRect(0, 0, cv.width, cv.height); if (cv.getAttribute('data-tb-thumb') === 'none') continue; g.imageSmoothingQuality = 'high'; var kd = cv.getAttribute('data-tb-thumb'); g.drawImage(draw(kinds[kd] ? kd : 'bot', cv.getAttribute('data-tb-paint') || st.color || 'stock'), 0, 0, cv.width, cv.height); }
  }
  zone() { var u = this.ui; return u.u1 < 0.5 ? 'A' : (u.u2 >= 0.5 ? 'C' : (u.ex >= 0.5 ? 'X' : 'B')); }
  halt(msg) { var S = this.S; if (!S) return; this.ui.manualUntil = S.t + 8; S.userTask = false; if (S.steps.length || S.path) { S.steps = []; S.path = null; S.goal = null; } S.arm = null; tbRelease(S); if (S.hold >= 0) S.W.cups[S.hold].claim = S.id; if (msg) S.status = msg; }
  componentDidMount() {
    var self = this;
    document.addEventListener('click', function (e) { if ((self.state || {}).copen && !e.target.closest('[data-tb-pill]')) self.setState({ copen: false }); });
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && (self.state || {}).copen) { self.setState({ copen: false }); document.querySelector('.tb-hue').focus({ preventScroll: true }); } });
    document.addEventListener('click', function (e) { if ((self.state || {}).items && !e.target.closest('[data-tb-items]')) self.setState({ items: false }); });
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && (self.state || {}).items) { self.setState({ items: false }); document.querySelector('.tb-pick').focus(); } });
    this.t0 = performance.now(); this.last = this.t0; this.frame = 0;
    this.bot2 = tbDecode(); var W = tbWorldNew(); this.statics = tbSimStatic(W);
    this.robots = [tbSimNew(W, 0, 0, 0.7, 0, 'cups'), tbSimNew(W, 1, 0.3, 0, 3.1, 'sweep'), tbSimNew(W, 2, -1.0, -0.3, 3.1, 'groc'), tbSimNew(W, 3, 1.0, -0.3, 3.1, 'dish')];
    this.robots.forEach(function (r) { r.all = self.robots; }); this.S = this.robots[0];
    self.solid = window.TB_MODEL;
    var loop = function () { self.raf = requestAnimationFrame(loop); try { self.tick(); } catch (e) { if (!self.err) { self.err = 1; console.error(e); } } };
    loop();
  }
  componentWillUnmount() { cancelAnimationFrame(this.raf); }
  fit(cv, cap, gl) {
    var W = cv.clientWidth, H = cv.clientHeight, dpr = Math.min(window.devicePixelRatio || 1, cap);
    if (!W || !H) return null;
    if (cv.width !== Math.round(W * dpr) || cv.height !== Math.round(H * dpr)) { cv.width = Math.round(W * dpr); cv.height = Math.round(H * dpr); }
    if (gl) return { W: W, H: H };
    var g = cv.getContext('2d'); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    return { g: g, W: W, H: H };
  }
  pickWorld() { var d = tbSimWorld(this.S), s = this.statics; return this.zone() === 'C' ? { boxes: s.boxes.concat(d.boxes), cyls: s.cyls.concat(d.cyls) } : { boxes: [], cyls: [] }; }
  bind(stage) {
    var self = this, ui = this.ui, drag = null;
    this.bound = stage; stage.tabIndex = 0;
    var at = function (e) { var r = stage.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; };
    var hit = function (p) { if (!self.R || !self.camNow || !self.S || self.zone() === 'A') return null; return tbGLFrame(self.R, self.bot2, self.camNow, [self.S], self.pickWorld(), null, p, { ex: ui.ex, spin: ui.spin }); };
    this.hit = hit;
    var tipOf = function (sd) { return tbAt(self.bot2.groups[self.bot2.idx[sd + '4']].m, self.bot2.tip[sd]); };
    stage.addEventListener('pointerdown', function (e) {
      var z = self.zone(); if (!self.S || !self.camNow || z === 'A' || !e.isPrimary) return;
      var p = at(e), grip = self.gripAt(p, e.pointerType === 'touch' ? 34 : 24), h = grip ? { joint: grip } : hit(p), S = self.S, id = h && z !== 'X' ? h.joint : null, near = null;
      if (!id && z !== 'X' && e.pointerType === 'touch') { near = hit([p[0], p[1], 28, ui.selShow ? ui.sel : null]); id = near && near.joint; } // a finger only has to land near a joint
      if ((self.state || {}).items) self.setState({ items: false });
      stage.focus({ preventScroll: true }); try { stage.setPointerCapture(e.pointerId); } catch (x) {}
      drag = { p: p, start: p, id: id, part: h && z === 'X' ? h.part : null, near: !!near, moved: false };
      if (id && id.charAt(1) === 'g') { var side = id.charAt(0), tw; tbUpdate(self.bot2, S.vals); drag.side = side; ui.ikT = { L: tipOf('L'), R: tipOf('R') }; tw = self.camNow.project(tbToWorld(S, self.bot2, ui.ikT[side])); drag.depth = tw ? tw[2] : 3; }
      if (id) { self.select(id); ui.selShow = true; }
      stage.style.cursor = 'grabbing';
    });
    // While a finger holds a joint, the page must not scroll: the browser would take the touch over and cancel the drag.
    // This runs after pointerdown. Touches anywhere else still scroll.
    var hold = function (e) { if (drag && drag.id && e.cancelable) e.preventDefault(); };
    stage.addEventListener('touchstart', hold, { passive: false }); stage.addEventListener('touchmove', hold, { passive: false });
    stage.addEventListener('pointermove', function (e) {
      if (!e.isPrimary) return;
      var p = at(e), S = self.S, cam = self.camNow;
      ui.mouse = p;
      if (!drag) { ui.pickDue = true; return; }
      var dx = p[0] - drag.p[0], dy = p[1] - drag.p[1]; drag.p = p;
      if (Math.hypot(p[0] - drag.start[0], p[1] - drag.start[1]) > 4) drag.moved = true;
      if (!drag.moved || !S || !cam) return;
      var from = null; if (drag.id && !drag.side) { from = {}; for (var key in S.vals) from[key] = S.vals[key]; }
      if (drag.id) ui.poseT = performance.now();
      if (drag.part) { ui.spin[drag.part] = (ui.spin[drag.part] || 0) + dx * 0.012; }
      else if (drag.side) { // whole-body IK: the dragged gripper leads, the other holds its place unless it has to give way
        self.halt('Moving the arm by hand.');
        var k = drag.depth * 2 * cam.th / cam.H, wx = (cam.r[0] * dx - cam.u[0] * dy) * k, wy = (cam.r[1] * dx - cam.u[1] * dy) * k, wz = (cam.r[2] * dx - cam.u[2] * dy) * k, c = Math.cos(S.heading), s = Math.sin(S.heading), t = ui.ikT[drag.side];
        t[0] += c * wx - s * wz; t[1] += wy; t[2] += s * wx + c * wz;
        ui.pull = drag.side; // solved once a frame, in reach()
      } else if (drag.id === 'head' || drag.id === 'neck') { // the head leads; the clavicle and spine follow once the neck runs out
        self.halt('Posing by hand.');
        var jh = self.joint('head'), jn = self.joint('neck'), jc = self.joint('clav'), jl = self.joint('lift'), want = tbJointGet(S.vals, jh) + dx * 0.4, got = tbJointSet(S.vals, jh, want);
        if (want !== got) tbJointSet(S.vals, jc, tbJointGet(S.vals, jc) + (want - got));
        want = tbJointGet(S.vals, jn) + dy * 0.25; got = tbJointSet(S.vals, jn, want);
        if (want !== got) tbJointSet(S.vals, jl, tbJointGet(S.vals, jl) - (want - got) * 0.6);
      } else if (drag.id) { // drag a part to turn its joint
        self.halt('Posing by hand.');
        var j = self.joint(drag.id); tbJointSet(S.vals, j, tbJointGet(S.vals, j) + (dx - dy) * (j.max - j.min) / 420); ui.gripT = null;
      } else { ui.oyaw -= dx * 0.008; ui.opitch = Math.max(-0.3, Math.min(0.6, ui.opitch + dy * 0.006)); }
      if (from) tbGuard(self.bot2, from, S.vals); // a joint stops where its part would touch the robot or the floor
    });
    var up = function (e) {
      if (!e.isPrimary) return;
      var z = self.zone();
      if (drag && !drag.moved && self.S && self.camNow) {
        if (z === 'X' && drag.part) self.setState({ part: drag.part });
        else if (z === 'C' && (!drag.id || drag.near)) { tbSimClick(self.S, self.bot2, tbPickRay(self.S, self.camNow.eye, self.camNow.ray(drag.p[0], drag.p[1]))); self.S.userTask = true; self.ui.manualUntil = self.S.t + 6; }
      }
      if (ui.pull) self.reach(8); ui.pull = null;
      drag = null; stage.style.cursor = 'grab';
    };
    stage.addEventListener('pointerup', up); stage.addEventListener('pointercancel', function (e) { if (e.isPrimary) { drag = null; ui.pull = null; } });
    stage.addEventListener('pointerleave', function () { if (!drag) { ui.hover = null; ui.hoverPart = null; ui.mouse = null; } });
    var keyName = function (e) { var k = e.key.length === 1 ? e.key.toLowerCase() : e.key; return ({ ArrowUp: 'w', ArrowDown: 's', ArrowLeft: 'a', ArrowRight: 'd' })[k] || k; };
    stage.addEventListener('keydown', function (e) {
      var k = keyName(e); if (self.zone() !== 'C' || k.length !== 1 || 'wasdqe[] '.indexOf(k) < 0 || e.metaKey || e.ctrlKey) return;
      e.preventDefault();
      if (k === ' ') { if (!e.repeat && self.S) ui.gripT = tbJointGet(self.S.vals, self.joint('Lg')) > 12 ? 0 : 24; } else ui.keys[k] = true;
    });
    stage.addEventListener('keyup', function (e) { ui.keys[keyName(e)] = false; });
    stage.addEventListener('blur', function () { ui.keys = {}; });
  }
  gripAt(p, r) { // which gripper's circle is under the pointer
    var g = this.ui.grips, best = null; if (!g) return null;
    ['L', 'R'].forEach(function (s) { var d = g[s] ? Math.hypot(g[s][0] - p[0], g[s][1] - p[1]) : 1e9; if (d < r) { r = d; best = s + 'g'; } }); return best;
  }
  reach(steps) { // the dragged gripper leads, the arms slide along whatever they touch, and a hand that gets pushed stays where it ends up
    var ui = this.ui, S = this.S, o = ui.pull === 'L' ? 'R' : 'L'; if (!ui.ikT) return;
    if (tbIKSafe(this.bot2, S.vals, ui.ikT, steps)) ui.ikT[o] = tbAt(this.bot2.groups[this.bot2.idx[o + '4']].m, this.bot2.tip[o]);
    ui.poseT = performance.now();
  }
  figures(cam, gl, dt) { // every joint's reading, floating behind the robot while it is being posed
    var ui = this.ui, S = this.S, now = performance.now(), self = this, on = this.zone() === 'B' && ui.poseT && now - ui.poseT < 2500;
    ui.fig = (ui.fig || 0) + ((on ? 1 : 0) - (ui.fig || 0)) * Math.min(1, dt * 6); if (ui.fig < 0.01) return;
    var back = 0.42, fx = cam.f[0], fz = cam.f[2], fl = Math.hypot(fx, fz); fx /= fl; fz /= fl;
    var c = [S.px + fx * back, 0, S.pz + fz * back], z = (c[0] - cam.eye[0]) * cam.f[0] + (0.4 - cam.eye[1]) * cam.f[1] + (c[2] - cam.eye[2]) * cam.f[2], px = cam.H / (2 * z * cam.th); // screen px per metre there
    var wide = cam.W >= 900, hw = wide ? Math.min(0.66, cam.W * 0.36 / px) : cam.W * 0.47 / px, y0 = 0.02, y1 = 1.4, lo = 0.4, n2, q2, k = Math.min(2, window.devicePixelRatio || 1) * px, W = Math.round(hw * 2 * k), H;
    for (n2 = 0; n2 < 12; n2++) { var md = (lo + y1) / 2; q2 = cam.project([c[0], md, c[2]]); if (q2 && q2[1] < 78) y1 = md; else lo = md; } H = Math.round((y1 - y0) * k); // starts under the logo
    var flip = cam.r[0] * Math.cos(S.heading) - cam.r[2] * Math.sin(S.heading) < 0, ink = ui.dark > 0.5 ? '245,245,247' : '29,29,31'; // seen from behind, left and right swap
    var seen = this.seen || (this.seen = {}), key = [W, H, flip, ink], cells = TB_JOINTS.map(function (j) { var v = tbJointGet(S.vals, j), q = seen[j.id] || (seen[j.id] = { v: v, t: 0 }); if (Math.abs(q.v - v) > 0.25) { q.v = v; q.t = now; } var hot = now - q.t < 500, n = Math.round(v), tx = (n < 0 ? '\u2212' : '') + Math.abs(n) + (j.unit === 'mm' ? ' mm' : '\u00B0'); key.push(tx, hot); return { j: j, tx: tx, hot: hot }; });
    var cv = this.figCv || (this.figCv = document.createElement('canvas')), fresh = (key = key.join()) !== this.figKey;
    if (fresh) { this.figKey = key; cv.width = W; cv.height = H; var g = cv.getContext('2d'), big = (wide ? 38 : 26) * k / px, small = (wide ? 13 : 11) * k / px, pad = 6 * k / px, mid = 0, arm = { L: 0, R: 0 };
      cells.forEach(function (q) { var id = q.j.id, s = id.charAt(0), x, y, top = big + small * 1.6;
        if (s === 'L' || s === 'R') { var right = (s === 'L') !== flip; g.textAlign = right ? 'right' : 'left'; x = right ? W - pad : pad; y = top + small + (big + small * 2.2) * (1 + arm[s]++); }
        else { g.textAlign = 'center'; x = W * (0.125 + 0.25 * mid++); y = top; }
        g.fillStyle = 'rgba(' + ink + ',' + (q.hot ? 0.92 : 0.3) + ')'; g.font = '600 ' + big + "px -apple-system, 'SF Pro Display', 'Inter', sans-serif"; g.fillText(q.tx, x, y - small * 1.5);
        g.fillStyle = 'rgba(' + ink + ',' + (q.hot ? 0.8 : 0.5) + ')'; g.font = '500 ' + small + "px -apple-system, 'SF Pro Text', 'Inter', sans-serif"; g.fillText(q.j.name, x, y); }); }
    var rx = cam.r[0] * hw, rz = cam.r[2] * hw;
    tbGLText(this.R, cam, cv, [[c[0] - rx, y0, c[2] - rz], [c[0] + rx, y0, c[2] + rz], [c[0] - rx, y1, c[2] - rz], [c[0] + rx, y1, c[2] + rz]], ui.fig, fresh);
  }
  stepSim(dt) {
    var ui = this.ui, S = this.S, k = ui.keys, vals = S.vals, v = ((k.w ? 1 : 0) - (k.s ? 1 : 0)) * 0.3, w = ((k.a ? 1 : 0) - (k.d ? 1 : 0)) * 1.5, self = this, ch = false;
    if (v || w) { this.halt(); if (!tbSimDrive(S, v, w, dt, false)) S.status = 'Something is in the way.'; else S.status = 'Driving by hand.'; }
    if (k.q || k.e) { this.halt(); var lj = this.joint('lift'); tbJointSet(vals, lj, tbJointGet(vals, lj) + ((k.e ? 1 : 0) - (k.q ? 1 : 0)) * 40 * dt); ch = true; }
    if (k['['] || k[']']) { this.halt(); var sj = this.joint(ui.sel); tbJointSet(vals, sj, tbJointGet(vals, sj) + ((k[']'] ? 1 : 0) - (k['['] ? 1 : 0)) * (sj.max - sj.min) * 0.4 * dt); ch = true; }
    if (ui.gripT != null) { var done = true; (S.hold >= 0 ? ['Rg'] : ['Lg', 'Rg']).forEach(function (id) { var j = self.joint(id), c = tbJointGet(vals, j), d = ui.gripT - c, st = 70 * dt; if (Math.abs(d) > st) { done = false; d = d > 0 ? st : -st; } tbJointSet(vals, j, c + d); }); if (done) ui.gripT = null; ch = true; }
    var manual = S.t < ui.manualUntil || (S.userTask && S.steps.length > 0);
    if (S.userTask && !S.steps.length) { S.userTask = false; ui.manualUntil = S.t + 6; }
    if (!manual && !this.still) tbAuto(S, this.bot2, dt);
    tbSimStep(S, this.bot2, dt);
    for (var ri = 1; ri < this.robots.length; ri++) { if (!this.still) tbAuto(this.robots[ri], this.bot2, dt); tbSimStep(this.robots[ri], this.bot2, dt); }
    var msg = manual && S.status ? S.status : 'Click anything to direct the ringed robot.';
    if (msg !== (this.state || {}).status) this.setState({ status: msg });
  }
  drawSim(gl, hud, t, dt) {
    var S = this.S, ui = this.ui, bot = this.bot2, a = this.fit(gl, 2, true), b = this.fit(hud, 2); if (!a || !b) return;
    if (!this.R) { this.R = tbGLInit(gl, this.solid); if (!this.R) { this.solid = null; return; } }
    if (this.frame % 20 === 0) this.thumbs();
    if (!this.R.spb && (ui.ux > 0.3 || this.frame > 400)) tbSplatInit(this.R, this.statics.boxes, this.statics.cyls);
    var u1 = ui.u1, u2 = ui.u2, ux = ui.ux, ex = ui.ex, wide = a.W >= 900, h = S.heading, k1 = 1 - u1, disp = S.vals, key, i, v, st = this.state || {}, mode = st.mode || 'auto', zone = this.zone();
    var V = TB_VIT, arms = null;
    if (k1 > 0.001) { disp = {}; for (key in S.vals) disp[key] = S.vals[key]; disp.lift = (disp.lift || 0) * u1; disp.clav = (disp.clav || 0) * u1;
      arms = {}; for (key in V.out) { v = disp[key] || 0; disp[key] = v + (V.out[key] - v) * k1; arms[key] = v + (V.up[key] - v) * k1; } disp.head = (disp.head || 0) + 0.32 * Math.sin(t * 0.6) * k1; disp.neck = (disp.neck || 0) + 0.09 * Math.sin(t * 0.83 + 1) * k1; }
    // Hero framing: beside the copy on wide screens, in the space above it on narrow ones.
    if (this.frame % 20 === 1 || this.heroW !== a.W) { this.heroW = a.W; var sec = document.getElementById('top'); this.heroTop = sec && sec.firstElementChild ? sec.firstElementChild.offsetTop - sec.offsetTop : 300; }
    var y0 = wide ? a.H * 0.08 : 76, y1 = wide ? a.H * 0.85 : Math.max(200, this.heroTop - 22), size = Math.min(y1 - y0, wide ? a.W * 0.5 : a.W * 0.8), ch = Math.cos(h), sh = Math.sin(h);
    if (!wide && (this.frame % 20 === 1 || !this.free)) this.free = ['#pose', '#parts'].map(function (id) { var el = document.querySelector(id); return el.firstElementChild.getBoundingClientRect().top - el.getBoundingClientRect().top; });
    // Narrow screens: the robot, mw by mh metres, fills the space between the logo and the section's copy.
    var above = function (k, mw, mh) { var bot = Math.max(220, self.free[k] - 14), px = Math.min((bot - 76) / mh, a.W * 0.92 / mw); return [a.H / (px * 2 * Math.tan(0.3)), 1 - (76 + bot) / a.H]; }, self = this, nb = wide ? null : above(0, 0.78, 0.64), nx = wide ? null : above(1, 0.9, 0.76);
    var fig = function (x, y) { return [S.px + ch * x + sh * V.z, y, S.pz - sh * x + ch * V.z]; }, fc = fig(0, V.r);
    var A = [fc[0], fc[1], fc[2], h + 0.6, 0.1, 2 * V.r * a.H / (size * 2 * Math.tan(0.3)), wide ? 1 - (size * 1.04 + 72) / a.W : 0, 1 - (y0 + y1) / a.H], B = [S.px, 0.29, S.pz, h + 0.6 + ui.oyaw, 0.2 + ui.opitch, wide ? 1.5 : nb[0], wide ? 0.22 : 0, wide ? 0 : nb[1]],
      X = [S.px, 0.385, S.pz, h + 0.32 + ui.oyaw, 0.16 + ui.opitch, wide ? 1.3 : nx[0], wide ? 0.12 : 0, wide ? 0 : nx[1]], C = [0, 0.1, 0, 0.45 + ui.oyaw, 0.52 + ui.opitch, wide ? 6.4 : 10.5, 0, 0], cm = [];
    for (i = 0; i < 8; i++) { if (i === 3) { v = A[3] + tbWrap(B[3] - A[3]) * u1; v += tbWrap(X[3] - v) * ux; v += tbWrap(C[3] - v) * u2; } else if (i === 5) { v = Math.exp(Math.log(A[5]) + (Math.log(B[5]) - Math.log(A[5])) * u1); v = Math.exp(Math.log(v) + (Math.log(X[5]) - Math.log(v)) * ux); v = Math.exp(Math.log(v) + (Math.log(C[5]) - Math.log(v)) * u2); } else { v = A[i] + (B[i] - A[i]) * u1; v += (X[i] - v) * ux; v += (C[i] - v) * u2; } cm.push(v); }
    var cam = tbCam({ target: [cm[0], cm[1], cm[2]], yaw: cm[3], pitch: Math.max(0.02, cm[4]), dist: cm[5], ox: cm[6], oy: cm[7] }, a.W, a.H); this.camNow = cam;
    var items = ui.env > 0.35, world = items ? tbSimWorld(S) : { boxes: [], cyls: [] }, blueT = mode === 'auto' && u1 > 0.9 ? 1 : 0;
    var me = { px: S.px, pz: S.pz, heading: h, vals: disp, ghost: 0 }, list = items ? [me].concat(this.robots.slice(1)) : [me];
    if (arms && mode === 'auto' && u1 < 0.45) { for (key in disp) if (!(key in arms)) arms[key] = disp[key]; list.push({ px: S.px, pz: S.pz, heading: h, vals: arms, ghost: 1, armsOnly: true, fade: tbSm(u1, 0, 0.45) }); }
    if (ui.pickDue && ui.mouse) { ui.pickDue = false; var gp = this.gripAt(ui.mouse, 24), hp = gp ? { joint: gp } : this.hit ? this.hit(ui.mouse) : null; ui.hover = hp && zone !== 'X' ? hp.joint : null; ui.hoverPart = hp && zone === 'X' ? hp.part : null; this.bound.style.cursor = hp && (hp.joint || zone === 'X') ? 'pointer' : 'grab'; }
    var hl = zone === 'X' ? { part: st.part || 'head', partHover: ui.hoverPart } : { sel: ui.selShow && u1 > 0.5 ? ui.sel : null, hover: ui.hover };
    tbGLFrame(this.R, bot, cam, list, world, hl, null, { wire: ui.w, vox: ui.v, env: ui.env, items: items, floor: mode === 'auto' ? tbSm(u1, 0.25, 0.75) * (1 - 0.6 * tbSm(ex, 0, 0.6)) : 1, cx: S.px * (1 - u2), cz: S.pz * (1 - u2),
      ex: ex, spin: ui.spin, mfade: mode === 'auto' ? tbSm(ex, 0.25, 0.9) : 0, wbg: blueT ? [0.03, 0.17, 0.62] : [1, 1, 1], wl: blueT ? [0.96, 0.98, 1] : [0.07, 0.07, 0.08], lw: blueT ? 1.5 : 1 + 0.7 * k1, tone: 0.34 * k1, paint: this.paint(st.color || 'stock') });
    this.figures(cam, gl, dt);
    var g = b.g, p, ink = ui.dark > 0.5 ? '#F5F5F7' : '#1D1D1F', blue = ui.dark > 0.5 ? '#64B5FF' : '#0071E3';
    if (k1 > 0.02) { // the circle and square, with their construction lines
      var line = function (pts) { for (var n = 0, pen = false; n < pts.length; n++) { p = cam.project(fig(pts[n][0], pts[n][1])); if (p) { if (pen) g.lineTo(p[0], p[1]); else g.moveTo(p[0], p[1]); } pen = !!p; } }, r = V.r, q = V.half, ring = [], fade = k1 * k1;
      for (i = 0; i <= 96; i++) ring.push([Math.sin(i / 48 * Math.PI) * r, r + Math.cos(i / 48 * Math.PI) * r]);
      g.strokeStyle = ink; g.fillStyle = ink;
      g.lineWidth = 1.5; g.globalAlpha = 0.75 * fade; g.beginPath(); line(ring); line([[-q, 0], [q, 0], [q, 2 * q], [-q, 2 * q], [-q, 0]]); g.stroke();
      g.lineWidth = 1; g.globalAlpha = 0.22 * fade; g.beginPath(); line([[-q, 0], [q, 2 * q]]); line([[q, 0], [-q, 2 * q]]); line([[0, 0], [0, 2 * r]]); line([[-r, r], [r, r]]); g.stroke();
      if (a.W >= 1200) { // height, up the near side, and reach, along the floor
        var dx = -q - 0.1, dy = -0.045, tk = 0.01; g.globalAlpha = 0.6 * fade; g.beginPath();
        line([[dx, 0], [dx, V.tall]]); line([[dx - tk, 0], [dx + tk, 0]]); line([[dx - tk, V.tall], [dx + tk, V.tall]]);
        line([[-q, dy], [q, dy]]); line([[-q, dy - tk], [-q, dy + tk]]); line([[q, dy - tk], [q, dy + tk]]); g.stroke();
        g.font = "500 12px ui-monospace, 'SF Mono', Menlo, monospace"; g.textAlign = 'right'; p = cam.project(fig(dx, V.tall / 2)); if (p) g.fillText('544 mm', p[0] - 10, p[1] + 4);
        g.textAlign = 'center'; p = cam.project(fig(0, dy)); if (p) g.fillText('690 mm', p[0], p[1] + 20); g.textAlign = 'left'; }
      g.globalAlpha = 1; }
    var ha = tbSm(u1, 0.8, 1) * (1 - tbSm(ux, 0, 0.3)); ui.grips = null; // the circles to drag the grippers by
    if (ha > 0.01) { var gr = {}; tbUpdate(bot, S.vals); ['L', 'R'].forEach(function (s) { var q = cam.project(tbToWorld(S, bot, tbAt(bot.groups[bot.idx[s + '4']].m, bot.tip[s]))); if (!q) return; gr[s] = q;
        var held = ui.pull === s, r = held ? 12 : ui.hover === s + 'g' ? 12 : 10; g.globalAlpha = ha; g.fillStyle = '#000000'; g.beginPath(); g.arc(q[0], q[1], r, 0, 6.2832); g.fill();
        g.fillStyle = '#FFFFFF'; g.beginPath(); g.arc(q[0], q[1], held ? 6 : 5, 0, 6.2832); g.fill(); });
      g.globalAlpha = 1; if (ha > 0.5) ui.grips = gr; }
    if (u2 > 0.5) {
      g.globalAlpha = (u2 - 0.5) * 2; g.strokeStyle = blue; g.lineWidth = 2.5; g.beginPath(); for (i = 0; i <= 32; i++) { p = cam.project([S.px + Math.cos(i / 32 * 6.2832) * 0.26, 0.02, S.pz + Math.sin(i / 32 * 6.2832) * 0.26]); if (p) { if (i) g.lineTo(p[0], p[1]); else g.moveTo(p[0], p[1]); } } g.stroke();
      if (S.path && S.path.length) { g.lineWidth = 2; g.setLineDash([6, 6]); g.beginPath(); p = cam.project([S.px, 0.02, S.pz]); if (p) g.moveTo(p[0], p[1]);
        for (i = 0; i < S.path.length; i++) { p = cam.project([S.path[i][0], 0.02, S.path[i][1]]); if (p) g.lineTo(p[0], p[1]); } g.stroke(); g.setLineDash([]); }
      if (S.goal) { g.lineWidth = 2; g.beginPath(); var rr = 0.07 + 0.012 * Math.sin(S.t * 5); for (i = 0; i <= 24; i++) { p = cam.project([S.goal[0] + Math.cos(i / 24 * 6.2832) * rr, S.goal[1], S.goal[2] + Math.sin(i / 24 * 6.2832) * rr]); if (p) { if (i) g.lineTo(p[0], p[1]); else g.moveTo(p[0], p[1]); } } g.stroke(); }
      g.globalAlpha = 1; }
    if (ui.hover && ui.mouse && zone !== 'X') { var jt = this.joint(ui.hover), lb = jt.name + '  ' + Math.round(tbJointGet(S.vals, jt)) + (jt.unit === 'mm' ? ' mm' : '°'); g.font = "500 13px -apple-system, 'Inter', sans-serif"; var tw = g.measureText(lb).width;
      g.fillStyle = 'rgba(29,29,31,0.88)'; g.fillRect(ui.mouse[0] + 14, ui.mouse[1] - 28, tw + 14, 22); g.fillStyle = '#FFFFFF'; g.fillText(lb, ui.mouse[0] + 21, ui.mouse[1] - 13); }
  }
  // Order and the colour: under the hero's menu, shrinking into a pill at the bottom of the window as the page scrolls,
  // then, once the hardware panel's header is in view, beside its cart button without Order.
  place(dt, ih, y) {
    var $ = function (s) { return document.querySelector(s); }, pill = $('[data-tb-pill]'), a = $('[data-tb-slot="hero"]').getBoundingClientRect(), b = $('[data-tb-slot="shop"]').getBoundingClientRect(), vw = document.documentElement.clientWidth;
    var rest = ih - 68, p = tbSm(y, 0, Math.min(ih * 0.4, 320)), dock = b.top <= rest + (this.docking ? 28 : 16); this.docking = dock;
    this.dock = this.dock == null || this.still ? +dock : Math.max(0, Math.min(1, this.dock + (dock ? dt : -dt) / 0.35));
    var d = tbSm(this.dock, 0, 1), mix = function (hero, low, shop) { var v = hero + (low - hero) * p; return v + (shop - v) * d; };
    var w = mix(a.width, 161, 69), x = mix(a.left, (vw - 161) / 2, b.left), top = mix(a.top, rest, b.top), still = d === 1 || (p === 0 && d === 0), dx = x, dy = top - (ih - 68 + 8 * d);
    if (still) { var o = pill.parentNode.parentNode.getBoundingClientRect(); dx = x - o.left; dy = top - o.top; } // at rest in the page, it scrolls with it
    var key = [still, p.toFixed(4), d.toFixed(4), w.toFixed(1), dx.toFixed(1), dy.toFixed(1)].join();
    if (key !== this.pillKey) { this.pillKey = key; var st = pill.style; st.position = still ? 'absolute' : 'fixed'; st.top = still ? '0' : 'auto'; st.bottom = still ? 'auto' : '16px';
      st.width = w + 'px'; st.transform = 'translate(' + dx.toFixed(1) + 'px,' + dy.toFixed(1) + 'px)'; st.setProperty('--p', p.toFixed(4)); st.setProperty('--d', d.toFixed(4)); pill.classList.add('tb-placed'); pill.classList.toggle('tb-docked', d === 1); }
    if ((this.state || {}).copen) { var hues = $('.tb-hues'), hw = hues.offsetWidth; hues.classList.toggle('tb-below', (p < 0.5 || d > 0.5) && ih - top - 52 > hues.offsetHeight + 16);
      hues.style.left = Math.max(12, Math.min(vw - 12 - hw, x + w - 35 - hw / 2)) - x + 'px'; }
  }
  tick() {
    var now = performance.now(), dt = Math.min(0.05, (now - this.last) / 1000); this.last = now; this.frame++;
    var q = function (s) { return document.querySelector(s); }, root = q('[data-tb-root]'), sim = q('[data-tb-sim]'), stage = q('[data-tb-stage]'), ui = this.ui, i;
    if (!root || !sim || !this.S) return;
    var ih = window.innerHeight || 880, vh = Math.max(560, ih);
    if (this.vh !== vh) { this.vh = vh; sim.style.height = vh + 'px'; sim.style.marginBottom = -vh + 'px'; }
    // The logo's glass arrives halfway to the second section.
    var pose = q('#pose'), down = !!pose && pose.getBoundingClientRect().top < (pose.offsetTop - q('#top').offsetTop) / 2;
    if (down !== this.down) { this.down = down; root.classList.toggle('tb-scrolled', down); }
    this.still = this.props.motion === false || (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches);
    var rr = root.getBoundingClientRect(), s = 0, mode = (this.state || {}).mode || 'auto', t = this.still ? 2 : (now - this.t0) / 1000;
    // s counts sections scrolled, whatever their height: 0 the top, 1 kinematics, 2 assemblies, 3 the simulation
    var y = -rr.top, y0 = 0, rest = ['#pose', '#parts', '#sim'].map(function (id) { return q(id).offsetTop; });
    if (rr.height - ih > 120 && y > 0) for (i = 0; i < 3; i++) { if (y <= rest[i] || i === 2) { s = i + (y - y0) / (rest[i] - y0); break; } y0 = rest[i]; }
    ui.u1 = tbSm(s, 0.1, 0.8); ui.ux = tbSm(s, 1.2, 1.8); ui.uxo = tbSm(s, 2.1, 2.5); ui.ex = ui.ux * (1 - ui.uxo); ui.u2 = tbSm(s, 2.2, 2.8); ui.env = tbSm(s, 2.4, 2.9);
    var tw = mode === 'auto' ? Math.max(1 - tbSm(s, 0.3, 0.8), tbSm(ui.ex, 0, 0.45)) : (mode === 'wire' ? 1 : 0), tv = mode === 'voxel' ? 1 : 0, f = Math.min(1, dt * (mode === 'auto' ? 12 : 3.5));
    ui.w += (tw - ui.w) * f; ui.v += (tv - ui.v) * f;
    var dark = Math.max(tbSm(ui.v, 0.3, 0.6), mode === 'auto' ? tbSm(ui.ex, 0.2, 0.45) : 0);
    if (Math.abs(dark - ui.dark) > 0.01) { ui.dark = dark; var st = root.style, L = function (a, b) { return Math.round(a + (b - a) * dark); };
      st.setProperty('--tb-glass', 'rgba(' + L(255, 44) + ',' + L(255, 46) + ',' + L(255, 54) + ',' + (0.55 - 0.13 * dark).toFixed(2) + ')'); st.setProperty('--tb-edge', 'rgba(255,255,255,' + (0.8 - 0.55 * dark).toFixed(2) + ')');
      st.setProperty('--tb-ink', dark > 0.5 ? '#F5F5F7' : '#1D1D1F'); st.setProperty('--tb-sub', dark > 0.5 ? '#DDE6FF' : '#48484A'); }
    var colId = (this.state || {}).color || 'stock'; if (colId !== this.dotCol) { var dot = q('[data-tb-dot]'); if (dot) { this.dotCol = colId; dot.style.background = tbSwatch(colId); } }
    this.place(dt, ih, -rr.top);
    if (stage && stage !== this.bound) this.bind(stage);
    if (rr.bottom > 0 && rr.top < ih) {
      if (ui.u2 > 0.5) this.stepSim(dt);
      var gl = q('[data-tb-gl]'), hud = q('[data-tb-hud]'); if (gl && hud && this.solid && this.bound) { if (ui.pull) this.reach(3); this.drawSim(gl, hud, t, dt); }
    }
  }
  renderVals() {
    var self = this, st = this.state || {}, mode = st.mode || 'auto', tab = st.tab || 0, part = st.part || 'head', names = { auto: 'Auto', solid: 'Solid', wire: 'Wireframe', voxel: 'Voxel' };
    var tabs = [
      { label: 'iOS app', title: 'The brain and the controller, on your iPhone.', btn: 'Get the app', note: '[App Store link]' },
      { label: 'Linux image', title: 'Flash an SBC. Drive it from any browser.', btn: 'Download the image', note: '[Supported boards]' },
      { label: 'Repo', title: 'Source, firmware and docs in one place.', btn: 'Open the repo', note: '[Repo URL]' },
      { label: 'Buy', title: 'TinyBot, assembled, $899. TinyBase on its own, $159.', btn: 'Buy now', note: '' },
      { label: 'Print + BOM', title: 'Print the body. Every other part is off the shelf.', btn: 'Print files', btn2: 'BOM', note: '' }
    ], cur = tabs[tab];
    var parts = { base: ['Base', 'Printed chassis on four wheels. Sold on its own as TinyBase.'], spine: ['Spine', 'A T8 lead screw lifts everything above it.'], clav: ['Clavicle', 'Turns the arms and head together. Its neck ends in a 1/4-20 thread.'],
      head: ['Head', 'Two printed shells with an Orbbec 336 and an Orange Pi Zero 3W, on the 1/4-20 neck. Swap in a MagSafe iPhone mount, or any other head.'], arm: ['Arm ×2', 'Left and right are the same part: three bus servos and a rolling wrist.'], grip: ['Gripper ×2', 'Left and right are the same part: one spur gear drives two printed racks.'] };
    return {
      status: st.status || 'Click anything to direct the ringed robot.',
      open: !!st.open, modeName: names[mode],
      toggle: function () { self.setState({ open: !(self.state || {}).open, copen: false }); },
      copen: !!st.copen, ctoggle: function () { self.setState({ copen: !(self.state || {}).copen, open: false }); },
      modes: ['auto', 'solid', 'wire', 'voxel'].map(function (m) { return { label: names[m], on: m === mode, off: m !== mode, pick: function () { self.setState({ mode: m, open: false }); } }; }),
      tabs: tabs.map(function (x, k) { return { label: x.label, on: k === tab, off: k !== tab, pick: function () { self.setState({ tab: k }); } }; }),
      tabTitle: cur.title, tabBtn: cur.btn, tabNote: cur.note, tabBtn2: cur.btn2 || '', hasBtn2: !!cur.btn2,
      colorId: st.color || 'stock', colorName: TB_COLOR_NAMES[st.color || 'stock'],
      col: (function () { var o = {}, cur = st.color || 'stock'; Object.keys(TB_COLOR_NAMES).forEach(function (k) { o[k] = { on: k === cur, pick: function () { if (k === 'mix') self.ui.mixSeed = (self.ui.mixSeed || 3) + 5; self.setState({ color: k }); } }; }); return o; })(),
      item: TB_ITEMS.filter(function (x) { return x.id === (st.item || 'bot'); })[0],
      itemsOpen: !!st.items, itemsToggle: function () { self.setState({ items: !(self.state || {}).items }); },
      items: TB_ITEMS.map(function (x) { return Object.assign({ on: x.id === (st.item || 'bot'), pick: function () { self.setState({ item: x.id, items: false }); self.thumbs(); document.querySelector('.tb-pick').focus(); } }, x); }),
      shop: function (e) { // down to the hardware, with the chosen item's card in view
        e.preventDefault(); self.setState({ copen: false }); var row = document.querySelector('.tb-rowx'), card = row.querySelector('[data-tb-add="' + ((self.state || {}).item || 'bot') + '"]');
        while (card.parentNode !== row) card = card.parentNode; row.scrollLeft = card.offsetLeft - row.firstElementChild.offsetLeft;
        var shop = document.querySelector('[data-tb-shop]'); // below the logo if it's too tall to center
        shop.scrollIntoView({ block: shop.offsetHeight > window.innerHeight - 168 ? 'start' : 'center', behavior: self.still ? 'auto' : 'smooth' }); },
      parts: ['base', 'spine', 'clav', 'head', 'arm', 'grip'].map(function (k) { return { label: parts[k][0], on: k === part, off: k !== part, pick: function () { self.setState({ part: k }); } }; }),
      partName: parts[part][0], partText: parts[part][1]
    };
  }
}

TB.mount(Component, { motion: true });
