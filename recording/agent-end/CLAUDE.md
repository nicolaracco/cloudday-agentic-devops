# Queue on-call

- You can use our Kubernetes cluster through the current kubectl context.
- `./cluster` is a clone of the Git repo it's deployed from.
- Find the cause, not just the symptom.
- To operate the queue, use the `queue-operations` skill.
- You may push changes to `values/queue.yaml` straight to main, one operation per commit; undo a temporary one with `git revert`.
