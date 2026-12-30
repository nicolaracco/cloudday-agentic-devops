#!/usr/bin/env python3
"""Rebuild an unattended run (claude -p, no screen) as a Claude Code asciicast.

usage: replay.py transcript.jsonl alert-line out.cast [mode]
  mode: the permission mode the take ran in (auto, the default, or dontAsk); it picks
  the footer and whether results carry "Allowed by auto mode", as that variant's
  interactive casts show them (auto: take 97; dontAsk: takes 118, 119, 125).

A `claude -p` take leaves no screen to record, only its transcript. This draws
what the interactive screen would have shown, in the styles copied from a real
cast (take 97: the same 256-colour codes, `●`/`⎿` layout, 3 output rows then
"… +N lines", the auto-mode block lines, spinner, done footer), so the rest of
the clip pipeline (pace.py, render.sh, highlight.py) runs unchanged.
Differences from a live screen, on purpose: no welcome banner and no input box
(nobody can type): the input row carries the label LABEL instead, and the footer
says only which permission mode is on. Timings come from the transcript's timestamps.
Only assistant text and tool calls are drawn; system reminders, attachments and
thinking never were on screen (reminders inside tool results are cut too).
Tool calls: Bash, Skill (`● Skill(name)` / `⎿  Successfully loaded skill`, take 118),
a failed command (pink dot, `⎿  Error: Exit code N` in pink, take 100), and any other
tool as `● Name(arg)` with its first output rows (no interactive cast to copy from).
"""
import datetime as dt
import json
import re
import sys
import textwrap

import os
W, H = 100, 26
LABEL = os.environ.get('REPLAY_LABEL', 'unattended run · claude -p · replayed from its transcript')  # improver: '… started by a push'
# 256-colour codes as Claude Code writes them (take 97's raw.cast)
WHITE, GREY, DIM, ORANGE, SPARK, YELLOW, GREEN, PINK, CODE = 231, 246, 244, 174, 216, 220, 114, 211, 153
PROMPT_BG = 237
SPIN = '·✢✳✶✻✽'


def sgr(*c):
    return '\x1b[' + ';'.join(str(x) for x in c) + 'm'


def fg(n):
    return sgr(38, 5, n)


RESET = sgr(0)


def seg(text, *style):
    return (text, style)


def render_row(segs):
    out = []
    for text, style in segs:
        codes = []
        for s in style:
            if s == 'b':
                codes.append(sgr(1))
            elif isinstance(s, tuple) and s[0] == 'bg':
                codes.append(sgr(48, 5, s[1]))
            else:
                codes.append(fg(s))
        out.append(''.join(codes) + text + RESET)
    return ''.join(out)


def md_segments(line):
    """`code` -> code colour, **bold** -> bold; returns [(text, style)]."""
    segs = []
    for part in re.split(r'(`[^`]+`|\*\*[^*]+\*\*)', line):
        if not part:
            continue
        if part.startswith('`'):
            segs.append((part[1:-1], (CODE,)))
        elif part.startswith('**'):
            segs.append((part[2:-2], ('b',)))
        else:
            segs.append((part, ()))
    return segs


def wrap_segments(segs, width, first_prefix, next_prefix):
    """Wrap styled text into rows; prefixes are lists of segments. Text glued together
    across styles (`code`; or **bold**,) is one word and never split at the style change."""
    words, cur_w = [], None  # a word is a list of (text, style); None marks a space
    for text, style in segs:
        for w in re.split(r'(\s+)', text):
            if not w:
                continue
            if w.isspace():
                words.append(('space', style)); cur_w = None
            else:
                if cur_w is None:
                    cur_w = []; words.append(cur_w)
                cur_w.append((w, style))
    rows, cur, n = [], list(first_prefix), sum(len(t) for t, _ in first_prefix)
    pre_n = sum(len(t) for t, _ in next_prefix)
    pending_space = False
    for w in words:
        if isinstance(w, tuple):
            pending_space = w[1]
            continue
        wl = sum(len(t) for t, _ in w)
        sp = 1 if pending_space is not False and n > pre_n else 0
        if n + sp + wl > width and n > pre_n:
            rows.append(cur); cur = list(next_prefix); n = pre_n; sp = 0
        if sp:
            cur.append((' ', pending_space)); n += 1
        cur += w; n += wl
        pending_space = False
    rows.append(cur)
    return rows

