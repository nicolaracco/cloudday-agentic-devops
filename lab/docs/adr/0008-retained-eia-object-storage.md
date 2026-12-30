---
status: superseded by ADR-0009; the EIA code and its bucket are not in this repository
---

# Retain EIA fixtures outside the Lab infrastructure lifecycle

The EIA fixture bucket will use separate infrastructure state and an explicit teardown command, surviving both normal Lab resets and the existing `destroy-all` command. Sharing the Lab's infrastructure state would make full teardown remove the reproducible source and published Price Snapshots; retaining these artifacts is intentional even when the Cluster and its databases are rebuilt. During initial manual measurements, published artifacts are removed only by explicit sequence cleanup that protects active imports and unconsumed snapshots.
