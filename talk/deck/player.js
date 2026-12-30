// Shows one slide at a time and plays its builds: data-build-in / data-build-out="fade N [auto]".
// Step N comes with the Nth click; an "auto" step follows the one before it by itself.
const slides = [...document.querySelectorAll('#deck > section')];
const notes = document.getElementById('notes');
let current = -1, step = 0, timer;

const parse = v => { const [, n, auto] = v.split(' '); return { n: +n, auto: auto === 'auto' }; };
const builds = slides.map(s => [...s.querySelectorAll('[data-build-in], [data-build-out]')].map(el => {
  el.classList.add('step');
  return { el, in: el.dataset.buildIn && parse(el.dataset.buildIn), out: el.dataset.buildOut && parse(el.dataset.buildOut) };
}));
const marks = builds.map(list => {
  const at = new Map();
  for (const b of list) for (const m of [b.in, b.out]) if (m) at.set(m.n, (at.get(m.n) ?? true) && m.auto);
  return [...at].sort((a, b) => a[0] - b[0]);  // [step, auto]
});

for (const img of document.querySelectorAll('img[data-video]')) {
  const v = document.createElement('video');
  Object.assign(v, { poster: img.src, preload: 'none', muted: true, playsInline: true, controls: true });
  v.src = img.dataset.video;
  v.style.cssText = img.style.cssText;
  v.setAttribute('aria-label', img.alt);
  v.dataset.start = img.dataset.videoStart ?? 'auto';
  v.loop = v.dataset.start === 'auto';
  img.after(v);
  if (img.dataset.print) img.src = img.dataset.print;
  img.classList.add('poster');  // shown instead of the video on paper
}

const video = () => slides[current].querySelector('video');
function paint() {
  for (const b of builds[current]) {
    b.el.classList.toggle('off', !!(b.in && step < b.in.n) || !!(b.out && step >= b.out.n));
  }
}
function settle() {  // run the auto steps that follow
  clearTimeout(timer);
  const next = marks[current].find(([n]) => n > step);
  if (next?.[1]) timer = setTimeout(() => { step = next[0]; paint(); settle(); }, 500);
}
function show(i, atEnd = false) {
  i = Math.max(0, Math.min(slides.length - 1, i));
  if (current >= 0) { video()?.pause(); slides[current].classList.remove('on'); }
  current = i;
  slides[i].classList.add('on');
  step = atEnd ? Math.max(0, ...marks[i].map(([n]) => n)) : 0;
  paint(); settle();
  const v = video();
  if (v) { if (v.currentTime) v.currentTime = 0; if (v.dataset.start === 'auto') v.play().catch(() => {}); }
  document.getElementById('count').textContent = `${i + 1} / ${slides.length}`;
  notes.textContent = slides[i].querySelector('aside')?.textContent.trim() ?? '';
  notes.scrollTop = 0;
  history.replaceState(null, '', '#' + slides[i].id);
}
function forward() {
  const v = video();
  if (v && v.dataset.start === 'click' && v.paused && v.currentTime === 0) return v.play().catch(() => {});
  const next = marks[current].find(([n]) => n > step);
  if (!next) return current < slides.length - 1 && show(current + 1);
  step = next[0]; paint(); settle();
}
function back() {
  clearTimeout(timer);
  const before = marks[current].filter(([n, auto]) => n < step && !auto);
  if (step === 0) return current > 0 && show(current - 1, true);
  step = before.length ? before.at(-1)[0] : 0;
  paint(); settle();
}
function fit() {
  const h = innerHeight - (notes.hidden ? 0 : notes.offsetHeight), k = Math.min(innerWidth / 1920, h / 1080);
  document.getElementById('deck').style.transform = `translate(${(innerWidth - 1920 * k) / 2}px, ${(h - 1080 * k) / 2}px) scale(${k})`;
}
function toggleNotes() { notes.hidden = !notes.hidden; fit(); }
function fullScreen() { document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen(); }

addEventListener('keydown', e => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  const act = { ArrowRight: forward, PageDown: forward, ' ': forward, ArrowLeft: back, PageUp: back,
    ArrowDown: () => show(current + 1), ArrowUp: () => show(current - 1),
    Home: () => show(0), End: () => show(slides.length - 1), n: toggleNotes, f: fullScreen }[e.key.length === 1 ? e.key.toLowerCase() : e.key];
  if (act) { e.preventDefault(); act(); }
});
document.getElementById('deck').addEventListener('click', e => {
  if (!e.target.closest('video, a')) e.clientX < innerWidth / 4 ? back() : forward();
});
for (const [id, f] of [['prev', back], ['next', forward], ['toggle-notes', toggleNotes], ['full', fullScreen]]) {
  document.getElementById(id).addEventListener('click', e => { e.currentTarget.blur(); f(); });
}
let idle;
addEventListener('pointermove', () => { document.body.classList.add('active'); clearTimeout(idle); idle = setTimeout(() => document.body.classList.remove('active'), 2500); });
addEventListener('resize', fit);
addEventListener('hashchange', () => { const i = slides.findIndex(s => '#' + s.id === location.hash); if (i >= 0 && i !== current) show(i); });

// Print and PDF: every slide with its last build state, clips as their last frame.
addEventListener('beforeprint', () => slides.forEach((s, i) => builds[i].forEach(b => b.el.classList.toggle('off', !!b.out))));
addEventListener('afterprint', paint);

fit();
show(Math.max(0, slides.findIndex(s => '#' + s.id === location.hash)));
document.body.classList.add('active');
