# ================================ Argo CD ================================
# GitOps controller, installed and upgraded by Terraform (pinned chart), so the
# deployment system itself is code. Apps are then managed from the GitOps repo
# through the root app-of-apps below.

resource "kubernetes_namespace_v1" "argocd" {
  metadata {
    name = "argocd"
  }
}

# The namespace existed from the original hand install; adopt it instead of
# failing on "already exists". Safe to keep: a no-op once in state.
import {
  to = kubernetes_namespace_v1.argocd
  id = "argocd"
}

# HMAC secret GitHub signs webhook payloads with; Argo CD rejects unsigned calls.
resource "random_password" "argocd_webhook" {
  length  = 40
  special = false
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = kubernetes_namespace_v1.argocd.metadata[0].name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = var.argocd_chart_version

  atomic          = true
  cleanup_on_fail = true
  wait            = true
  timeout         = 900

  values = [yamlencode({
    crds = {
      install = true
      keep    = true # never let a helm uninstall delete Applications (and with them, workloads)
    }

    configs = {
      cm = {
        # Webhook is the primary trigger; polling is the fallback.
        "timeout.reconciliation"        = "60s"
        "timeout.reconciliation.jitter" = "15s"
        "admin.enabled"                 = true
        "exec.enabled"                  = false
      }
      params = {
        # TLS terminates at the load balancer / port-forward; serve plain HTTP inside.
        "server.insecure" = true
      }
      rbac = {
        # Anyone who authenticates (future SSO users) is read-only unless granted more.
        "policy.default" = "role:readonly"
        "scopes"         = "[groups, email]"
      }
      secret = {
        githubSecret = random_password.argocd_webhook.result
      }
    }

    # No identity provider configured yet; re-enable with an OIDC/GitHub connector for SSO.
    dex = { enabled = false }

    controller = {
      replicas = 1 # one shard is plenty for this fleet; shard when apps grow
      metrics = {
        enabled        = true
        serviceMonitor = { enabled = true }
      }
      resources = {
        requests = { cpu = "50m", memory = "256Mi" } # cpu: peak ~12m measured at this app count
        limits   = { memory = "1Gi" }
      }
    }

    server = {
      replicas = 2
      pdb      = { enabled = true, minAvailable = 1 }
      metrics = {
        enabled        = true
        serviceMonitor = { enabled = true }
      }
      resources = {
        requests = { cpu = "50m", memory = "128Mi" }
        limits   = { memory = "256Mi" }
      }
    }

    repoServer = {
      replicas = 2
      pdb      = { enabled = true, minAvailable = 1 }
      metrics = {
        enabled        = true
        serviceMonitor = { enabled = true }
      }
      resources = {
        requests = { cpu = "50m", memory = "128Mi" }
        limits   = { memory = "512Mi" }
      }
    }

    applicationSet = {
      replicas = 1
      resources = {
        requests = { cpu = "25m", memory = "64Mi" }
        limits   = { memory = "128Mi" }
      }
    }

    notifications = {
      metrics = {
        enabled        = true
        serviceMonitor = { enabled = true }
      }
    }

    redis = {
      metrics = { enabled = false }
    }
  })]

  # ServiceMonitor CRDs come from kube-prometheus-stack.
  depends_on = [helm_release.kube_prometheus_stack]
}

# Root app-of-apps: Argo CD manages everything under argocd/ in the GitOps repo
# (projects + applications). This replaces the manual `kubectl apply -f root.yaml`.
resource "helm_release" "argocd_apps" {
  name       = "argocd-apps"
  namespace  = kubernetes_namespace_v1.argocd.metadata[0].name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version

  values = [yamlencode({
    applications = {
      root = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.gitops_repo_url
          targetRevision = "main"
          path           = "argocd"
          directory = {
            recurse = true
            exclude = "root.yaml"
          }
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "argocd"
        }
        syncPolicy = {
          automated = {
            prune    = false # never auto-delete an Application (that would delete its workloads)
            selfHeal = true
          }
        }
      }
    }
  })]

  depends_on = [helm_release.argocd]
}

# Public endpoint for the GitHub webhook ONLY. Every other path (UI, API) falls
# through to the ALB default 404, so the UI stays private (port-forward).
# HTTP until a domain + ACM certificate exist; payloads are HMAC-signed.
resource "kubernetes_ingress_v1" "argocd_webhook" {
  metadata {
    name      = "argocd-webhook"
    namespace = kubernetes_namespace_v1.argocd.metadata[0].name
    annotations = {
      "alb.ingress.kubernetes.io/scheme"           = "internet-facing"
      "alb.ingress.kubernetes.io/target-type"      = "ip"
      "alb.ingress.kubernetes.io/healthcheck-path" = "/healthz"
      "alb.ingress.kubernetes.io/load-balancer-attributes" = join(",", [
        "routing.http.drop_invalid_header_fields.enabled=true",
      ])
    }
  }

  spec {
    ingress_class_name = "alb"
    rule {
      http {
        path {
          path      = "/api/webhook"
          path_type = "Exact"
          backend {
            service {
              name = "argocd-server"
              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }

  # The controller must outlive the Ingress so it can delete the ALB on destroy.
  depends_on = [helm_release.argocd, helm_release.aws_load_balancer_controller]
}
