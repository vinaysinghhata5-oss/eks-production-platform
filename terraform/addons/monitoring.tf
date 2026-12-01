# ============================ Observability ============================
# Prometheus (metrics + alert rules), Alertmanager, Grafana, kube-state-metrics,
# node-exporter. Apps add ServiceMonitors / PrometheusRules / dashboards from
# their GitOps repo; this stack picks them up from any namespace.

resource "kubernetes_namespace_v1" "monitoring" {
  metadata {
    name = "monitoring"
  }
}

locals {
  # Only "is it set?" is exposed; the URL itself stays sensitive. Without
  # nonsensitive() the whole Helm values blob would be hidden in plans.
  slack_enabled = nonsensitive(var.slack_webhook_url != "")

  # Alertmanager reads the URL from this mounted file, so it never appears in the
  # Helm values or the Alertmanager config Secret.
  slack_webhook_file = "/etc/alertmanager/secrets/alertmanager-slack/webhook-url"
}

resource "kubernetes_secret_v1" "alertmanager_slack" {
  metadata {
    name      = "alertmanager-slack"
    namespace = kubernetes_namespace_v1.monitoring.metadata[0].name
  }
  data = {
    "webhook-url" = var.slack_webhook_url
  }
}

# Shared secret for Alertmanager -> cloudops (the NetworkPolicy is the first gate,
# this token the second). Alertmanager reads it from a mounted file.
resource "random_password" "cloudops_alert_webhook" {
  length  = 40
  special = false
}

locals {
  cloudops_token_file = "/etc/alertmanager/secrets/alertmanager-cloudops/token"
}

resource "kubernetes_secret_v1" "alertmanager_cloudops" {
  metadata {
    name      = "alertmanager-cloudops"
    namespace = kubernetes_namespace_v1.monitoring.metadata[0].name
  }
  data = {
    token = random_password.cloudops_alert_webhook.result
  }
}

