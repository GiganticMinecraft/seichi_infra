import {
  to = cloudflare_ruleset.custom_firewall_rules
  id = "zones/77c10fdfa7c65de4d14903ed8879ebcb/59aa12fc3a7d403db8419a634c223d41"
}

resource "cloudflare_ruleset" "custom_firewall_rules" {
  zone_id     = local.cloudflare_zone_id
  name        = "default"
  description = ""
  kind        = "zone"
  phase       = "http_request_firewall_custom"

  rules = [
    {
      action      = "skip"
      expression  = "(http.host eq \"grafana.onp-k8s.admin.seichi.click\")"
      description = "Allow Grafana Dashboard Queries"
      action_parameters = {
        phases = ["http_request_firewall_managed"]
      }
      logging = {
        enabled = true
      }
      enabled = true
    },
    {
      action      = "skip"
      expression  = "(http.host eq \"s1-map-gigantic.seichi.click\" and http.request.uri.path eq \"/resourcepacks/seichi_tex_latest.zip\")"
      description = "リソースパック"
      action_parameters = {
        products = ["bic"]
      }
      logging = {
        enabled = true
      }
      enabled = true
    },
    {
      action      = "skip"
      expression  = "(ip.geoip.asnum eq 15169 and http.host eq \"redmine.seichi.click\" and http.request.uri.path eq \"/issues.xml\")"
      description = "Permit Google App Script to Redmine"
      action_parameters = {
        products = ["waf"]
      }
      logging = {
        enabled = true
      }
      enabled = true
    },
    {
      action      = "skip"
      expression  = "(http.host eq \"grafana.onp-k8s.admin.seichi.click\" and (http.request.uri.path eq \"/api/dashboards/import\" or http.request.uri.path eq \"/api/dashboards/db\"))"
      description = "bypass-waf-grafana-add-dashboards"
      action_parameters = {
        products = ["waf"]
      }
      logging = {
        enabled = true
      }
      enabled = true
    },
    {
      action      = "skip"
      expression  = "http.host eq \"phpmyadmin.onp-k8s.admin.seichi.click\""
      description = "Let phpMyAdmin requests bypass WAF rules"
      action_parameters = {
        products = ["waf"]
      }
      logging = {
        enabled = true
      }
      enabled = true
    },
  ]
}

# http_request_firewall_managed フェーズのエントリーポイント。
# もとはダッシュボードで作られたもの（phpMyAdmin の skip だけが入っていた）を取り込んで Terraform で管理する。
import {
  to = cloudflare_ruleset.managed_firewall_rules
  id = "zones/77c10fdfa7c65de4d14903ed8879ebcb/44f222685e634d33b5b86b8cb05cd683"
}

resource "cloudflare_ruleset" "managed_firewall_rules" {
  zone_id     = local.cloudflare_zone_id
  name        = "phpMyAdmin API requests"
  description = "phpMyAdmin API requests"
  kind        = "zone"
  phase       = "http_request_firewall_managed"

  rules = [
    {
      action     = "skip"
      expression = "(http.host eq \"phpmyadmin.onp-k8s.admin.seichi.click\")"
      action_parameters = {
        products = ["waf"]
      }
      logging = {
        enabled = true
      }
      enabled = true
    },
    {
      # Cloudflare Managed Ruleset を既定のアクションのまま実行する。
      # Pro プランでは Log アクションが使えないので、誤検知の影響が読みにくい *.admin.seichi.click
      # （Grafana のクエリ、k8s-api、kubechecks の webhook など）はまず外し、公開ホストだけに適用する。
      action      = "execute"
      expression  = "not (http.host wildcard \"*.admin.seichi.click\" or http.host wildcard \"*.admin.seichi.click:*\")"
      description = "Cloudflare Managed Ruleset (public hosts)"
      action_parameters = {
        id = "efb7b8c949ac4650a09736fc376e9aee"
      }
      enabled = true
    },
  ]
}
