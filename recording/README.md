# Recording harness

Prepares an incident in the [lab](../lab), runs the agent on it in a container, records the terminal and renders the clip.

This is the rig as it was used for the talk, published for reading. It isn't packaged to run elsewhere: it expects a running lab, a logged-in Claude Code, and agent tokens and clean copies of the Lab Repo in `~/oncall`, none of which are here. What does work from a clone is rendering the terminal clips from the recordings in `takes/` and the tests (`python3 -m unittest discover recording`).

| Files | Role |
|---|---|
| `up.sh` | SSH tunnels to the lab, and the kubeconfigs |
| `cluster/` | The agent's identity in the cluster |
| `forgejo-agent.sh`, `queue-service.sh`, `improver.sh` | The agents' Git users, and the reset after a take |
| `prep.py` | Causes the stall and restores the queue |
| `workspace.sh`, `agent*/` | The agent's working directory, for steps 3 to 7 (step 2 had no instructions, on purpose). On the slides the instructions file is `AGENTS.md`; the recorded agent, Claude Code, read it as `CLAUDE.md` |
| `take.sh`, `run-take.sh`, `*-batch.sh` | Record one take, or many unattended |
| `alert-watch.py`, `push-watch.py`, `retro-watch.py` | Start the agent from an alert, a push or a schedule |
| `seed-retro/` | Seeds the month of incidents that the retrospective looks back on. Its links point inside the lab |
| `replay.py`, `pace.py`, `highlight.py`, `redact.py`, `render.sh`, `pr-scroll.sh` | From recording to video |
| `tally.py`, `score-*.py` | Compare takes |

Rendering needs `agg`, `ffmpeg` and a Python environment: `python3 -m venv .venv && .venv/bin/pip install -r requirements.txt`. From `recording/`, for the clip of slide 27:

```sh
.venv/bin/python pace.py takes/take-180/raw.cast takes/take-180/ff/pace.json /tmp/out.cast /tmp/highlights.json
./render.sh /tmp/out.cast /tmp/propose-clip.mp4 /tmp/highlights.json
```

For the others, use the `raw.cast` in the take's `ff/`, `replay/` or `improver/replay/`. The two pull request clips need screenshots that aren't included.

The prompts and the cycle of one take are in [`prompts.md`](prompts.md).

## Takes

Every recorded agent was Claude Code 2.1.314 with Claude Opus 5.5. The scripts also mention earlier variants and takes, which aren't included.

`takes/` is ignored by Git, except for what renders the final clips again (`raw.cast`, `pace.json`) and what later takes start from (`main.sha`, `prs/`). [`talk/clips/README.md`](../talk/clips/README.md) says which take each clip comes from.
