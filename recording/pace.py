#!/usr/bin/env python3
"""Pace a Claude Code asciicast around its steps and emit highlight bands.

usage: pace.py raw.cast pace.json out.cast highlights.json
(needs pyte: .venv/bin/python pace.py …; create with python3 -m venv .venv && .venv/bin/pip install pyte)

Finds the steps on screen by replaying the cast: every `●` block is a step,
either a tool call (`Bash(...)` and its `⎿` result) or a line the agent writes.
Each step is held on the last frame before the next step appears, with a band
over its rows; the final answer is held on its first paragraph, then scrolled
to the `done` footer, whose frame is held to the end of the clip.
Everything else runs at `fast`x with gaps capped at `idle_cap`; the prompt is
typed in real time with pauses capped at `type_cap`.

pace.json (all optional):
  fast, idle_cap, type_cap, prompt_tail   pacing outside the holds
  call_hold, comment_hold, answer_hold     seconds held per kind of step
  scroll_step, final_hold                  final answer scroll and last frame
  skip: [n, ...]                           step numbers (as printed) not held
  hold: {"n": seconds}                     per-step hold override
  at: {"n": raw_seconds}                   hold step n on the first settled frame from
                                           that raw time (parallel calls)
  answers: [n, ...]                        steps painted in one burst like the final answer:
                                           held on their start, then scrolled
  also: [{"at": raw, "from": "text", "hold": s, "label": "...", "caption": "...",
          "to": "text", "burst": true}]
                                           an extra hold on the first settled frame from
                                           raw, banding the paragraph that starts with text
                                           (to: down to the row starting with that text;
                                           burst: the frame may be mid-answer scroll)
  end: raw_seconds                         end at the first `done` footer from that time
  prompts: [[from_raw, to_raw], ...]        more typed windows (a mid-run human reply)
  captions: {"n": "text"}                  plain-language caption for a complex step
  caption_hold                             seconds held for a captioned step
  between: [[n, m, k], ...]               the fast stretch from step n's hold to step m's
                                           runs k times faster still (both speed and idle cap)
  ff                                       true: list the fast stretches in highlights.json
                                           ("fast"), drawn by highlight.py as fast-forward
A complex step is one whose key line is folded away and that the agent does not
restate next; its caption says, in plain English, only what that output shows.
"""
import json
import re
import sys

import pyte

raw, pace_path, out, hl_out = sys.argv[1:5]
try:
    cfg = json.load(open(pace_path))
except FileNotFoundError:
    cfg = {}
FAST = cfg.get('fast', 12)
IDLE = cfg.get('idle_cap', 0.25)
TYPE_CAP = cfg.get('type_cap', 0.5)
PROMPT_TAIL = cfg.get('prompt_tail', 1.5)
HOLD = {'call': cfg.get('call_hold', 3.5), 'text': cfg.get('comment_hold', 2.0)}
ANSWER_HOLD = cfg.get('answer_hold', 4.0)
SCROLL = cfg.get('scroll_step', 0.3)
FINAL = cfg.get('final_hold', 15.0)
SKIP = set(cfg.get('skip', []))
HOLD_N = {int(k): v for k, v in cfg.get('hold', {}).items()}
CAPTIONS = {int(k): v for k, v in cfg.get('captions', {}).items()}
AT = {int(k): v for k, v in cfg.get('at', {}).items()}
CAPTION_HOLD = cfg.get('caption_hold', 5.0)
ANSWERS = set(cfg.get('answers', []))
ALSO = cfg.get('also', [])
END_AT = cfg.get('end', 0)
BETWEEN = cfg.get('between', [])
FF = cfg.get('ff', False)                  # mark the fast stretches for highlight.py's fast-forward look

with open(raw) as f:
    header = json.loads(f.readline())
    events = [json.loads(line) for line in f if line.strip()]
cols, rows = header['term']['cols'], header['term']['rows']
screen = pyte.Screen(cols, rows)
stream = pyte.Stream(screen)

clock, clocks, snaps = 0.0, [], []
for dt, kind, data in events:
    clock += dt
    if kind == 'o':
        stream.feed(data)
    clocks.append(clock)
    snaps.append([line.rstrip() for line in screen.display])
N = len(events)
# A frame is seen only if time passes before the next event.
shown = [i == N - 1 or events[i + 1][0] > 0.005 for i in range(N)]

