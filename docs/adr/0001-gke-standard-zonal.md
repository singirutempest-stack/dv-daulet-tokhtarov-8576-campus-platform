# 0001. GKE Standard, zonal, three private Spot nodes

Status: accepted

## Context

My variant says `managed-k8s-if-credits`: a managed cluster with at least 2 nodes if the credits allow, otherwise k3s on two VMs. I have the GCP free trial ($300 for 90 days). The free tier also pays the management fee of one zonal (or Autopilot) GKE cluster.

## Decision

GKE Standard, one zone (`us-central1-a`), one node pool of 3 x `e2-medium` Spot VMs (2 were not enough: GKE system pods take most of an e2-medium and the staging PostgreSQL stayed Pending with "Insufficient cpu", see PR #22), private nodes (no public IPs) with Cloud NAT for egress, Dataplane V2 so NetworkPolicy works, Workload Identity on. The control plane has a DNS endpoint that only accepts Google IAM credentials (GitHub Actions and I use it) and an IP endpoint open only to my IP.

## Alternatives

- k3s on two Compute Engine VMs: cheaper, but I would run and upgrade the control plane myself, and the variant asks for managed when credits exist.
- GKE Autopilot: no node management at all, but the node failure drill (cordon and drain a node) is not possible there, and DaemonSets such as node-exporter are limited.
- On-demand e2-standard-2 nodes: no preemptions, but about 6 times the price.
- Regional cluster: survives a zone outage, but the management fee is not covered and it needs 3x the nodes.

## Consequences

Spot nodes cost about $22/month for all three, but Google can take a node back at any time; the app has 2 replicas spread over the nodes, a PodDisruptionBudget and PostgreSQL on a PD that reattaches, so a preemption looks like the node failure drill. I also destroy the cluster between demo sessions (everything is in Terraform and `ops/install-platform.sh`). One zone means a zone outage takes the whole platform down; this is accepted for a course project. GKE creates the load balancer, firewall rules for health checks and PD disks itself, so teardown deletes the namespaces before `terraform destroy`.
