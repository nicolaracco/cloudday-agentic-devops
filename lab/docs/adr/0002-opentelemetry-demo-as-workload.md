---
status: superseded by ADR-0009
---

# OpenTelemetry Demo as the Workload

The Workload is the OpenTelemetry Demo (Astronomy Shop) rather than Online Boutique or a custom app. It is heavy (~15 services, Postgres, Valkey, Kafka), but ships a built-in load generator for Traffic, flagd feature flags that can inject failures for future Scenarios, and rich telemetry, so we build none of that ourselves.
