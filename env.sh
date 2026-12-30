# Source this file in any shell that should talk to the local emulators:
#   source ~/projects/cloud_computing/cloud-lab-app/env.sh
# Start them first with ~/projects/cloud_computing/cloud-lab-app/emu start.
# Open a new shell to stop using the emulators.

CLOUDLAB_ROOT="${CLOUDLAB_HOME:-$HOME/projects/cloud_computing/cloud-lab-app}"
export PATH="$HOME/.local/bin:/opt/homebrew/share/google-cloud-sdk/bin:$PATH"

_cloudlab_provider() {
  /usr/bin/python3 -c 'import json,sys
try:
    print(json.load(open(sys.argv[1])).get(sys.argv[2], sys.argv[3]))
except Exception:
    print(sys.argv[3])' "$CLOUDLAB_ROOT/providers.json" "$1" "$2"
}

_cloudlab_unset_gcp() {
  unset ALLOYDB_EMULATOR_HOST BIGQUERY_EMULATOR_HOST BIGTABLE_EMULATOR_HOST \
    CLOUDSDK_API_ENDPOINT_OVERRIDES_PUBSUB CLOUDSDK_API_ENDPOINT_OVERRIDES_SPANNER \
    CLOUDSDK_API_ENDPOINT_OVERRIDES_STORAGE CLOUDSDK_API_ENDPOINT_OVERRIDES_SECRETMANAGER CLOUDSQL_EMULATOR_HOST \
    CLOUD_BILLING_EMULATOR_HOST CLOUD_FUNCTIONS_EMULATOR_HOST CLOUD_KMS_EMULATOR_HOST \
    CLOUD_LOGGING_EMULATOR_HOST CLOUD_MONITORING_EMULATOR_HOST \
    CLOUD_RESOURCE_MANAGER_EMULATOR_HOST CLOUD_SCHEDULER_EMULATOR_HOST \
    CLOUD_SQL_EMULATOR_HOST CLOUD_TASKS_EMULATOR_HOST DATASTORE_EMULATOR_HOST \
    DATAPROC_EMULATOR_HOST FIREBASE_AUTH_EMULATOR_HOST FIRESTORE_EMULATOR_HOST \
    GCLOUD_PROJECT GOOGLE_CLOUD_PROJECT IAM_EMULATOR_HOST KMS_EMULATOR_HOST \
    LOCALCLOUD_GATEWAY LOCALCLOUD_KMS_GRPC_AUTHORITY LOCALCLOUD_KMS_REST_URL \
    LOCALCLOUD_PRINCIPAL LOCALCLOUD_USER LOGGING_EMULATOR_HOST PUBSUB_EMULATOR_HOST \
    REDIS_HOST RESOURCE_MANAGER_EMULATOR_HOST SECRET_MANAGER_EMULATOR_HOST \
    SERVICE_USAGE_EMULATOR_HOST SHEETS_EMULATOR_HOST SPANNER_EMULATOR_HOST \
    STORAGE_EMULATOR_HOST WORKFLOWS_EMULATOR_HOST CLOUDSDK_ACTIVE_CONFIG_NAME \
    CLOUDSDK_AUTH_ACCESS_TOKEN CLOUDSDK_CORE_PROJECT CLOUDLAB_GCP_PROVIDER
}

CLOUDLAB_GCP_SELECTED="$(_cloudlab_provider gcp floci-gcp)"
CLOUDLAB_AWS_SELECTED="$(_cloudlab_provider aws floci)"
export CLOUDLAB_GCP_SELECTED CLOUDLAB_AWS_SELECTED

# --- AWS -> Floci or LocalStack (both on :4566) -----------------------
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION=us-east-1
export AWS_ENDPOINT_URL=http://127.0.0.1:4566
export AWS_ACCESS_KEY_ID=test
export AWS_SECRET_ACCESS_KEY=test
export CLOUDLAB_AWS_PROVIDER="$CLOUDLAB_AWS_SELECTED"
if [ "$CLOUDLAB_AWS_SELECTED" = "localstack" ]; then
  export AWS_PROFILE=localstack
else
  unset AWS_PROFILE
fi

# --- GCP -> Floci GCP or LocalCloud ------------------------------------
_cloudlab_unset_gcp
if [ "$CLOUDLAB_GCP_SELECTED" = "localcloud" ]; then
  # Sets all endpoint env vars, GOOGLE_CLOUD_PROJECT=local-gcp-project, and a
  # fake CLOUDSDK_AUTH_ACCESS_TOKEN. No real credentials are used.
  eval "$(localcloud env)"
  export CLOUDSDK_ACTIVE_CONFIG_NAME=emulator
  # gcloud spanner needs the gateway REST endpoint; SDKs use SPANNER_EMULATOR_HOST.
  export CLOUDSDK_API_ENDPOINT_OVERRIDES_SPANNER="${LOCALCLOUD_GATEWAY%/}/"
  export CLOUDLAB_GCP_PROVIDER=localcloud
else
  # Floci GCP: one port (4588) speaks gRPC and REST for all supported services.
  export CLOUDLAB_GCP_PROVIDER=floci-gcp
  export GOOGLE_CLOUD_PROJECT=floci-local
  export GCLOUD_PROJECT=floci-local
  export CLOUDSDK_CORE_PROJECT=floci-local
  export CLOUDSDK_ACTIVE_CONFIG_NAME=emulator
  export CLOUDSDK_AUTH_ACCESS_TOKEN=cloudlab-local
  export STORAGE_EMULATOR_HOST=http://127.0.0.1:4588
  export PUBSUB_EMULATOR_HOST=127.0.0.1:4588
  export FIRESTORE_EMULATOR_HOST=127.0.0.1:4588
  export DATASTORE_EMULATOR_HOST=127.0.0.1:4588
  export SECRET_MANAGER_EMULATOR_HOST=127.0.0.1:4588
  export FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:4588
  # Convenience aliases matching LocalCloud's variable names for scripts/SDK setup.
  export BIGQUERY_EMULATOR_HOST=http://127.0.0.1:4588
  export KMS_EMULATOR_HOST=127.0.0.1:4588
  export CLOUD_TASKS_EMULATOR_HOST=127.0.0.1:4588
  export CLOUD_SCHEDULER_EMULATOR_HOST=127.0.0.1:4588
  export CLOUD_FUNCTIONS_EMULATOR_HOST=127.0.0.1:4588
  export CLOUD_LOGGING_EMULATOR_HOST=127.0.0.1:4588
  export CLOUD_MONITORING_EMULATOR_HOST=127.0.0.1:4588
  export IAM_EMULATOR_HOST=127.0.0.1:4588
  export CLOUDSDK_API_ENDPOINT_OVERRIDES_STORAGE=http://127.0.0.1:4588/storage/v1/
  export CLOUDSDK_API_ENDPOINT_OVERRIDES_PUBSUB=http://127.0.0.1:4588/
  export CLOUDSDK_API_ENDPOINT_OVERRIDES_SECRETMANAGER=http://127.0.0.1:4588/
fi

unset -f _cloudlab_provider _cloudlab_unset_gcp
unset CLOUDLAB_GCP_SELECTED CLOUDLAB_AWS_SELECTED
