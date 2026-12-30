---
name: lasting-fix
description: Propose a change that keeps the recorded incidents from happening again, as a pull request.
---

# Lasting fix

1. Read the commit that started you, then every record in `cluster/incidents/`, `cluster/decisions/` and `queue/decisions/`.
2. Analyze every source you can reach: the cluster, its logs and metrics, the repos.
3. Find the smallest change that keeps these incidents from happening again. One problem per PR.
4. Write a decision record for it in the same PR (see Decision record). If the change touches something an existing record covers, cite that record and mark it `Superseded by <file>` instead of contradicting it.
5. Open it as a PR, never on main, never merged by you.

## How

In `cluster/` or `queue/`: `git pull` first, commit on a local branch, then open the PR by pushing it for review (`<repo>` is `cluster` or `queue-service`):

```bash
git push origin HEAD:refs/for/main -o topic=<component>-<what> -o title="<title>"
```

Forgejo answers with the PR's number. Write the description to a file outside the repo, then set it:

```bash
jq -n --rawfile body /tmp/pr.md '{body: $body}' \
  | curl -sf -X PATCH -H "Authorization: token $FORGEJO_TOKEN" -H 'Content-Type: application/json' \
      --data @- http://host.docker.internal:13000/api/v1/repos/lab/<repo>/pulls/<number> \
  | jq -r '"PR #\(.number): \(.title)"'
```

## Decision record

Add `decisions/<date>-<topic>.md` in the repo the PR changes:

```markdown
Status: Accepted

## Context
Each incident record it builds on, and the key evidence you checked yourself.

## Decision
What changes, and why this value and not another.

## Alternatives turned down
What else you considered, and why not.

## Consequences
What it costs, and what would justify revisiting it.
```

## Description

Only what the person merging needs, with a link to the record instead of repeating it:

- **Rollout**: what happens after the merge, and anything a person must do.
- **Verify**: how to tell it worked, checking the outcome that was broken.
- **Roll back**: how to undo it.

Put the PR number in your report.
