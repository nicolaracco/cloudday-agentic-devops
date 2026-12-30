# Prompts, and the cycle of a take

What each recorded agent was given. The instruction files, permissions and skills are in the `agent*/` directories.

## Cluster access: typed by hand

```
You can use our Kubernetes cluster through the current kubectl context. `./cluster` is a clone of the Git repo it's deployed from. Jobs on the queue aren't completing. Why?
```

## Pull requests: typed by hand

The context moves to `AGENTS.md`, and the skill is called by name.

```
/propose-a-change Jobs on the queue aren't completing. Why?
```

## The alert starts the agent

Nobody types. `alert-watch.py` builds the first message from the alert's payload in the Prometheus rules API.

1. `up.sh` opens the tunnels, Prometheus included (`127.0.0.1:19090`).
2. `prep.py stall` locks the database, lets the queue fill, and releases the lock.
3. `workspace.sh <variant>` prepares the agent's directory. It runs after the stall: before it, the copy of the Lab Repo shows false drift.
4. `take.sh start NN <variant>` checks that everything is ready and records `alert-watch.py`, which prints `watching alerts…`.
5. The alert fires and the watcher starts the agent. It ignores an alert that became active while the database was still locked.
6. When the agent finishes, archive its transcripts: the next one must not find the earlier investigation.
7. `prep.py restore` drains the queue and trims the pods' logs, so the next take starts clean.

`run-take.sh` does all of this unattended.

Test without a stall or a model call: `alert-watch.py --fake --print-prompt`. `--fake` alone starts a real agent, unless `TEST_CMD` is set (`TEST_CMD='claude --version'`).