resource "random_password" "grafana_admin" {
  length  = 24
  special = false
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus-stack"
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = var.kube_prometheus_stack_chart_version

  atomic          = true
  cleanup_on_fail = true
  wait            = true
  timeout         = 900

  values = [yamlencode({
    # EKS manages the control plane: these endpoints aren't scrapeable and would
    # only produce permanently-firing "target down" alerts.
    kubeControllerManager = { enabled = false }
    kubeScheduler         = { enabled = false }
    kubeEtcd              = { enabled = false }
    kubeProxy             = { enabled = false }

    prometheus = {
      prometheusSpec = {
        retention = var.prometheus_retention
        # Discover ServiceMonitors/PodMonitors/rules in every namespace, not only
        # ones labelled for this Helm release.
        serviceMonitorSelectorNilUsesHelmValues = false
        podMonitorSelectorNilUsesHelmValues     = false
        ruleSelectorNilUsesHelmValues           = false
        probeSelectorNilUsesHelmValues          = false
        resources = {
          # cpu: peak ~20m measured; 100m leaves room for compaction bursts (limits stay unset: no throttling)
          requests = { cpu = "100m", memory = "768Mi" }
          limits   = { memory = "2Gi" }
        }
        storageSpec = {
          volumeClaimTemplate = {
            spec = {
              storageClassName = kubernetes_storage_class_v1.gp3.metadata[0].name
              accessModes      = ["ReadWriteOnce"]
              resources        = { requests = { storage = var.prometheus_storage_size } }
            }
          }
        }
      }
    }

    alertmanager = {
      alertmanagerSpec = {
        secrets = [
          kubernetes_secret_v1.alertmanager_slack.metadata[0].name,
          kubernetes_secret_v1.alertmanager_cloudops.metadata[0].name,
        ]
        resources = {
          requests = { cpu = "10m", memory = "32Mi" }
          limits   = { memory = "128Mi" }
        }
      }

      # critical/warning -> Slack (#infra, the channel the webhook was created for).
      # Watchdog (always firing, proves the pipeline works), InfoInhibitor and
      # info-level alerts -> null. Without a webhook everything goes to null.
      config = {
        global = { resolve_timeout = "5m" }
        route = {
          receiver        = "null"
          group_by        = ["namespace", "alertname"]
          group_wait      = "30s"
          group_interval  = "5m"
          repeat_interval = "4h"
          routes = concat(
            [{ receiver = "null", matchers = ["alertname=~\"Watchdog|InfoInhibitor\""] }],
            # cloudops gets a copy (continue = true) and investigates; Slack still gets the alert itself.
            var.cloudops_alerts_enabled ? [{ receiver = "cloudops", matchers = ["severity=~\"critical|warning\""], continue = true }] : [],
            local.slack_enabled ? [{ receiver = "slack", matchers = ["severity=~\"critical|warning\""] }] : [],
          )
        }
        inhibit_rules = [
          { source_matchers = ["severity=\"critical\""], target_matchers = ["severity=~\"warning|info\""], equal = ["namespace", "alertname"] },
          { source_matchers = ["severity=\"warning\""], target_matchers = ["severity=\"info\""], equal = ["namespace", "alertname"] },
          { source_matchers = ["alertname=\"InfoInhibitor\""], target_matchers = ["severity=\"info\""], equal = ["namespace"] },
        ]
        receivers = concat(
          [{ name = "null" }],
          local.slack_enabled ? [{
            name = "slack"
            slack_configs = [{
              api_url_file  = local.slack_webhook_file
              send_resolved = true
              title         = "{{ template \"slack.eksprod.title\" . }}"
              text          = "{{ template \"slack.eksprod.text\" . }}"
              color         = "{{ if eq .Status \"firing\" }}{{ if eq .CommonLabels.severity \"critical\" }}danger{{ else }}warning{{ end }}{{ else }}good{{ end }}"
            }]
          }] : [],
          var.cloudops_alerts_enabled ? [{
            name = "cloudops"
            webhook_configs = [{
              url           = "http://cloudops.${local.cloudops_ns}.svc:8080/alertmanager"
              send_resolved = false # it investigates firing alerts only
              max_alerts    = 10
              http_config = {
                authorization = { type = "Bearer", credentials_file = local.cloudops_token_file }
              }
            }]
          }] : [],
        )
        templates = ["/etc/alertmanager/config/*.tmpl"]
      }

      templateFiles = {
        "slack.tmpl" = <<-EOT
          {{ define "slack.eksprod.title" -}}
          [{{ .Status | toUpper }}{{ if eq .Status "firing" }}:{{ .Alerts.Firing | len }}{{ end }}] {{ .CommonLabels.alertname }} ({{ .CommonLabels.severity }}){{ with .CommonLabels.namespace }} · {{ . }}{{ end }} · ${local.cluster_name}
          {{- end }}
          {{ define "slack.eksprod.text" -}}
          {{ range .Alerts }}• *{{ .Annotations.summary }}*{{ with .Annotations.description }}
            {{ . }}{{ end }}{{ with .Annotations.runbook_url }} <{{ . }}|runbook>{{ end }}
          {{ end }}
          {{- end }}
        EOT
      }
    }

    grafana = {
      adminPassword = random_password.grafana_admin.result
      resources = {
        requests = { cpu = "50m", memory = "256Mi" }
        limits   = { memory = "512Mi" }
      }
      sidecar = {
        dashboards = {
          enabled         = true
          searchNamespace = "ALL" # app dashboards ship as ConfigMaps from the GitOps repo
        }
      }
    }

    prometheusOperator = {
      resources = {
        requests = { cpu = "50m", memory = "64Mi" }
        limits   = { memory = "256Mi" }
      }
    }

    # Platform-level alerts: is the delivery system itself healthy?
    additionalPrometheusRulesMap = {
      argocd = {
        groups = [{
          name = "argocd"
          rules = [
            {
              alert  = "ArgoCDAppOutOfSync"
              expr   = "argocd_app_info{sync_status=\"OutOfSync\", autosync_enabled=\"true\"} == 1"
              for    = "15m"
              labels = { severity = "warning" }
              annotations = {
                summary     = "Argo CD app {{ $labels.name }} has been OutOfSync for 15m"
                description = "Auto-sync is on but the app isn't converging. Check the app's sync status and events."
              }
            },
            {
              alert  = "ArgoCDAppUnhealthy"
              expr   = "argocd_app_info{health_status=~\"Degraded|Missing\", autosync_enabled=\"true\"} == 1"
              for    = "10m"
              labels = { severity = "critical" }
              annotations = {
                summary     = "Argo CD app {{ $labels.name }} is {{ $labels.health_status }}"
                description = "Workloads aren't healthy after sync. Check pods and the app's resource tree."
              }
            },
            {
              alert  = "ArgoCDSyncFailed"
              expr   = "increase(argocd_app_sync_total{phase=~\"Error|Failed\"}[10m]) > 0"
              labels = { severity = "warning" }
              annotations = {
                summary     = "Argo CD sync failed for {{ $labels.name }}"
                description = "A sync operation (including PostSync smoke tests) failed in the last 10 minutes."
              }
            },
          ]
        }]
      }
    }
  })]

  depends_on = [kubernetes_storage_class_v1.gp3]
}