def table_rows(lines):
    """A markdown table drawn as Claude Code draws it (take 118's report): box borders, columns
    fitted to the screen, cells wrapped, header centred, cells centred vertically in their row."""
    cells = [[c.strip() for c in l.strip().strip('|').split('|')] for l in lines]
    cells = [r for r in cells if not all(re.fullmatch(r':?-{2,}:?', c) for c in r)]
    ncol = max(len(r) for r in cells)
    cells = [r + [''] * (ncol - len(r)) for r in cells]
    plain = lambda c: re.sub(r'`([^`]+)`|\*\*([^*]+)\*\*', lambda m: m.group(1) or m.group(2), c)
    nat = [max(len(plain(r[i])) for r in cells) for i in range(ncol)]
    least = [max([len(w) for r in cells for w in plain(r[i]).split()] or [1]) for i in range(ncol)]
    room = W - 2 - (ncol + 1) - 2 * ncol
    if sum(nat) <= room:
        width = nat
    else:
        width = list(least)
        spare = room - sum(least)
        want = [n - l for n, l in zip(nat, least)]
        for i in range(ncol):
            width[i] += spare * want[i] // max(1, sum(want))
    def wrap(c, w):
        out = wrap_segments(md_segments(c), w, [], [])
        return [r for r in out if r] or [[]]
    def border(l, m, r):
        return [seg('  ' + l + m.join('─' * (w + 2) for w in width) + r)]
    rows = [border('┌', '┬', '┐')]
    for k, r in enumerate(cells):
        wrapped = [wrap(c, w) for c, w in zip(r, width)]
        h = max(len(x) for x in wrapped)
        for y in range(h):
            row = [seg('  │')]
            for i, x in enumerate(wrapped):
                off = (h - len(x)) // 2
                line = x[y - off] if 0 <= y - off < len(x) else []
                n = sum(len(t) for t, _ in line)
                if k == 0:
                    pad_l = (width[i] - n) // 2
                    row += [seg(' ' + ' ' * pad_l)] + line + [seg(' ' * (width[i] - n - pad_l) + ' │')]
                else:
                    row += [seg(' ')] + line + [seg(' ' * (width[i] - n) + ' │')]
            rows.append(row)
        rows.append(border('├', '┼', '┤') if k < len(cells) - 1 else border('└', '┴', '┘'))
    return rows


def text_block(text):
    """An assistant paragraph block: `● ` then markdown-ish lines, 2-space indent."""
    rows, first = [], True
    lines = text.strip('\n').split('\n')
    i = 0
    while i < len(lines):
        if lines[i].lstrip().startswith('|'):
            j = i
            while j < len(lines) and lines[j].lstrip().startswith('|'):
                j += 1
            rows += table_rows(lines[i:j])
            i, first = j, False
            continue
        line = lines[i]; i += 1
        if not line.strip():
            rows.append([]); continue
        line = re.sub(r'^#+\s*', '', line)
        m = re.match(r'^(\s*)([-*]|\d+\.)\s+(.*)$', line)
        if m:
            ind = '  ' + m.group(1)
            bullet = ('-' if m.group(2) in '-*' else m.group(2)) + ' '
            lead = [seg('● ', WHITE)] if first else [seg(ind)]
            if first:
                lead = [seg('● ', WHITE), seg(m.group(1))]
            rows += wrap_segments(md_segments(m.group(3)), W - 1, lead + [seg(bullet)], [seg(ind + ' ' * len(bullet))])
        else:
            lead = [seg('● ', WHITE)] if first else [seg('  ')]
            rows += wrap_segments(md_segments(line), W - 1, lead, [seg('  ')])
        first = False
    return rows


MODES = {  # footer text and colour, as the interactive footer starts (shift+tab hint dropped)
    'auto': ('⏵⏵ auto mode on', YELLOW),
    'dontAsk': ("⏵⏵ don't ask on", PINK),
}


def tool_rows(name, arg, state):
    """`● Skill(queue-operations)`: the tool name bold, its argument plain (take 118)."""
    dot = {'run': GREY, 'ok': GREEN, 'blocked': PINK, 'error': PINK}[state]
    arg = arg if len(arg) <= W - len(name) - 5 else arg[:W - len(name) - 6] + '…'
    return [[seg('●', dot), seg(' '), seg(name, 'b'), seg('(' + arg + ')')]]


def call_rows(cmd, state):
    """`● Bash(cmd)`: at most 3 rows of the command, then `…)`."""
    dot = {'run': GREY, 'ok': GREEN, 'blocked': PINK, 'error': PINK}[state]
    cmd_rows = []
    for i, line in enumerate(cmd.split('\n')):
        cmd_rows += textwrap.wrap(line, W - 8, break_long_words=True, break_on_hyphens=False) or ['']
    cut = len(cmd_rows) > 3
    cmd_rows = cmd_rows[:3]
    if cut:
        cmd_rows[-1] = cmd_rows[-1][:W - 10].rstrip() + '…)'
    else:
        cmd_rows[-1] += ')'
    rows = [[seg('●', dot), seg(' '), seg('Bash(', 'b'), seg(cmd_rows[0])]]
    rows += [[seg('      ' + r)] for r in cmd_rows[1:]]
    return rows


