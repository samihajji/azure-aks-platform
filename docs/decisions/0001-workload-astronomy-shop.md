# 0001. Workload: the OpenTelemetry Astronomy Shop

- **Status:** accepted
- **Date:** 2026-11-29

## Context

The platform needs a real workload that exercises its capabilities: Workload ID against managed Azure data services, ingress with TLS, network policy and OpenTelemetry. It must also fit a 10-vCPU regional quota shared with the AKS system pool. An earlier analysis of the [OpenTelemetry Demo](https://github.com/open-telemetry/opentelemetry-demo) ("Astronomy Shop") exists in [`docs/astronomy-shop/`](../astronomy-shop/overview.md), but was kept as an open decision until the platform design was settled.

## Decision

Use the Astronomy Shop, **release 3.1.0**, deployed with the community Helm chart **`opentelemetry-demo` 0.42.8** (`appVersion: 3.1.0`):

- The source is imported into `app/astronomy-shop/` with `git subtree --squash` from the upstream tag `3.1.0`, keeping its LICENSE, copyright and attribution notices.
- Only services we modify are rebuilt into our registry. All others use the upstream `3.1.0-<service>` images.
- The deployment is trimmed. The AI stack (agent, chatbot, MCP), fraud-detection (owner decision, 2026-12-04: a Kafka consumer that only logs orders), OpenSearch, the telemetry docs site and the OpAMP server are disabled, and the collector runs as one Deployment instead of a DaemonSet.
- Dependencies move to managed Azure services with Entra authentication: Valkey → Azure Managed Redis and PostgreSQL → Flexible Server first, then Kafka → Event Hubs as a stretch goal.

## Consequences

- Memory rather than vCPU is the binding constraint. The chart's defaults add up to about 10.8 GiB of memory limits (requests default to limits). The trimmed set is about 6.4 GiB, which drives the node size choice ([ADR 0006](0006-node-sizing-and-quota.md)).
- frontend-proxy also routes `/feature` (the feature-flag UI that can inject failures), `/loadgen`, `/jaeger` and `/grafana`. The public route must allow only shop paths.
- Code changes are needed per client library (StackExchange.Redis, lib/pq, Npgsql, Confluent.Kafka, sarama, kafka-clients). Each change is guided by the service's source and tests, not by a connection-string swap.

## Evidence

- Chart 0.42.8 `Chart.yaml` and `values.yaml` (component memory limits, sub-chart versions), read on 2026-11-29.
- Client libraries read from the service sources (`src/cart`, `src/product-catalog`, `src/accounting`, `src/checkout`, `src/fraud-detection`).
