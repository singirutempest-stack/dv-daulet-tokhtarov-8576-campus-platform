# 0002. Logging with Loki and Grafana Alloy

Status: accepted

## Context

The variant `logging_stack` is `loki-alloy`. The app writes one JSON line per request with a `request_id`. I need logs from all pods in one place, a query that follows one `request_id`, and a retention period.

## Decision

- Loki chart in `SingleBinary` mode, 1 replica, chunks and TSDB index on a 10 GiB PVC (`filesystem` storage).
- Grafana Alloy as a single Deployment using `loki.source.kubernetes`, which reads pod logs through the Kubernetes API. Labels: namespace, pod, container, app, level. `request_id` is not a label (one value per request would explode the index); it is filtered at query time: `{namespace="...-prod", app="app"} | json | request_id="..."`.
- Retention 7 days (`limits_config.retention_period: 168h`, compactor with retention on). A week covers the last deploys and incidents I would debug, and the disk stays small.
- GKE's own Cloud Logging is limited to system components so logs are not paid for twice.

## Alternatives

- Alloy as a DaemonSet tailing `/var/log/pods` from each node: the usual production setup and it scales better, but needs hostPath mounts and clustering to avoid duplicates. For 2 nodes and a few pods one API-based reader is enough.
- Loki with a GCS bucket: survives losing the PVC, but needs another service account binding; not worth it for 7 days of course logs.
- Cloud Logging + Fluent Bit: that is the other variant, not mine.

## Consequences

If the Loki pod's disk is lost, recent logs are lost too. Alloy in one replica is a single point of failure for collection; if it restarts, it resumes from the API and may miss a few seconds.