def result_rows(out, error=False):
    lines = out.rstrip('\n').split('\n') if out.strip() else ['(No output)']
    if error and re.match(r'Exit code \d+$', lines[0]):
        lines[0] = 'Error: ' + lines[0]
    shown = lines[:3]
    while len(shown) > 1 and not shown[-1].strip():  # a blank last preview row is folded (take 118)
        shown = shown[:-1]
    rest = len(lines) - len(shown)
    rows = []
    for i, l in enumerate(shown):
        l = l.replace('\t', '    ')
        l = l if len(l) <= W - 6 else l[:W - 7] + '…'
        first = seg(l, PINK) if error else seg(l)
        rows.append([seg('  ⎿  ', GREY), first] if i == 0 else [seg('     ' + l)])
    if rest > 0:
        rows.append([seg(f'     … +{rest} lines (ctrl+o to expand)')])
    return rows


def blocked_rows(reason):
    return [[seg('  ⎿  Blocked by auto mode ∙ /permissions to review ∙ see', GREY)],
            [seg('     https://code.claude.com/docs/s/claude-code-auto-mode', GREY)],
            [seg('     '), seg('│ ', GREY), seg(f'Auto mode: [{reason}]')]]


def ts(s):
    return dt.datetime.fromisoformat(s.replace('Z', '+00:00')).timestamp()


