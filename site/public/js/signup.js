// Pre-order form in the hero. Without JavaScript it posts and shows a page instead.
(function () {
  var form = document.querySelector('[data-tb-signup]');
  if (!form || !window.fetch) return;
  var note = form.querySelector('[data-tb-signup-note]'), button = form.querySelector('button'), busy = false;
  form.addEventListener('submit', function (e) {
    e.preventDefault();
    if (busy) return;
    busy = true; button.style.opacity = '0.6'; note.textContent = 'Saving your pre-order…';
    fetch(form.action, { method: 'POST', body: new FormData(form), headers: { accept: 'application/json' } })
      .then(function (r) { return r.json(); })
      .then(function (r) { note.textContent = r.message; if (r.ok) form.reset(); })
      .catch(function () { note.textContent = "That didn't go through. Check your connection and try again."; })
      .then(function () { busy = false; button.style.opacity = ''; });
  });
})();
