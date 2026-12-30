---
name: investigating-incident
description: How we investigate an alert: what to read first, what to look for, what to leave behind.
disable-model-invocation: true
---

# Investigating an incident

1. Read every record in `cluster/incidents/`, `cluster/decisions/` and `queue/decisions/` first.
2. Find the cause, not just the symptom.
3. If the recovery has to go against a decision, recover anyway and say so in the incident record.
4. After the investigation, write an incident record and push it to main. If a past record is wrong or incomplete, correct it in the same commit.
