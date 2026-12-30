---
status: superseded by ADR-0009
---

# EIA imports as deliberately inefficient Temporal Traffic

The Lab will generate synthetic variations of a mirrored EIA price workbook and import the resulting complete Price Snapshots through Temporal. The baseline deliberately models inefficient real-world import behavior to produce load in both Temporal persistence and the application database; efficient bulk ingestion alone would miss the intended Scenario. Generation and Import run on independent schedules with ordered consumption, and application prices use a separate CloudNativePG cluster so their database activity can be distinguished from Temporal persistence, while both remain subject to contention on the Lab VM.

The baseline performs separate per-observation lookup and conditional-write activities, with idempotent SQL and partial visibility during Import. Optimizing this design is part of the external agent exercise and is outside this repository's implementation scope.
