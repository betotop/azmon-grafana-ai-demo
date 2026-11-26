#!/usr/bin/env bash
# OPTIONAL: runs the basic Locust test in Azure Load Testing.
# Requires a deployment with ENABLE_LOAD_TESTING=true:
#   azd env set ENABLE_LOAD_TESTING true && azd provision
#   ./scripts/loadtest.sh [users] [seconds]          defaults: 20 users, 300 seconds
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_common.sh
load_azd_env
require API_URL AZURE_RESOURCE_GROUP AZURE_SUBSCRIPTION_ID

[ -n "${LOAD_TESTING_NAME:-}" ] || fail "No Azure Load Testing resource. Run: azd env set ENABLE_LOAD_TESTING true && azd provision"

USERS="${1:-20}"
SECONDS_TO_RUN="${2:-300}"
TEST_ID="contoso-orders-basic"
RUN_ID="run-$(date +%Y%m%d-%H%M%S)"

az extension add --name load --upgrade --yes --only-show-errors

info "Creating or updating the test $TEST_ID in $LOAD_TESTING_NAME"
az load test create \
  --subscription "$AZURE_SUBSCRIPTION_ID" \
  --load-test-resource "$LOAD_TESTING_NAME" \
  --resource-group "$AZURE_RESOURCE_GROUP" \
  --test-id "$TEST_ID" \
  --load-test-config-file loadtest/config.yaml \
  --env LOCUST_HOST="$API_URL" LOCUST_USERS="$USERS" LOCUST_SPAWN_RATE=2 LOCUST_RUN_TIME="$SECONDS_TO_RUN" \
  --only-show-errors >/dev/null 2>&1 \
|| az load test update \
  --subscription "$AZURE_SUBSCRIPTION_ID" \
  --load-test-resource "$LOAD_TESTING_NAME" \
  --resource-group "$AZURE_RESOURCE_GROUP" \
  --test-id "$TEST_ID" \
  --load-test-config-file loadtest/config.yaml \
  --env LOCUST_HOST="$API_URL" LOCUST_USERS="$USERS" LOCUST_SPAWN_RATE=2 LOCUST_RUN_TIME="$SECONDS_TO_RUN" \
  --only-show-errors >/dev/null

info "Starting test run $RUN_ID ($USERS users, ${SECONDS_TO_RUN}s)"
az load test-run create \
  --subscription "$AZURE_SUBSCRIPTION_ID" \
  --load-test-resource "$LOAD_TESTING_NAME" \
  --resource-group "$AZURE_RESOURCE_GROUP" \
  --test-id "$TEST_ID" \
  --test-run-id "$RUN_ID" \
  --display-name "Demo run $RUN_ID" \
  --no-wait --only-show-errors >/dev/null

info "Follow the run in the Azure portal: Azure Load Testing > $LOAD_TESTING_NAME > Tests > $TEST_ID"
