# Project instructions

[README.md](README.md) has the map of the repository.

- **Lab:** before changing or running anything in `lab/`, read [`lab/AGENTS.md`](lab/AGENTS.md). Its make targets create and destroy real, paid infrastructure.
- **Slides:** the source is `talk/deck/project/`; `talk/presentation/` is generated. After a change, run `python3 talk/deck/build.py`, then `talk/deck/pdf.sh` for the PDF. The Italian notes in each slide's `<aside>` follow `talk/script.it.md`; `talk/script.md` is its English translation.
- **Clips:** `recording/` is the rig that recorded them, see [`recording/README.md`](recording/README.md). `talk/clips/` holds the results.
- Never commit credentials, kubeconfigs, OpenTofu state or lab backups.
