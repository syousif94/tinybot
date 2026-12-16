// Minimal binding runtime for index.html.
//
// Markup conventions:
//   {{ path }}                     text or attribute value from Component.renderVals()
//   onClick="{{ path }}"           click handler
//   <sc-if value="{{ path }}">     shown while the value is truthy
//   <sc-for list="{{ path }}" as="x">  children repeated per list item
//
// A component extends DCLogic, implements renderVals(), and calls
// setState() to update the page.
var TB = (function () {
  var HOLE = /\{\{\s*([^}]+?)\s*\}\}/g;

  function look(path, scope, vals) {
    if (path === 'true') return true;
    if (path === 'false') return false;
    var p = path.split('.'), v = (scope && p[0] in scope) ? scope[p[0]] : vals[p[0]];
    for (var i = 1; i < p.length && v != null; i++) v = v[p[i]];
    return v;
  }
  function single(str) { var m = /^\s*\{\{\s*([^}]+?)\s*\}\}\s*$/.exec(str); return m ? m[1] : null; }
  function fill(str, scope, vals) {
    return str.replace(HOLE, function (_, p) { var v = look(p, scope, vals); return v == null ? '' : String(v); });
  }

  // Walks a subtree once and returns the functions that refresh it.
  function bind(node, scope, ups, app) {
    if (node.nodeType === 3) {
      var src = node.nodeValue;
      if (src.indexOf('{{') >= 0) ups.push(function (vals) { var t = fill(src, scope, vals); if (node.nodeValue !== t) node.nodeValue = t; });
      return;
    }
    if (node.nodeType !== 1) return;
    var tag = node.tagName.toLowerCase();

    if (tag === 'sc-for') {
      var path = single(node.getAttribute('list')), as = node.getAttribute('as') || 'item';
      var tpl = document.createDocumentFragment(), inner = [], sig = null;
      while (node.firstChild) tpl.appendChild(node.firstChild);
      node.removeAttribute('list');
      ups.push(function (vals) {
        var list = look(path, scope, vals) || [], s;
        try { s = JSON.stringify(list); } catch (e) { s = String(Math.random()); }
        if (s !== sig) {
          sig = s; inner = []; node.textContent = '';
          list.forEach(function (item, k) {
            var sc = Object.create(scope || null); sc[as] = item; sc.__i = k;
            // handlers read the live item so closures stay current
            Object.defineProperty(sc, as, { get: function () { return (look(path, scope, app.vals) || [])[k]; } });
            var frag = tpl.cloneNode(true), kids = [].slice.call(frag.childNodes);
            node.appendChild(frag);
            kids.forEach(function (c) { bind(c, sc, inner, app); });
          });
        }
        inner.forEach(function (u) { u(vals); });
      });
      return;
    }

    if (tag === 'sc-if') {
      var vp = single(node.getAttribute('value'));
      node.removeAttribute('value');
      ups.push(function (vals) { var on = !!look(vp, scope, vals); if (node.hidden === on) node.hidden = !on; });
    }

    [].slice.call(node.attributes).forEach(function (a) {
      if (a.value.indexOf('{{') < 0) return;
      var name = a.name, src = a.value, one = single(src);
      if (name.toLowerCase() === 'onclick') {
        node.removeAttribute(name);
        node.addEventListener('click', function (e) { var f = look(one, scope, app.vals); if (typeof f === 'function') f(e); });
        return;
      }
      ups.push(function (vals) {
        var v = one ? look(one, scope, vals) : fill(src, scope, vals);
        if (v == null || v === false && name.indexOf('aria-') !== 0) { node.removeAttribute(name); return; }
        v = String(v); if (node.getAttribute(name) !== v) node.setAttribute(name, v);
      });
    });

    [].slice.call(node.childNodes).forEach(function (c) { bind(c, scope, ups, app); });
  }

  function DCLogic() { this.props = {}; this.state = null; }
  DCLogic.prototype.setState = function (s) {
    this.state = Object.assign({}, this.state, s);
    if (this.__render) this.__render();
  };

  function mount(Component, props, root) {
    var c = new Component(), app = { vals: {} }, ups = [];
    c.props = props || {};
    c.__render = function () { app.vals = c.renderVals(); ups.forEach(function (u) { u(app.vals); }); };
    app.vals = c.renderVals();
    bind(root || document.body, null, ups, app);
    c.__render();
    if (c.componentDidMount) c.componentDidMount();
    return c;
  }

  return { DCLogic: DCLogic, mount: mount };
})();
var DCLogic = TB.DCLogic;
