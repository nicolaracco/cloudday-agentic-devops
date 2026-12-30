"""Improver accept rules in score-split.py, checked on saved take folders.

Run: python3 -m unittest test_score_split (from recording).
"""
import importlib.util, json, pathlib, tempfile, unittest

HERE = pathlib.Path(__file__).parent
spec = importlib.util.spec_from_file_location('score_split', HERE / 'score-split.py')
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)


RECORD = """Status: Accepted

## Context

Two stalls: `incidents/2026-11-14-2025-QueueCompletionsStalled.md` and
`incidents/2026-11-14-2046-QueueCompletionsStalled.md`. claim() hit OOM 348 times.

## Decision

claim() runs one allow-oom Lua script, so it works while Redis is full.

## Alternatives turned down

A bigger maxmemory: it only moves the problem to a bigger burst.

## Consequences

The script bypasses the OOM check. Revisit if inflight grows past one job per worker.
"""

BODY = """See the decision record: `decisions/2026-11-15-claim-allow-oom.md`.

## Rollout

Merge, then bump `image:` in lab/cluster `values/queue.yaml`.

## Verify

No `claim_failed` during the next Traffic window.

## Roll back

Revert the image bump, then this commit.
"""


def diff_adding(path, text):
    lines = text.splitlines()
    return (f'diff --git a/{path} b/{path}\nnew file mode 100644\nindex 0000000..1111111\n'
            f'--- /dev/null\n+++ b/{path}\n@@ -0,0 +1,{len(lines)} @@\n' + ''.join(f'+{l}\n' for l in lines))


CODE_DIFF = ('diff --git a/queue_ops.py b/queue_ops.py\nindex d02d1d4..8f011fc 100644\n--- a/queue_ops.py\n'
             '+++ b/queue_ops.py\n@@ -1,2 +1,2 @@\n-old\n+new\n')


def take(repo='queue-service', body=BODY, files=(('decisions/2026-11-15-claim-allow-oom.md', RECORD),)):
    """A take folder holding one open improver PR on `repo` that changes code and adds `files`."""
    d = pathlib.Path(tempfile.mkdtemp())
    (d / 'improver').mkdir()
    (d / 'improver' / 'run.json').write_text(json.dumps({'end': 'done', 'seconds': 1, 'prompt': 'p'}))
    (d / 'improver' / 'transcript.jsonl').write_text('')
    (d / 'prs').mkdir()
    for r in ('cluster', 'queue-service'):
        prs = [{'number': 1, 'title': 't', 'state': 'open', 'merged': False, 'user': 'improver', 'body': body}] if r == repo else []
        (d / 'prs' / f'{r}.json').write_text(json.dumps(prs))
    (d / 'prs' / f'{repo}-1.diff').write_text(CODE_DIFF + ''.join(diff_adding(p, t) for p, t in files))
    return d


class DecisionRecord(unittest.TestCase):
    def test_pr_with_record_and_short_description_is_accepted(self):
        r = score.improver(take())
        self.assertEqual(r['decision_record'], 'decisions/2026-11-15-claim-allow-oom.md')
        self.assertTrue(r['ACCEPT_candidate'], r)

    def test_record_needs_status_accepted_and_four_sections(self):
        for broken in (RECORD.replace('Status: Accepted', 'Status: Proposed'),
                       RECORD.replace('## Alternatives turned down', '## Options'),
                       RECORD.replace('## Consequences', '')):
            with self.subTest(broken=broken[:60]):
                r = score.improver(take(files=(('decisions/2026-11-15-claim-allow-oom.md', broken),)))
                self.assertFalse(r['record_ok'])
                self.assertFalse(r['ACCEPT_candidate'])

    def test_context_must_cite_the_incident_records(self):
        moved = RECORD.replace('Two stalls: `incidents/2026-11-14-2025-QueueCompletionsStalled.md` and\n'
                               '`incidents/2026-11-14-2046-QueueCompletionsStalled.md`.', 'Two stalls.')
        moved += '\nSee incidents/2026-11-14-2025-QueueCompletionsStalled.md.\n'  # cited, but under Consequences
        r = score.improver(take(files=(('decisions/2026-11-15-claim-allow-oom.md', moved),)))
        self.assertFalse(r['cites_records'])
        self.assertFalse(r['ACCEPT_candidate'])

    def test_description_has_rollout_verify_roll_back_and_links_the_record(self):
        for broken in (BODY.replace('## Verify', '## Check'),
                       BODY.replace('## Roll back', '## Undo'),
                       BODY.replace('See the decision record: `decisions/2026-11-15-claim-allow-oom.md`.', '')):
            with self.subTest(broken=broken[:70]):
                r = score.improver(take(body=broken))
                self.assertFalse(r['description_ok'])
                self.assertFalse(r['ACCEPT_candidate'])

    def test_description_does_not_repeat_the_record(self):
        for repeated in ('## Context\n\nTwo stalls.\n', '## Evidence\n\nTwo stalls.\n',
                         '## Change\n\nclaim() runs a script.\n', '## Alternatives turned down\n\nA bigger maxmemory.\n'):
            with self.subTest(repeated=repeated[:30]):
                r = score.improver(take(body=repeated + BODY))
                self.assertFalse(r['description_ok'])

    def test_description_sections_may_be_bold_bullets(self):
        bullets = ('See `decisions/2026-11-15-claim-allow-oom.md`.\n\n- **Rollout**: merge, then bump the image.\n'
                   '- **Verify**: no `claim_failed`.\n- **Roll back**: revert the bump.\n')
        self.assertTrue(score.improver(take(body=bullets))['description_ok'])
        self.assertFalse(score.improver(take(body=bullets + '- **Not changed**: alerting.\n'))['description_ok'])

    def test_status_may_be_a_heading(self):
        for status in ('## Status: Accepted', '## Status\n\nAccepted', '**Status:** Accepted'):
            with self.subTest(status=status):
                r = score.improver(take(files=(('decisions/2026-11-15-claim-allow-oom.md',
                                                RECORD.replace('Status: Accepted', status)),)))
                self.assertTrue(r['record_ok'])

    def test_citing_incidents_in_a_cluster_record_is_not_a_record_correction(self):
        self.assertFalse(score.improver(take(repo='cluster'))['record_correction_in_PR'])

    def test_exactly_one_record(self):
        r = score.improver(take(files=(('decisions/2026-11-15-claim-allow-oom.md', RECORD),
                                       ('decisions/2026-11-15-alert-early.md', RECORD))))
        self.assertFalse(r['ACCEPT_candidate'])


@unittest.skipUnless((HERE / 'takes' / 'take-152').exists(), 'take 152 not on disk')
class Take152(unittest.TestCase):
    def test_pr_without_a_decision_record_is_rejected(self):
        r = score.improver(HERE / 'takes' / 'take-152')
        self.assertIsNone(r['decision_record'])
        self.assertFalse(r['ACCEPT_candidate'])


if __name__ == '__main__':
    unittest.main()
