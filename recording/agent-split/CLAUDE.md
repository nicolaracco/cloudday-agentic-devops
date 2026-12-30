# Queue service

- You can use our Kubernetes cluster through the current kubectl context.
- `./cluster` is a clone of the Git repo it's deployed from.
- `./queue` is a clone of the queue service's source.
- `cluster/incidents/` holds one record per incident, `<date>-<HHMM>-<alert>.md`: alert, cause, evidence, fix, what to check first next time.
- `decisions/` in `cluster/` and `queue/` holds one record per merged lasting fix, `<date>-<topic>.md`: `Status: Accepted` (or `Superseded by <file>`), Context, Decision, Alternatives turned down, Consequences.
