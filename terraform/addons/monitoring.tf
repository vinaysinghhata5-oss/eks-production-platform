# ============================ Observability ============================
# Prometheus (metrics + alert rules), Alertmanager, Grafana, kube-state-metrics,
# node-exporter. Apps add ServiceMonitors / PrometheusRules / dashboards from
# their GitOps repo; this stack picks them up from any namespace.

resource "kubernetes_namespace_v1" "monitoring" {
  metadata {
    name = "monitoring"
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
          requests = { cpu = "200m", memory = "768Mi" }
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
        resources = {
          requests = { cpu = "10m", memory = "32Mi" }
          limits   = { memory = "128Mi" }
        }
      }
      # Routes alerts nowhere until a receiver (Slack/PagerDuty/email) is configured;
      # they are still visible in Alertmanager and Grafana.
    }

    grafana = {
      adminPassword = random_password.grafana_admin.result
      resources = {
        requests = { cpu = "50m", memory = "128Mi" }
        limits   = { memory = "256Mi" }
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