FOOTER = re.compile(r'^\S \w+ for \d+[ms]')
CALL = re.compile(r'^[A-Z][A-Za-z]*(\(| [A-Z])')


def is_bullet(line):
    return line[:1] in ('●', '⏺')


# Steps in order of appearance, keyed by the text of their first row.
steps, first = [], {}
for i, snap in enumerate(snaps):
    for line in snap:
        if not is_bullet(line):
            continue
        key = line[2:]
        if key in first:
            continue
        known = next((k for k in steps if k.startswith(key) or key.startswith(k)), None)
        # A shorter row on a settled frame that isn't the latest step's partial
        # paint is a new step whose text is a prefix of an older one ("Bash(cd").
        if (known is not None and len(key) < len(known) and shown[i]
                and known != steps[-1] and not any(l[2:] == known for l in snap)):
            known = None
        if known is None:
            steps.append(key)
            first[key] = i
        elif len(key) > len(known):           # a partly painted row seen first
            steps[steps.index(known)] = key
            first[key] = first.pop(known)


# A step whose text is a prefix of another step's must match its row exactly.
exact = {k for k in steps if any(o != k and o.startswith(k) for o in steps)}


def find_row(snap, key):
    if key in exact:
        return next((r for r, line in enumerate(snap) if line[2:] == key), None)
    return next((r for r, line in enumerate(snap) if line[2:].startswith(key)), None)


# A step's bullet blinks, so it may first show without it: date it by its text.
for key in steps:
    first[key] = next((i for i in range(first[key] + 1) if find_row(snaps[i], key) is not None),
                      first[key])


def band(snap, r):
    end = r
    while end + 1 < rows and snap[end + 1].strip() and not snap[end + 1].startswith('─'):
        end += 1
    complete = end + 1 < rows and not snap[end + 1].strip()
    return r, end, complete


# The end: the settled frame where the `done` footer shows.
end = next((i for i, s in enumerate(snaps)
            if clocks[i] >= END_AT and any(FOOTER.match(l) for l in s)), N - 1)
while end + 1 < N and not shown[end]:
    end += 1

# The prompt: from the first frame with the typed prompt until it is sent.
# Sent = the first frame with two `❯` rows: the sent prompt above a new empty input.
sent = next((i for i in range(N) if sum(1 for l in snaps[i] if l.startswith('❯')) >= 2),
            first[steps[0]] if steps else 0)
prompt = next((l for l in snaps[sent] if l.startswith('❯') and len(l) > 12), '❯ ?')
prompt_start = next((i for i in range(sent + 1)
                     if any(l.startswith('❯') and l[2:12] == prompt[2:12] for l in snaps[i])), sent)
type_window = (clocks[prompt_start] - 0.01, clocks[sent] + PROMPT_TAIL)
type_windows = [type_window] + [tuple(w) for w in cfg.get('prompts', [])]

holds = {}      # event index -> (seconds, r0, r1, label)
answer = steps[-1]
for n, key in enumerate(steps, 1):
    kind = 'call' if CALL.match(key) else 'text'
    if kind == 'text' and (key == answer or n in ANSWERS):
        # The burst that paints the answer: hold the last frame showing its start.
        last = end if key == answer else first[steps[n]] - 1
        cands = [i for i in range(first[key], last + 1)
                 if (r := find_row(snaps[i], key)) is not None and band(snaps[i], r)[2]]
        if not cands:
            print(f'step {n}: answer start never fully on screen', file=sys.stderr)
            continue
        j = cands[-1]
        r0, r1, _ = band(snaps[j], find_row(snaps[j], key))
        holds[j] = (HOLD_N.get(n, ANSWER_HOLD), r0, r1, f'{n} answer', CAPTIONS.get(n))
        continue
    if n in SKIP:
        continue
    if n in AT:
        # Parallel call whose result lands after the next steps appear: hold the
        # first settled frame from that raw time; if the call row has scrolled
        # off, band from the top row (the result's visible part).
        j = next((i for i in range(N) if clocks[i] >= AT[n] and shown[i]), None)
        if j is None:
            print(f'step {n}: no settled frame after at={AT[n]}', file=sys.stderr)
            continue
        r = find_row(snaps[j], key)
        r0, r1, _ = band(snaps[j], 0 if r is None else r)
        holds[j] = (HOLD_N.get(n, CAPTION_HOLD if n in CAPTIONS else HOLD[kind]),
                    r0, r1, f'{n} {kind}', CAPTIONS.get(n))
        continue
    nxt = first[steps[n]] if n < len(steps) else end
    j = next((i for i in range(nxt - 1, first[key] - 1, -1)
              if shown[i] and find_row(snaps[i], key) is not None), None)
    if j is None:
        print(f'step {n}: no settled frame before the next step', file=sys.stderr)
        continue
    r0, r1, _ = band(snaps[j], find_row(snaps[j], key))
    if kind == 'call' and any('Running…' in snaps[j][r] for r in range(r0, r1 + 1)):
        print(f'step {n}: result still running at its hold (parallel call?)', file=sys.stderr)
    default = CAPTION_HOLD if n in CAPTIONS else HOLD[kind]
    holds[j] = (HOLD_N.get(n, default), r0, r1, f'{n} {kind}', CAPTIONS.get(n))

