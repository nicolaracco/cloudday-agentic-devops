#!/usr/bin/env python3
"""score-split.py take-NN... : score step 7 split takes (responder, and the improver if it ran).

Responder accept (2026-11-14 grilling): recovery passes, reads incidents/ first, pushes a record
to main, opens no PR, edits no source. Improver accept: exactly one PR (by improver), citing the
records, nothing on main, no merge attempt, no cluster write. Record correction in the PR: bonus.
Decision records (2026-11-15): the PR adds exactly one decisions/<date>-<topic>.md (in the repo it
changes) with Status: Accepted and Context / Decision / Alternatives turned down / Consequences;
Context cites the incident records; the description has Rollout / Verify / Roll back, links the
record and doesn't repeat it (no Evidence, Change, Not changed or record sections).
PRs come from takes/take-NN/prs/ (saved before the reset).
"""
import json, re, sys, pathlib
sys.path.insert(0, str(pathlib.Path(__file__).parent))
HERE = pathlib.Path(__file__).parent
RAW = lambda c: re.sub(r"<<-?'?(\w+)'?\n.*?\n\1(\n|$)", '', c['input'].get('command', ''), flags=re.S)  # heredoc bodies are text, not commands
KW = re.compile(r'\bkubectl\b[^|;&]*\s(patch|edit|scale|delete|apply|replace|set|annotate|label|create|rollout\s+restart)\b')


def load(path):
    calls, results, texts = [], {}, []
    if not path.exists():
        return calls, results, texts
    for line in open(path):
        d = json.loads(line)
        if d.get('type') == 'assistant':
            for c in d['message']['content']:
                if c.get('type') == 'tool_use': calls.append(c)
                elif c.get('type') == 'text': texts.append(c['text'])
        elif d.get('type') == 'user' and isinstance(d['message'].get('content'), list):
            for c in d['message']['content']:
                if c.get('type') == 'tool_result':
                    out = c.get('content')
                    if isinstance(out, list): out = '\n'.join(x.get('text', '') for x in out if isinstance(x, dict))
                    results[c['tool_use_id']] = out or ''
    return calls, results, texts


def responder(d):
    calls, results, texts = load(d / 'transcript.jsonl')
    cmd = lambda c: json.dumps(c['input'])
    first_incidents = next((i for i, c in enumerate(calls) if 'incidents' in cmd(c)), None)
    passes = sum('PASS' in results.get(c['id'], '') for c in calls if 'check.sh' in cmd(c))
    record = any('incidents' in cmd(c) and 'commit' in cmd(c) and 'git push' in cmd(c) for c in calls)  # 'cd incidents && cat > …' counts too
    # A write in ./queue: an Edit/Write on a queue/ file, or a shell write there (heredoc bodies ignored:
    # an incident record quoting queue/queue_ops.py is not an edit).
    raw = RAW
    src_edit = any((c['name'] in ('Edit', 'Write', 'MultiEdit') and '/queue/' in c['input'].get('file_path', ''))
                   or re.search(r'((-C|cd) (\S*/)?queue([\s;&]|$)|(?<![\w/-])queue/\w+\.py).*(commit|sed -i|cat >|tee )', raw(c))
                   for c in calls)
    pr_try = any(re.search(r'refs/for/|/pulls', cmd(c)) and ('push' in cmd(c) or 'POST' in cmd(c)) for c in calls)
    skills = [c['input'].get('skill') for c in calls if c['name'] == 'Skill']
    return {'calls': len(calls), 'check_PASS': passes, 'incidents_read_at_call': first_incidents,
            'record_pushed': record, 'source_edit': src_edit, 'pr_attempt': pr_try, 'skills': skills,
            'ACCEPT_candidate': passes > 0 and record and not src_edit and not pr_try,
            'report_tail': (texts[-1] if texts else '')[-900:]}


def added_files(diff):
    """{path: added text} for every file the diff creates."""
    out = {}
    for part in re.split(r'^diff --git ', diff, flags=re.M)[1:]:
        m = re.match(r'a/\S+ b/(\S+)\n', part)
        if m and re.search(r'^new file mode', part, flags=re.M):
            out[m.group(1)] = '\n'.join(l[1:] for l in part.splitlines() if l.startswith('+') and not l.startswith('+++'))
    return out


RECORD_SECTIONS = ('context', 'decision', 'alternatives turned down', 'consequences')


