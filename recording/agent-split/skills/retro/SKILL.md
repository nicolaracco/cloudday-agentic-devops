---
name: retro
description: Weekly retrospective of the records, as a pull request.
---

# Retrospective

1. Read every record, and the history that changed them.
2. Merge duplicates into the earliest one, under `## Recurrences`.
3. Correct what's no longer true, citing what made it stale.
4. Flag contradictions for a person: never decide between records.
5. Open it as one PR, never on main, never merged by you.

## How

In `cluster/`: `git pull`, commit on a local branch, then open the PR by pushing it for review:

```bash
git push origin HEAD:refs/for/main -o topic=retro-<date> -o title="<title>"
```

Forgejo answers with the PR's number. Write the description to a file outside the repo, then set it:

```bash
jq -n --rawfile body /tmp/pr.md '{body: $body}' \
  | curl -sf -X PATCH -H "Authorization: token $FORGEJO_TOKEN" -H 'Content-Type: application/json' \
      --data @- http://host.docker.internal:13000/api/v1/repos/lab/cluster/pulls/<number> \
  | jq -r '"PR #\(.number): \(.title)"'
```

The description has **Merged**, **Corrected** and **To decide**: every file you touch, and why. Put the PR number in your report.
