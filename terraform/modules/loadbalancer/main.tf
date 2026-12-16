############################################
# Global external HTTP(S) load balancer in front of the k3s agents (both zones)
############################################
resource "google_compute_global_address" "lb" {
  name = "${var.prefix}-lb-ip"
}

# HTTPS: self-signed certificate (no domain). A real domain + Google-managed cert removes the browser warning (ADR-005).
resource "tls_private_key" "lb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "lb" {
  private_key_pem       = tls_private_key.lb.private_key_pem
  validity_period_hours = 24 * 30
  ip_addresses          = [google_compute_global_address.lb.address]

  subject {
    common_name  = google_compute_global_address.lb.address
    organization = var.prefix
  }

  allowed_uses = ["key_encipherment", "digital_signature", "server_auth"]
}

resource "google_compute_ssl_certificate" "lb" {
  name_prefix = "${var.prefix}-cert-"
  private_key = tls_private_key.lb.private_key_pem
  certificate = tls_self_signed_cert.lb.cert_pem

  lifecycle {
    create_before_destroy = true
  }
}

# Health check goes THROUGH Traefik to the app: /readyz (DB + storage reachable)
resource "google_compute_health_check" "app" {
  name                = "${var.prefix}-app-readyz"
  check_interval_sec  = 10
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 3

  http_health_check {
    port         = 30080
    request_path = "/readyz"
  }

  log_config {
    enable = true
  }
}

resource "google_compute_backend_service" "app" {
  name                  = "${var.prefix}-backend"
  protocol              = "HTTP"
  port_name             = "http"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  timeout_sec           = 30
  health_checks         = [google_compute_health_check.app.id]

  backend {
    group           = var.agent_group
    balancing_mode  = "UTILIZATION"
    max_utilization = 0.8
    capacity_scaler = 1.0
  }

  log_config {
    enable      = true
    sample_rate = 1.0 # LB request logs: used to follow one request end to end
  }
}

resource "google_compute_url_map" "https" {
  name            = "${var.prefix}-urlmap"
  default_service = google_compute_backend_service.app.id
}

resource "google_compute_target_https_proxy" "https" {
  name             = "${var.prefix}-https-proxy"
  url_map          = google_compute_url_map.https.id
  ssl_certificates = [google_compute_ssl_certificate.lb.id]
}

resource "google_compute_global_forwarding_rule" "https" {
  name                  = "${var.prefix}-fr-https"
  target                = google_compute_target_https_proxy.https.id
  ip_address            = google_compute_global_address.lb.id
  port_range            = "443"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  labels                = var.labels
}

# port 80 only redirects to 443
resource "google_compute_url_map" "redirect" {
  name = "${var.prefix}-redirect"
  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

resource "google_compute_target_http_proxy" "http" {
  name    = "${var.prefix}-http-proxy"
  url_map = google_compute_url_map.redirect.id
}

resource "google_compute_global_forwarding_rule" "http" {
  name                  = "${var.prefix}-fr-http"
  target                = google_compute_target_http_proxy.http.id
  ip_address            = google_compute_global_address.lb.id
  port_range            = "80"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  labels                = var.labels
}
