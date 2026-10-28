# Grafana dashboards

This directory contains portable Grafana dashboards for monitoring the Cloudera platform.

## Prerequisites

The [Cloudera platform overview](cloudera-platform-overview.json) dashboard requires:

- Grafana with a Prometheus datasource. A Thanos query endpoint can be used when it exposes the same Prometheus-compatible metrics.
- Kubernetes state metrics such as `kube_pod_container_info`, pod readiness, resource requests and limits, and restart counts, normally supplied by kube-state-metrics.
- Metrics-server-derived series named `kube_metrics_server_pods_cpu` and `kube_metrics_server_pods_mem`, including the `pod_namespace`, `pod_name`, `pod_container_name`, `appName`, and `appId` labels used by the panels.
- Prometheus alert series exposed through the `ALERTS` metric for the alert summary panels.

Metric and label availability depends on the Prometheus, Thanos, Kubernetes, and metrics-server collection and recording-rule configuration in the target environment. Panels with missing source metrics remain empty.

## Import through the Grafana UI

1. In Grafana, open **Dashboards > New > Import**.
2. Upload `cloudera-platform-overview.json`.
3. Select the Prometheus or Prometheus-compatible Thanos datasource when prompted for `DS_PROMETHEUS`.
4. Complete the import, open the dashboard, and choose one or more values from the **Namespace** variable. **All** selects every namespace matched by the available metrics.

The `${DS_PROMETHEUS}` placeholder and `__inputs` declaration are intended for Grafana's interactive import flow. Grafana provisioning and dashboard API workflows do not resolve import inputs in the same way; replace the placeholder with the provisioned datasource UID as part of that deployment workflow, or transform the dashboard through the applicable Grafana import API before storing it.

The two supplied timestamped Grafana exports were byte-for-byte identical. Only this stable canonical dashboard is tracked.
