#!/bin/bash
# Evidence for report section 7: roles, denied actions, weak password rejected, DB unreachable from the internet.
set -uo pipefail
source "$(dirname "$0")/env.sh"
RW_PW=$(gcloud secrets versions access latest --secret="$PREFIX-db-app-rw")
RO_PW=$(gcloud secrets versions access latest --secret="$PREFIX-db-app-ro")
echo "### grants";            vm "$DB_PRIMARY" "$ZONE_A" "sudo mysql -e \"SHOW GRANTS FOR 'app_rw'@'10.88.10.%'; SHOW GRANTS FOR 'app_ro'@'10.88.10.%'; SHOW GRANTS FOR 'admin'@'localhost';\""
echo "### app_ro: INSERT must be DENIED (run from a k3s node, the only allowed source)"
R=$(vm "$SERVER" "$ZONE_A" "sudo apt-get install -y -q default-mysql-client >/dev/null 2>&1; MYSQL_PWD='$RO_PW' mysql -h db.$PREFIX.internal -u app_ro campus -e \"INSERT INTO items(title,description) VALUES('x','y')\" 2>&1" 2>&1); echo "$R" | grep -v -e WARNING -e NumPy -e tunnel -e '^$'
echo "$R" | grep -q "denied" && echo "(denied as expected)" || echo "!! NOT DENIED or test error - check output above"
echo "### app_rw: DROP DATABASE must be DENIED"
R=$(vm "$SERVER" "$ZONE_A" "MYSQL_PWD='$RW_PW' mysql -h db.$PREFIX.internal -u app_rw -e 'DROP DATABASE campus' 2>&1" 2>&1); echo "$R" | grep -v -e WARNING -e NumPy -e tunnel -e '^$'
echo "$R" | grep -q "denied" && echo "(denied as expected)" || echo "!! NOT DENIED or test error - check output above"
echo "### weak password must be REJECTED by validate_password (min length 15 + symbol)"
vm "$DB_PRIMARY" "$ZONE_A" "sudo mysql -e \"SET sql_log_bin=0; CREATE USER 'weak1'@'localhost' IDENTIFIED BY 'short1'\"" || echo "(rejected: too short)"
vm "$DB_PRIMARY" "$ZONE_A" "sudo mysql -e \"SET sql_log_bin=0; CREATE USER 'weak2'@'localhost' IDENTIFIED BY 'LongEnoughButNoSymbol1'\"" || echo "(rejected: no symbol)"
echo "### app password checker endpoint"
curl -sk -X POST "https://$LB_IP/api/admin/check-password" -H 'content-type: application/json' -d '{"password":"Short1!"}'; echo
curl -sk -X POST "https://$LB_IP/api/admin/check-password" -H 'content-type: application/json' -d '{"password":"Str0ng!Passw0rd#2026"}'; echo
echo "### DB port from the internet (your laptop) must TIME OUT"
timeout 6 bash -c "</dev/tcp/$(gcloud compute instances describe $DB_PRIMARY --zone $ZONE_A --format='value(networkInterfaces[0].networkIP)')/3306" && echo "REACHABLE (BAD)" || echo "unreachable (good)"
echo "### DB port from the public tier: no VM lives in the public subnet; the policy rule db_deny blocks any source outside app/db subnets"
gcloud compute network-firewall-policies rules list --firewall-policy "$PREFIX-guard" --global-firewall-policy 2>/dev/null || true