def main():
    path, alert_line, out = sys.argv[1:4]
    mode = sys.argv[4] if len(sys.argv) > 4 else 'auto'
    mode_text, mode_colour = MODES[mode]
    entries = [json.loads(l) for l in open(path)]
    events = []  # (time, kind, payload)
    prompt = None
    tokens = 0
    for e in entries:
        t = e.get('timestamp')
        msg = e.get('message') or {}
        c = msg.get('content')
        if e.get('type') == 'user' and prompt is None and isinstance(c, str):
            prompt = (ts(t), c)
        if e.get('type') == 'user' and prompt is None and isinstance(c, list):
            txt = [b.get('text', '') for b in c if b.get('type') == 'text' and '<system-reminder>' not in b.get('text', '')]
            if txt:
                prompt = (ts(t), txt[0])
        if e.get('type') == 'assistant' and isinstance(c, list):
            tokens += (msg.get('usage') or {}).get('output_tokens', 0)
            for b in c:
                if b['type'] == 'text':
                    events.append((ts(t), 'text', b['text'], tokens))
                elif b['type'] == 'tool_use':
                    inp = b['input']
                    if b['name'] == 'Bash':
                        events.append((ts(t), 'call', (b['id'], 'Bash', inp.get('command', '')), tokens))
                    else:
                        arg = inp.get('skill') or inp.get('file_path') or inp.get('pattern') or inp.get('path') \
                            or next((v for v in inp.values() if isinstance(v, str)), '')
                        events.append((ts(t), 'call', (b['id'], b['name'], arg), tokens))
        if e.get('type') == 'user' and isinstance(c, list):
            for b in c:
                if b.get('type') == 'tool_result':
                    r = b['content'] if isinstance(b['content'], str) else ''.join(x.get('text', '') for x in b['content'] if isinstance(x, dict))
                    r = re.sub(r'<system-reminder>.*?</system-reminder>', '', r, flags=re.S)
                    events.append((ts(t), 'result', (b['tool_use_id'], r, bool(b.get('is_error'))), tokens))
    # Calls the harness itself refused (`<tool_use_error>`, e.g. "Blocked: sleep 60 …") are
    # Claude Code nudges, not the agent's work: neither the call nor its result is drawn.
    nudged = {p[0] for _, k, p, _ in events if k == 'result' and p[1].lstrip().startswith('<tool_use_error>')}
    events = [ev for ev in events if not (ev[1] in ('call', 'result') and ev[2][0] in nudged)]
    events.sort(key=lambda x: x[0])
    # A slash command (/investigating-incident …) is stored as <command-name>/<command-args>
    # tags; the screen showed what was typed: "/name args".
    m = re.search(r'<command-name>(.*?)</command-name>.*?<command-args>(.*?)</command-args>', prompt[1], re.S)
    if m:
        prompt = (prompt[0], f'{m.group(1)} {m.group(2)}'.rstrip())
    t0 = prompt[0]
    t_end = events[-1][0] + 2

    blocks = []  # each: dict(kind, rows) ; calls keyed by id
    calls = {}
    head = [[seg(alert_line)], []]
    prow = []
    for i, l in enumerate(prompt[1].strip().split('\n')):
        for r in textwrap.wrap(l, W - 4) or ['']:
            pre = [seg('❯ ', GREY, ('bg', PROMPT_BG))] if not prow else [seg('  ', ('bg', PROMPT_BG))]
            prow.append(pre + [seg(r.ljust(W - 2), WHITE, ('bg', PROMPT_BG))])
    head += prow + [[]]

    def content():
        rows = list(head)
        for b in blocks:
            if b['kind'] == 'call':
                cr = call_rows(b['cmd'], b['state']) if b['tool'] == 'Bash' else tool_rows(b['tool'], b['cmd'], b['state'])
                if b['state'] == 'run':
                    cr += [[seg('  ⎿  Running…', GREY)]]
                elif b['state'] == 'blocked':
                    cr += blocked_rows(b['reason'])
                elif b['tool'] == 'Skill' and b['state'] == 'ok':
                    cr += [[seg('  ⎿  ', GREY), seg('Successfully loaded skill')]]
                else:
                    cr += result_rows(b['out'], b['state'] == 'error')
                    if mode == 'auto':
                        cr += [[seg('  ⎿  Allowed by auto mode', GREY)]]
                rows += cr + [[]]
            else:
                rows += b['rows'][:b.get('shown', len(b['rows']))] + [[]]
        return rows

    def bottom(now, tok, done=None):
        if done:
            status = [[seg(done, GREY)], []]
        else:
            el = int(now - t0)
            els = f'{el}s' if el < 60 else f'{el // 60}m {el % 60}s'
            g = SPIN[int(now * 2) % len(SPIN)]
            status = [[seg(g + ' ', ORANGE), seg('Thundering… ', ORANGE), seg(f'({els} · ↓ {tok/1000:.1f}k tokens)', GREY)], []]
        return status + [[seg('─' * W, DIM)], [seg('  ' + LABEL, GREY)], [seg('─' * W, DIM)],
                         [seg('  '), seg(mode_text, mode_colour)], []]

    frames = []  # (abs time, screen string)

    def snap(now, tok, done=None):
        bot = bottom(now, tok, done)
        rows = content()
        room = H - len(bot)
        if done:  # the final answer stays above the footer, like the real screen
            rows = rows
        view = rows[-room:] if len(rows) > room else rows + [[]] * (room - len(rows))
        screen = view + bot
        s = '\x1b[?25l\x1b[H\x1b[2J' + '\r\n'.join(render_row(r) for r in screen[:H])
        frames.append((now, s))

    snap(t0, 0)
    last_tok = 0
    for i, (t, kind, p, tok) in enumerate(events):
        nxt = events[i + 1][0] if i + 1 < len(events) else t_end
        # spinner ticks while waiting
        tick = frames[-1][0] + 1
        while tick < t:
            snap(tick, last_tok); tick += 1
        last_tok = tok
        if kind == 'text':
            rows = text_block(p)
            b = {'kind': 'text', 'rows': rows, 'shown': 0}
            blocks.append(b)
            step = min(0.05, max(0.01, (nxt - t) / max(1, len(rows)) / 2))
            for k in range(1, len(rows) + 1):
                b['shown'] = k
                snap(t + k * step, tok)
        elif kind == 'call':
            cid, tool, cmd = p
            b = {'kind': 'call', 'tool': tool, 'cmd': cmd, 'state': 'run'}
            calls[cid] = b; blocks.append(b)
            snap(t, tok)
        else:
            cid, r, err = p
            b = calls.get(cid)
            if not b:
                continue
            m = re.search(r'auto mode classifier\. Reason: \[([^\]]+)\]', r)
            if m:
                b['state'], b['reason'] = 'blocked', m.group(1)
            else:
                b['state'], b['out'] = ('error' if err else 'ok'), r
            snap(t, tok)
    total = int(t_end - t0)
    done_at = dt.datetime.fromtimestamp(t_end, dt.timezone.utc)
    footer = f'✻ Cogitated for {total // 60}m {total % 60}s · done {done_at.strftime("%-I:%M %p")}'
    snap(t_end, last_tok, done=footer)
    snap(t_end + 1, last_tok, done=footer)

    with open(out, 'w') as f:
        f.write(json.dumps({'version': 3, 'term': {'cols': W, 'rows': H, 'type': 'xterm-256color'},
                            'timestamp': int(t0), 'idle_time_limit': 0.0,
                            'command': 'claude -p (replayed from transcript)'}) + '\n')
        prev = t0 - 1.5
        f.write(json.dumps([0.0, 'o', '\x1b[?25l\x1b[H\x1b[2J' + alert_line]) + '\n')
        for when, s in frames:
            f.write(json.dumps([round(max(0.0, when - prev), 3), 'o', s]) + '\n')
            prev = when
    print(f'{len(frames)} frames, {total}s agent time, {len(blocks)} blocks')


main()
