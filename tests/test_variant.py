"""CI checks that the personal variant is really applied (CSS4005, student s23069584, prefix ci-s23069584-6519)."""

import re
import secrets
import string
from pathlib import Path

from app.security import check_password

ROOT = Path(__file__).resolve().parent.parent
TFVARS = (ROOT / "terraform" / "terraform.tfvars").read_text()
SECURITY_TF = (ROOT / "terraform" / "modules" / "security" / "main.tf").read_text()


def tfvar(name: str) -> str:
    m = re.search(rf'^{name}\s*=\s*"?([^"\n#]+?)"?\s*(#.*)?$', TFVARS, re.M)
    assert m, f"{name} missing from terraform.tfvars"
    return m.group(1).strip()


def test_variant_values():
    assert tfvar("prefix") == "ci-s23069584-6519"
    assert tfvar("vpc_cidr") == "10.88.0.0/16"
    assert tfvar("traffic_pattern") == "spiky"
    assert tfvar("rpo_hours") == "4" and tfvar("rto_hours") == "4"
    assert tfvar("monthly_budget_usd") == "15"
    assert tfvar("db_engine") == "mysql"
    assert tfvar("clickhouse_required") == "false"
    assert tfvar("cluster") == "k3s-on-autoscaled-vms"
    assert tfvar("hpa_cpu_target") == "50"
    assert tfvar("alert_cpu_pct") == "80" and tfvar("alert_5xx_per_min") == "10"
    assert tfvar("backup_retention_days") == "14"
    assert tfvar("app_name") == "course-feedback"


def test_hpa_manifest_uses_variant_target():
    hpa = (ROOT / "k8s" / "50-hpa.yaml").read_text()
    assert "averageUtilization: ${HPA_CPU}" in hpa  # rendered from hpa_cpu_target = 50


def test_terraform_generates_policy_compliant_passwords():
    """The random_password resource must ask for >= 15 chars and at least one symbol."""
    assert tfvar("password_min_length") == "15" and tfvar("password_require_symbol") == "true"
    assert "min_special      = 2" in SECURITY_TF
    assert "min_upper        = 2" in SECURITY_TF
    assert "max(var.password_min_length + 9, 24)" in SECURITY_TF  # 24 chars with the variant


def test_generated_passwords_satisfy_variant_policy():
    """Same recipe as Terraform: 24 chars, >=2 upper/lower/digit/special from '!#%*+-=_'."""
    special = "!#%*+-=_"
    for _ in range(200):
        chars = (
            [secrets.choice(string.ascii_uppercase) for _ in range(2)]
            + [secrets.choice(string.ascii_lowercase) for _ in range(2)]
            + [secrets.choice(string.digits) for _ in range(2)]
            + [secrets.choice(special) for _ in range(2)]
        )
        alphabet = string.ascii_letters + string.digits + special
        chars += [secrets.choice(alphabet) for _ in range(24 - len(chars))]
        pw = "".join(chars)
        assert check_password(pw, 15, True)["ok"], pw


def test_no_secrets_in_tfvars_or_manifests():
    pattern = re.compile(r"(password|secret|token|api[_-]?key)\s*[:=]\s*[\"']?[A-Za-z0-9+/=_!#%*-]{12,}", re.I)
    for path in [ROOT / "terraform" / "terraform.tfvars", *(ROOT / "k8s").glob("*.yaml")]:
        for line in path.read_text().splitlines():
            if line.lstrip().startswith("#"):
                continue
            assert not pattern.search(line), f"possible secret in {path.name}: {line}"
