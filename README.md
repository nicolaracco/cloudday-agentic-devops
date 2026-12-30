# Agentic DevOps: from automation to autonomous operations

Slides, script, demos and lab of the talk by [Nicola Racco](https://www.linkedin.com/in/nicolaracco) (CTO, CoNDENSE.tech) at Cloud Day 2026, 18 November 2026.

[![The slide "The lab: a Redis queue, run by Argo CD"](docs/slide.png)](talk/presentation/agentic-devops.pdf)

A database recovers, every check is green, and the queue behind it still doesn't move. It happened to [Slack](https://slack.engineering/scaling-slacks-job-queue/); here it is rebuilt at lab size. The talk hands that incident to an AI agent, and at each step the agent can do a little more on its own.

## See the talk

- **[Slides as PDF](talk/presentation/agentic-devops.pdf)**: opens in the browser. Terminal clips are shown by their last frame.
- **Slides with animations and clips**: clone the repository and open `talk/presentation/index.html` in a browser. No build, no server; the fonts load from Google Fonts.

  ```sh
  git clone https://github.com/nicolaracco/cloudday-agentic-devops.git
  open cloudday-agentic-devops/talk/presentation/index.html   # Linux: xdg-open
  ```

  <kbd>→</kbd> next click, <kbd>←</kbd> back, <kbd>↓</kbd> <kbd>↑</kbd> next and previous slide, <kbd>N</kbd> speaker notes, <kbd>F</kbd> full screen.
- **[Sources, data and corrections](talk/notes.md)**: where the claims come from, the fifteen runs of slide 40, and what I'd say differently now.
- **Script**: [English](talk/script.md), or [Italian](talk/script.it.md), the language of the talk. The slides are in English, their speaker notes in Italian.

## The seven steps

| | What changes | Watch |
|---|---|---|
| 1. Copy and paste | I carry the evidence to a chat | |
| 2. Cluster access | The agent looks for itself | [It finds the cause](talk/clips/step2b-clip.mp4) |
| 3. Pull requests | It proposes the fix, a person merges | [It opens a PR](talk/clips/propose-clip.mp4) |
| 4. The alert | An alert starts it, not a person | [It starts by itself](talk/clips/alert-clip.mp4) |
| 5. Guardrails | What stops it, and what only asks it to stop | [Refused](talk/clips/classifier-clip.mp4), [allowed](talk/clips/classifier-lab.mp4) |
| 6. One procedure | It may run one recovery alone | [Four commits, alone](talk/clips/ending-clip.mp4) |
| 7. Memory | It records incidents; a second agent proposes lasting fixes | [First incident](talk/clips/memory-clip-a.mp4), [second](talk/clips/memory-clip-b.mp4), [lasting fix](talk/clips/improver-clip.mp4), [retrospective](talk/clips/retro-clip.mp4) |

The clips are real agent runs, recorded on the lab and sped up where marked. [All of them](talk/clips), with their sources.

## Try it

- **On your laptop, in a couple of minutes:** [`demos/queue-stall`](demos/queue-stall) reproduces the failure with a local Redis and Postgres. No cluster and no agent.
- **The whole lab:** [`lab`](lab) builds the Kubernetes cluster of the talk on one Hetzner server: Argo CD, Forgejo, Tekton, Prometheus, Grafana and the queue. It needs a Hetzner account, and it costs money while it runs.

To reuse the agents' setup, start from [`recording/agent-split`](recording/agent-split): the instructions, permissions and skills of the last step. Don't copy `settings.json` alone: it lets the agent run any shell command, because in the lab the limits were outside it, in a container, a read-only cluster account and Git branch protection.

## What's in here

| Directory | |
|---|---|
| [`talk/`](talk) | Script, slides, clips, sources |
| [`lab/`](lab) | The lab, with its [decisions](lab/docs/adr) |
| [`recording/`](recording) | The rig that broke the lab, ran the agent and made the clips. For reading: it isn't packaged to run elsewhere |
| [`demos/queue-stall/`](demos/queue-stall) | The same failure on a laptop |

To change the slides, edit `talk/deck/project/slides/`, then run `python3 talk/deck/build.py` and `talk/deck/pdf.sh` (it needs Chrome).

## Credits

- The incident: Slack Engineering, [Scaling Slack's Job Queue](https://slack.engineering/scaling-slacks-job-queue/). The lab is an adaptation, not Slack's code or numbers.
- Cover, sponsors and closing slides: Cloud Day 2026. Logos belong to their owners.
- The crime scene slide adapts illustrations from [Freepik](https://www.freepik.com).
- Fonts: [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono), [Jost](https://github.com/indestructible-type/Jost) and Libre Baskerville, under the SIL Open Font License.

## License

- **Code:** [MIT](LICENSE), including the scripts and player in `talk/deck/`.
- **Slides, script, notes and clips** in `talk/`: [CC BY 4.0](talk/LICENSE). Credit Nicola Racco and link to this repository.
- **Not covered**, and still under their owners' terms: the Cloud Day 2026 slides and logos, the Freepik illustrations, the fonts, and the Tekton manifests in `lab/core/charts/tekton/` (Apache 2.0).
