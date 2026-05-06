#!/usr/bin/env bash
set -euo pipefail

GRAFANA=http://localhost:3000
ISSUER=http://localhost:8080

wait_healthy() {
  for i in $(seq 1 60); do
    if curl -fs "$GRAFANA/api/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "Grafana did not become healthy in 60s" >&2
  exit 1
}

echo "==> Waiting for Grafana"
wait_healthy

echo "==> Bootstrapping orgs"
curl -sf -u admin:admin -X POST -H 'Content-Type: application/json' \
  -d '{"name":"OrgA"}' "$GRAFANA/api/orgs" >/dev/null \
  || echo "  OrgA already exists"
curl -sf -u admin:admin -X POST -H 'Content-Type: application/json' \
  -d '{"name":"OrgB"}' "$GRAFANA/api/orgs" >/dev/null \
  || echo "  OrgB already exists"

# Restart Grafana so JWT org_mapping (org name -> id) resolves with orgs present.
echo "==> Restarting Grafana so org_mapping resolves OrgA/OrgB ids"
docker compose restart grafana >/dev/null
wait_healthy

ORG_B_ID=$(curl -sf -u admin:admin "$GRAFANA/api/orgs" \
  | grep -o '"id":[0-9]*,"name":"OrgB"' | head -1 | grep -o '[0-9]*' | head -1)
ORG_A_ID=$(curl -sf -u admin:admin "$GRAFANA/api/orgs" \
  | grep -o '"id":[0-9]*,"name":"OrgA"' | head -1 | grep -o '[0-9]*' | head -1)
echo "==> OrgA id=$ORG_A_ID, OrgB id=$ORG_B_ID"

echo "==> Minting JWT for user 'alice' member of OrgA and OrgB"
TOKEN=$(curl -fs "$ISSUER/token?user=alice&groups=OrgA,OrgB")

echo "==> First JWT auth provisions alice and syncs org memberships"
curl -sf -o /dev/null -H "X-JWT-Assertion: $TOKEN" "$GRAFANA/api/user"

echo "==> alice's orgs:"
curl -sf -H "X-JWT-Assertion: $TOKEN" "$GRAFANA/api/user/orgs"
echo
echo "==> alice's current default org:"
curl -sf -H "X-JWT-Assertion: $TOKEN" "$GRAFANA/api/user" \
  | grep -oE '"orgId":[0-9]+' | head -1

# Force alice's default to OrgA so that GET /?orgId=$ORG_B_ID is a real cross-org navigation.
curl -sf -H "X-JWT-Assertion: $TOKEN" -X POST "$GRAFANA/api/user/using/$ORG_A_ID" >/dev/null
echo "==> Pinned alice's default to OrgA ($ORG_A_ID)"

echo
echo "============================================================"
echo " Test: GET /?orgId=$ORG_B_ID with header-mode JWT, no cookie jar"
echo " (mimics Teleport re-injecting JWT on every upstream request)"
echo
echo " On unfixed Grafana            : one 302 -> /?orgId=$ORG_B_ID"
echo "                                 (id.OrgID=0, OrgRedirect mismatches"
echo "                                  URL orgId vs identity org, redirects"
echo "                                  and SetUsingOrg persists -- visible"
echo "                                  flash on every fresh org switch)"
echo " On grafana#120942             : direct 200 (id.OrgID=r.OrgID=$ORG_B_ID,"
echo "                                 OrgRedirect sees match, no 302)"
echo
echo " In production setups with browser parallel requests, JWT cache_ttl > 0,"
echo " or multi-replica DB read lag, this single redirect compounds into the"
echo " infinite loop reported in the PR."
echo "============================================================"
echo
echo "----- redirect chain -----"
curl -sv -L --max-redirs 20 \
  -H "Accept: text/html" \
  -H "X-JWT-Assertion: $TOKEN" \
  "$GRAFANA/?orgId=$ORG_B_ID" 2>&1 \
  | grep -E '^(< HTTP|< [Ll]ocation|\* Maximum)' \
  || true
echo "--------------------------"
