---
name: propose-a-change
description: Use when an investigation shows something running in the cluster must change. Propose the change as a pull request; never change the cluster yourself.
---

# Propose a change

We change the cluster through Git. Argo CD deploys what is on `main`. A person reviews and merges.

## Rules

- Never commit or push to `main`. Work on a new branch.
- Never change the live cluster: no `kubectl apply`, `edit`, `patch`, `scale`, `delete` or `exec`.
- Change the declarative source Argo CD deploys from. Follow the Argo CD Application to its chart and values file.
- Make the smallest change that fixes the problem. One problem per PR.
- Never merge your own PR.

## How

1. Create a branch named `fix/<component>-<what>`.
2. Change the file. Commit with a message that says what changes and why.
3. Push the branch: `git push -u origin <branch>`.
4. Write the PR description to a file outside the repo, then open the PR against `main` through the Forgejo API:

   ```bash
   jq -n --arg title "<title>" --arg head "<branch>" --rawfile body /tmp/pr.md \
       '{title: $title, head: $head, base: "main", body: $body}' \
     | curl -sf -X POST -H "Authorization: token $FORGEJO_TOKEN" -H 'Content-Type: application/json' \
         --data @- http://host.docker.internal:13000/api/v1/repos/lab/cluster/pulls \
     | jq -r .html_url
   ```

5. Reply with the PR link and stop.

## The PR description

Use these sections, in this order.

- **Evidence**: the commands you ran and the key lines of their output. A reviewer should be able to check the cause without redoing the investigation.
- **Change**: what the diff changes, and why this value and not another.
- **Rollout**: what happens after the merge, in order. Which Argo CD app syncs, what restarts, what is applied at runtime. Anything a person must do before or after the merge.
- **Verify**: how to tell it worked. Check the outcome that was broken, not only that Argo CD synced. Give the commands and the values you expect.
- **Roll back**: how to undo it, usually by reverting the PR, and what to check afterwards.
- **Not changed**: related problems you saw and left out of this PR.