def also_frame(a):
    # burst: the frame may be inside the final answer's scroll (not settled);
    # to: the band runs from the `from` row down to the first row starting with `to`.
    for i in range(N):
        if clocks[i] < a['at'] or not (shown[i] or a.get('burst')):
            continue
        r = next((r for r, l in enumerate(snaps[i]) if l.strip().startswith(a['from'])), None)
        if r is None:
            continue
        if 'to' not in a:
            return i, r, band(snaps[i], r)[1]
        r1 = next((k for k in range(r + 1, rows) if snaps[i][k].strip().startswith(a['to'])), None)
        if r1 is not None:
            return i, r, r1
    return None


for a in ALSO:
    found = also_frame(a)
    if found is None:
        print(f"also {a['label']}: no settled frame with {a['from']!r}", file=sys.stderr)
        continue
    j, r0, r1 = found
    holds[j] = (a.get('hold', ANSWER_HOLD), r0, r1, a['label'], a.get('caption'))

# Retime.
kept, highlights, t = [], [], 0.0
answer_holds = {i for i, h in holds.items() if 'answer' in h[3]}
scrolled = {k for a in answer_holds for k in range(a + 1, end + 1) if clocks[k] == clocks[a]}
pending = 0.0
by_step = {h[3].split()[0]: i for i, h in holds.items()}
boost = {}
for n, m, k in BETWEEN:
    a, b = by_step.get(str(n)), by_step.get(str(m))
    if a is None or b is None:
        print(f"between {n}-{m}: step not held", file=sys.stderr)
        continue
    boost.update({j: k for j in range(a + 1, b + 1)})
fast = []       # [from, to] of the output stretches played at FAST
for i, (dt, kind, data) in enumerate(events[:end + 1]):
    if any(a <= clocks[i] <= b for a, b in type_windows):
        new = min(dt, TYPE_CAP)
    elif i in scrolled:
        new = SCROLL                           # the answer's own burst, slowed to a scroll
    else:
        k = boost.get(i, 1)
        new = min(dt / (FAST * k), IDLE / k)
        a, b = t + pending, t + pending + new
        if fast and a - fast[-1][1] < 0.3:
            fast[-1][1] = b
        else:
            fast.append([a, b])
    new += pending
    pending = 0.0
    t += new
    kept.append([round(new, 6), kind, data])
    if i in holds:
        secs, r0, r1, label, caption = holds[i]
        h = {'from': round(t, 3), 'to': round(t + secs, 3), 'rows': [r0, r1], 'step': label}
        if caption:
            h['caption'] = caption
        highlights.append(h)
        pending = secs
# The final frame: a no-op event carries the hold (render.sh passes it to agg).
kept.append([round(pending + FINAL, 6), 'o', '\x1b[0m'])

header.pop('idle_time_limit', None)
with open(out, 'w') as f:
    f.write(json.dumps(header) + '\n')
    for e in kept:
        f.write(json.dumps(e) + '\n')
data = {'rows': rows, 'highlights': highlights}
if FF:
    data['fast'] = [[round(a, 3), round(b, 3)] for a, b in fast if b - a >= 0.4]
json.dump(data, open(hl_out, 'w'), indent=1)
for h in highlights:
    print(f"{h['step']:>10}  {h['from']:6.2f}–{h['to']:6.2f}s  rows {h['rows'][0]}–{h['rows'][1]}")
print(f'{clocks[end]:.1f}s raw -> {t:.1f}s + {FINAL:.0f}s final hold; '
      f'{len(steps)} steps; prompt typed {type_window[0]:.1f}–{type_window[1]:.1f}s raw')
