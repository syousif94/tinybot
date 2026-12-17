// The cart. The + on a hardware card adds to it and the hero's Order opens it; its button grows the hardware panel into a full-height cart.
// It's kept in this browser. The Worker sets the prices and sends the buyer to Stripe (src/orders.ts).
var TBCart = (function () {
  var KEY = 'tinybot-cart', MAX = 50, $ = function (s) { return document.querySelector(s); };
  var box = $('[data-tb-cart]'), inner = $('.tb-cart-in'), shop = $('[data-tb-shop]'), root = $('[data-tb-root]'), opener = $('[data-tb-cart-open]'), list = $('[data-tb-cart-lines]'),
    form = $('[data-tb-cart-form]'), note = $('[data-tb-cart-note]'), email = $('[data-tb-cart-email]'), pay = $('.tb-pay');
  var lines = [], stripe = null, busy = false, open = false, anim = null, cards = [], picked = $('[data-tb-order]');

  function item(id) { for (var i = 0; i < TB_ITEMS.length; i++) if (TB_ITEMS[i].id === id) return TB_ITEMS[i]; return null; }
  function price(id) { return +item(id).price.replace(/[^0-9.]/g, ''); }
  function money(n) { return '$' + n.toLocaleString('en-US'); }
  function el(tag, cls, text) { var e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }
  function load() {
    var raw = []; try { raw = JSON.parse(localStorage.getItem(KEY)) || []; } catch (e) {}
    lines = (Array.isArray(raw) ? raw : []).filter(function (l) { return l && item(l.item) && TB_COLOR_NAMES[l.color] && l.qty >= 1 && l.qty <= MAX && l.qty % 1 === 0; })
      .map(function (l) { return { item: l.item, color: l.color, qty: l.qty, note: String(l.note || '') }; });
  }
  function save() { try { localStorage.setItem(KEY, JSON.stringify(lines)); } catch (e) {} }
  function count() { return lines.reduce(function (n, l) { return n + l.qty; }, 0); }
  function badge() {
    var n = count(), c = $('[data-tb-cart-count]'); c.hidden = !n; c.textContent = n;
    opener.setAttribute('aria-label', 'Open cart, ' + (n ? n + (n === 1 ? ' item' : ' items') : 'empty'));
    cards.forEach(function (c) { var q = lines.reduce(function (n, l) { return n + (l.item === c.id ? l.qty : 0); }, 0); c.box.classList.toggle('tb-has', q > 0); if (q) c.n.textContent = q; c.less.disabled = !q; c.more.disabled = q >= MAX; });
  }
  function changed() { save(); badge(); totals(); }
  function totals() {
    $('[data-tb-cart-total]').textContent = money(lines.reduce(function (n, l) { return n + price(l.item) * l.qty; }, 0));
    $('[data-tb-cart-kit]').hidden = !lines.some(function (l) { return l.item === 'parts'; });
    form.hidden = !lines.length;
  }
  function button(text, label, run) { var b = el('button', 'tb-step', text); b.type = 'button'; b.setAttribute('aria-label', label); b.addEventListener('click', run); return b; }

  function draw() {
    list.textContent = '';
    if (!lines.length) { list.appendChild(el('p', 'tb-empty', 'Your cart is empty. Press + on anything to add it.')); totals(); return; }
    lines.forEach(function (l) {
      var x = item(l.item), row = el('div', 'tb-entry'), pic, mid = el('div', 'tb-line-mid'), end = el('div', 'tb-line-end');
      row.setAttribute('role', 'group'); row.setAttribute('aria-label', x.name);
      if (x.thumb === 'none') { pic = el('span', 'tb-line-pic'); pic.innerHTML = '<svg aria-hidden="true" width="40" height="40" viewBox="0 0 40 40" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"><path d="M20 5l13 7.5v15L20 35 7 27.5v-15z"></path><path d="M7 12.5L20 20l13-7.5M20 20v15"></path></svg>'; }
      else { pic = el('canvas', 'tb-line-pic'); pic.width = 224; pic.height = 168; pic.setAttribute('aria-hidden', 'true'); pic.setAttribute('data-tb-thumb', x.thumb); pic.setAttribute('data-tb-paint', l.color); }
      mid.appendChild(el('strong', '', x.name)); mid.appendChild(el('span', 'tb-line-sub', x.about));

      var pick = el('label', 'tb-color'), dot = el('span', 'tb-dot'), sel = el('select');
      sel.setAttribute('aria-label', 'Color'); dot.style.background = tbSwatch(l.color);
      Object.keys(TB_COLOR_NAMES).forEach(function (k) { var o = el('option', '', TB_COLOR_NAMES[k]); o.value = k; o.selected = k === l.color; sel.appendChild(o); });
      sel.addEventListener('change', function () { l.color = sel.value; dot.style.background = tbSwatch(l.color); if (x.thumb !== 'none') pic.setAttribute('data-tb-paint', l.color); changed(); });
      pick.appendChild(dot); pick.appendChild(sel); mid.appendChild(pick);
      if (l.item === 'part') {
        var which = el('input', 'tb-which'); which.placeholder = 'Which part?'; which.setAttribute('aria-label', 'Which part?'); which.maxLength = 200; which.required = true; which.value = l.note; which.setAttribute('form', 'tb-cart-form');
        which.addEventListener('input', function () { l.note = which.value; save(); }); mid.appendChild(which);
      }

      var qty = el('div', 'tb-qty'), n = el('span', '', l.qty), cost = el('strong', '', money(price(l.item) * l.qty));
      var step = function (d) { return function () { l.qty = Math.max(1, Math.min(MAX, l.qty + d)); n.textContent = l.qty; less.disabled = l.qty === 1; more.disabled = l.qty === MAX; cost.textContent = money(price(l.item) * l.qty); changed(); }; };
      var less = button('−', 'One fewer', step(-1)), more = button('+', 'One more', step(1)); n.setAttribute('aria-live', 'polite');
      less.disabled = l.qty === 1; more.disabled = l.qty === MAX; qty.appendChild(less); qty.appendChild(n); qty.appendChild(more);
      var gone = el('button', 'tb-remove', 'Remove'); gone.type = 'button'; gone.setAttribute('aria-label', 'Remove ' + x.name);
      gone.addEventListener('click', function () { lines.splice(lines.indexOf(l), 1); changed(); draw(); $('#tb-cart-title').focus({ preventScroll: true }); });
      end.appendChild(cost); end.appendChild(qty); end.appendChild(gone);
      row.appendChild(pic); row.appendChild(mid); row.appendChild(end); list.appendChild(row);
    });
    totals();
  }

  function mode() { // whether the Worker has a Stripe key
    if (stripe !== null) return;
    fetch('/api/cart').then(function (r) { return r.json(); }).then(function (r) {
      stripe = r.stripe; email.hidden = stripe; email.required = !stripe; pay.textContent = stripe ? 'Checkout' : 'Order';
      if (!busy) note.textContent = stripe ? 'Pay with Apple Pay, card and more on Stripe. Ships within the US.' : "Nothing to pay now. We'll email you about payment and delivery.";
    }).catch(function () {});
  }

  // The cart starts exactly over the hardware panel and grows to the window's height.
  function grow(back, done) {
    if (anim) { anim.onfinish = null; anim.cancel(); anim = null; }
    var a = shop.getBoundingClientRect(), b = box.getBoundingClientRect();
    if (!box.animate || matchMedia('(prefers-reduced-motion: reduce)').matches) { if (done) done(); return; }
    var from = { top: a.top + 'px', left: a.left + 'px', width: a.width + 'px', height: a.height + 'px', borderRadius: '34px' },
      to = { top: b.top + 'px', left: b.left + 'px', width: b.width + 'px', height: b.height + 'px', borderRadius: getComputedStyle(box).borderRadius }, o = { duration: 460, easing: 'cubic-bezier(0.3, 0.9, 0.25, 1)' };
    inner.animate(back ? [{ opacity: 1 }, { opacity: 0 }] : [{ opacity: 0 }, { opacity: 0, offset: 0.25 }, { opacity: 1 }], { duration: back ? 180 : 420, fill: back ? 'forwards' : 'none' });
    anim = box.animate(back ? [to, from] : [from, to], o); anim.onfinish = function () { anim = null; if (done) done(); };
  }
  function show() {
    if (open) return; open = true; draw(); mode(); note.classList.remove('tb-bad');
    box.hidden = false; root.classList.add('tb-carting'); root.inert = true; document.documentElement.style.overflow = 'hidden';
    inner.getAnimations && inner.getAnimations().forEach(function (x) { x.cancel(); });
    grow(false); $('#tb-cart-title').focus({ preventScroll: true });
  }
  function hide() {
    if (!open) return; open = false;
    grow(true, function () { box.hidden = true; root.classList.remove('tb-carting'); $('#tb-cart-title').textContent = 'Cart'; });
    root.inert = false; document.documentElement.style.overflow = ''; opener.focus({ preventScroll: true });
  }
  function thanks(text) { lines = []; save(); badge(); show(); $('#tb-cart-title').textContent = 'Your order is in'; list.textContent = ''; list.appendChild(el('p', 'tb-empty', text)); }

  function color() { return picked.getAttribute('data-color') || 'stock'; }
  function bump() { save(); badge(); opener.classList.remove('tb-bump'); void opener.offsetWidth; opener.classList.add('tb-bump'); }
  function find(id) { return lines.filter(function (l) { return l.item === id && l.color === color(); })[0]; }
  function add(id) { // in the color picked in the pill; every replacement part is its own line, since each needs a name
    var same = id !== 'part' && find(id);
    if (same) same.qty = Math.min(MAX, same.qty + 1); else lines.push({ item: id, color: color(), qty: 1, note: '' });
    bump();
  }
  function drop(id) { // one fewer, from the picked color if there is one, otherwise the latest added
    var of = lines.filter(function (l) { return l.item === id; }), l = (id !== 'part' && find(id)) || of[of.length - 1]; if (!l) return;
    if (l.qty > 1) l.qty--; else lines.splice(lines.indexOf(l), 1);
    bump();
  }
  // Each hardware card: a +, with a − and the number in front of it once there's one in the cart.
  [].forEach.call(document.querySelectorAll('[data-tb-add]'), function (b) {
    var id = b.getAttribute('data-tb-add'), name = item(id).name, c = { id: id, box: b, n: el('span', 'tb-n') };
    c.more = button('+', 'Add to cart: ' + name, function () { add(id); }); c.less = button('−', 'One fewer: ' + name, function () { drop(id); if (c.less.disabled) c.more.focus({ preventScroll: true }); });
    c.n.setAttribute('aria-live', 'polite'); b.setAttribute('role', 'group'); b.setAttribute('aria-label', name);
    b.appendChild(c.less); b.appendChild(c.n); b.appendChild(c.more); cards.push(c);
  });
  // The hero's Order puts its item in the cart, unless it's there already, and opens it.
  $('[data-tb-buy]').addEventListener('click', function () { var id = picked.getAttribute('data-item'); if (!find(id)) add(id); show(); });

  form.id = 'tb-cart-form';
  form.addEventListener('submit', function (e) {
    e.preventDefault(); if (busy || !lines.length) return;
    busy = true; pay.disabled = true; note.classList.remove('tb-bad'); note.textContent = stripe ? 'Opening Stripe…' : 'Saving your order…';
    var body = new FormData(form); body.set('lines', JSON.stringify(lines));
    var fail = function (text) { busy = false; pay.disabled = false; note.classList.add('tb-bad'); note.textContent = text; };
    fetch('/api/cart', { method: 'POST', body: body, headers: { accept: 'application/json' } }).then(function (r) { return r.json(); }).then(function (r) {
      if (!r.ok) return fail(r.message);
      if (r.url) { location.href = r.url; return; }
      busy = false; pay.disabled = false; open = false; thanks("We'll email you about payment and delivery.");
    }).catch(function () { fail("That didn't go through. Check your connection and try again."); });
  });
  opener.addEventListener('click', show); $('[data-tb-cart-close]').addEventListener('click', hide);
  document.addEventListener('keydown', function (e) { if (open && e.key === 'Escape') hide(); });
  window.addEventListener('storage', function (e) { if (e.key === KEY) { load(); badge(); if (open) draw(); } });
  // Coming back from Stripe with the browser's back button restores the page as it was left.
  window.addEventListener('pageshow', function (e) { if (e.persisted) { busy = false; pay.disabled = false; stripe = null; mode(); } });
  load(); badge();

  var back = new URLSearchParams(location.search).get('cart'); // from Stripe: "open" if they cancelled, "ordered" if they paid
  if (back === 'open' || back === 'ordered') window.addEventListener('load', function () {
    history.replaceState(null, '', location.pathname);
    setTimeout(function () { shop.scrollIntoView({ block: 'center' }); if (back === 'ordered') thanks('Thank you. Please allow 1–4 weeks for parts, assembly and delivery. Replacement parts and part kits can ship as early as the next day.'); else show(); }, 300);
  });
  return { show: show };
})();