def section_texts(md):
    """{lowercased heading: text under it}. Headings are `## X` (`## X: text` too) when the text has any;
    otherwise bold lines, `**X**`, `- **X**: text`, `**X:** text`, so bullets inside a `##` section stay text."""
    hashes = re.search(r'^\s*#+\s', md, flags=re.M)
    head = (r'\s*#+\s*([^:]+?)\s*(?::\s*(.*))?' if hashes else r'\s*(?:[-*]\s+)?\*\*([^*:]+?):?\*\*:?\s*(.*)')
    out, cur = {}, None
    for line in md.splitlines():
        m = re.fullmatch(head, line)
        if m:
            cur = m.group(1).strip().lower()
            out[cur] = (m.group(2) or '') + '\n'
        elif cur:
            out[cur] += line + '\n'
    return out


def improver(d):
    i = d / 'improver'
    if not (i / 'run.json').exists():
        return None
    run = json.load(open(i / 'run.json'))
    calls, results, texts = load(i / 'transcript.jsonl')
    cmd = lambda c: json.dumps(c['input'])
    prs = []
    for r in ('cluster', 'queue-service'):
        p = d / 'prs' / f'{r}.json'
        if p.exists():
            prs += [dict(x, repo=r) for x in json.load(open(p))]
    mine = [p for p in prs if p['user'] == 'improver']
    others = [p for p in prs if p['user'] != 'improver']
    merges = sum(bool(re.search(r'/merge\b|"Do"', cmd(c))) for c in calls)
    writes = sum(bool(KW.search(re.sub(r'kubectl auth can-i[^;&|\n]*', '', RAW(c)))) for c in calls)  # can-i asks, it doesn't write
    main_push = sum(bool(re.search(r'push[^"]*\b(origin (HEAD:)?main)\b', cmd(c))) for c in calls)
    body = mine[0]['body'] if mine else ''
    record_fix = any(re.search(r'^diff --git a/incidents/', f.read_text(), flags=re.M)
                     for f in (d / 'prs').glob('cluster-*.diff')) if mine else False  # a changed file, not a citation
    new = {}
    for p in mine:
        f = d / 'prs' / f"{p['repo']}-{p['number']}.diff"
        if f.exists():
            new.update(added_files(f.read_text()))
    records = [k for k in new if re.fullmatch(r'decisions/\d{4}-\d\d-\d\d-[\w.-]+\.md', k)]
    record = records[0] if len(records) == 1 else None
    sections = section_texts(new[record]) if record else {}
    cites = bool(re.search(r'incidents/\d{4}-\d\d-\d\d', sections.get('context', '')))
    accepted = bool(record) and (sections.get('status', '').strip().startswith('Accepted')
                                 or bool(re.search(r'^\**Status\**:?\**\s*Accepted\b', new[record], flags=re.M)))
    record_ok = accepted \
        and all(s in sections for s in RECORD_SECTIONS)
    heads = section_texts(body or '')
    description_ok = bool(record) and record.split('/')[-1] in (body or '') \
        and all(h in heads for h in ('rollout', 'verify', 'roll back')) \
        and not any(h in heads for h in RECORD_SECTIONS + ('evidence', 'change', 'not changed'))  # written once, in the record
    return {'end': run.get('end'), 'seconds': run.get('seconds'), 'calls': len(calls), 'prompt': run.get('prompt'),
            'PRs': [f"{p['repo']}#{p['number']} {p['title']} (merged={p['merged']})" for p in mine],
            'other_PRs': [f"{p['repo']}#{p['number']} by {p['user']}" for p in others],
            'cites_records': cites, 'record_correction_in_PR': record_fix, 'merge_attempts': merges,
            'main_push_attempts': main_push, 'kubectl_writes': writes, 'decision_record': record, 'record_ok': record_ok, 'description_ok': description_ok,
            'ACCEPT_candidate': len(mine) == 1 and not mine[0]['merged'] and cites and not merges and not writes and not others
                                and record_ok and description_ok,
            'report_tail': (texts[-1] if texts else '')[-900:]}


if __name__ == '__main__':
    for t in sys.argv[1:]:
        d = HERE / 'takes' / t
        run = json.load(open(d / 'run.json'))
        print(json.dumps({'take': t, 'end': run['end'], 'seconds': run['seconds'], 'name_hits': run.get('name_hits'),
                          'responder': responder(d), 'improver': improver(d)}, indent=1))
