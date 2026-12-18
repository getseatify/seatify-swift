#!/bin/sh
#
# Records answers of the trial start of the License API from the local Seatify stack into
# Recorded/. The replay tests prove that the SDK builds the same signing string as the API.
#
# Copy the values from the dashboard of the local stack. Both products belong to one
# organization.
#
# - PUBLISHABLE_KEY belongs to a product with a trial that allows new trials. The trial policy
#   allows offline validation and does not encrypt license files.
# - ENDED_FINGERPRINT is the fingerprint of a device whose trial of that product has ended. The
#   seeder starts the trials of Beacon Studio from the devices seed-trial-device-01 to
#   seed-trial-device-12, and the trial of seed-trial-device-09 has ended.
# - NO_TRIAL_PUBLISHABLE_KEY belongs to a product without a trial.
#
#   PUBLISHABLE_KEY=sfy_pk_... SIGNING_KEY_ID=... SIGNING_PUBLIC_KEY=... \
#   ENDED_FINGERPRINT=seed-trial-device-09 NO_TRIAL_PUBLISHABLE_KEY=sfy_pk_... ./record-trials.sh
#
# Each run starts a new trial from a new device. The device of a trial license cannot be released,
# so the trial license stays in the local stack. The License API allows 10 trial starts from one
# address in an hour, and each run sends four.
#
# Requires curl, jq and uuidgen.

set -eu

cd "$(dirname "$0")"
mkdir -p Recorded

base_url=https://license.seatify.test
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

record() {
    name=$1
    path=$2
    publishable_key=$3
    request_body=$4
    nonce=$(uuidgen | tr '[:upper:]' '[:lower:]')

    curl -s -D "$work/headers" -o "$work/body" -X POST "$base_url$path" \
        -H "Seatify-Publishable-Key: $publishable_key" \
        -H "Seatify-Signing-Key: $SIGNING_KEY_ID" \
        -H "Seatify-Nonce: $nonce" \
        -H "Content-Type: application/json" \
        --data "$request_body"

    status=$(head -n 1 "$work/headers" | cut -d ' ' -f 2)

    sed 1d "$work/headers" | tr -d '\r' \
        | jq -R -n '[inputs | select(length > 0) | capture("^(?<key>[^:]+): (?<value>.*)$")] | from_entries' \
        > "$work/headers.json"

    jq -n \
        --arg url "$base_url$path" \
        --arg request_body "$request_body" \
        --arg publishable_key "$publishable_key" \
        --arg signing_key_id "$SIGNING_KEY_ID" \
        --arg signing_public_key "$SIGNING_PUBLIC_KEY" \
        --arg nonce "$nonce" \
        --argjson status "$status" \
        --slurpfile headers "$work/headers.json" \
        --rawfile body "$work/body" \
        '{
            request: {method: "POST", url: $url, publishable_key: $publishable_key, signing_key_id: $signing_key_id, nonce: $nonce, body: ($request_body | fromjson)},
            signing_public_key: $signing_public_key,
            response: {status: $status, headers: $headers[0], body: $body}
        }' > "Recorded/$name.json"

    echo "Recorded $name with the status $status."
}

fingerprint=scratch-swift-sdk-trial-$(uuidgen | tr '[:upper:]' '[:lower:]')
device='{"fingerprint":"'$fingerprint'","hostname":"scratch-swift-sdk"}'
customer='{"external_ref":"scratch-swift-sdk-trial","email":"scratch-swift-sdk-trial@example.com"}'

record start-trial-200 /v1/licenses/start-trial "$PUBLISHABLE_KEY" '{"device":'$device',"customer":'$customer'}'
record start-trial-200-again /v1/licenses/start-trial "$PUBLISHABLE_KEY" '{"device":'$device'}'

key=$(jq -r '.response.body | fromjson | .key' Recorded/start-trial-200.json)
key_body='{"key":"'$key'","device":'$device'}'
record validate-200-trial /v1/licenses/validate "$PUBLISHABLE_KEY" "$key_body"
record check-out-200-trial /v1/licenses/check-out "$PUBLISHABLE_KEY" "$key_body"
record release-200-release-not-allowed /v1/licenses/release "$PUBLISHABLE_KEY" "$key_body"

record start-trial-200-expired /v1/licenses/start-trial "$PUBLISHABLE_KEY" '{"device":{"fingerprint":"'$ENDED_FINGERPRINT'"}}'
record start-trial-200-trial-not-enabled /v1/licenses/start-trial "$NO_TRIAL_PUBLISHABLE_KEY" '{"device":'$device'}'
