# Source this file in any shell that should talk to the local emulators:
#   source ~/cloud-emulators/env.sh
# Start them first with ~/cloud-emulators/emu start.
# Open a new shell to stop using the emulators.

export PATH="$HOME/.local/bin:/opt/homebrew/share/google-cloud-sdk/bin:$PATH"

# --- AWS -> LocalStack ------------------------------------------------
export AWS_PROFILE=localstack
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION=us-east-1
export AWS_ENDPOINT_URL=http://127.0.0.1:4566
export AWS_ACCESS_KEY_ID=test
export AWS_SECRET_ACCESS_KEY=test

# --- GCP -> LocalCloud ------------------------------------------------
# Sets all endpoint env vars, GOOGLE_CLOUD_PROJECT=local-gcp-project, and a
# fake CLOUDSDK_AUTH_ACCESS_TOKEN. No real credentials are used.
eval "$(localcloud env)"
export CLOUDSDK_ACTIVE_CONFIG_NAME=emulator
# gcloud spanner needs the gateway REST endpoint; SDKs use SPANNER_EMULATOR_HOST.
export CLOUDSDK_API_ENDPOINT_OVERRIDES_SPANNER="${LOCALCLOUD_GATEWAY%/}/"
