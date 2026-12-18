#!/bin/sh
#
# Records answers of the process endpoints of the License API from the local Seatify stack into
# Recorded/. The replay tests prove that the SDK builds the same signing string as the API.
#
# Copy the values from the dashboard of the local stack.
#
# - LICENSE_KEY is an active license of the product of PUBLISHABLE_KEY. Its policy binds devices
#   and customers, and it allows four processes on each device.
#
#   PUBLISHABLE_KEY=sfy_pk_... SIGNING_KEY_ID=... SIGNING_PUBLIC_KEY=... LICENSE_KEY=... \
#   ./record-processes.sh
#
# The script claims the license for the device scratch-swift-sdk, spawns processes until the
# device is full, exits each process and releases the device again.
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
    request_body=$3
    nonce=$(uuidgen | tr '[:upper:]' '[:lower:]')

    curl -s -D "$work/headers" -o "$work/body" -X POST "$base_url$path" \
        -H "Seatify-Publishable-Key: $PUBLISHABLE_KEY" \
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
        --arg publishable_key "$PUBLISHABLE_KEY" \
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

send() {
    path=$1
    request_body=$2

    curl -s -o /dev/null -w "Sent $path with the status %{http_code}.\n" -X POST "$base_url$path" \
        -H "Seatify-Publishable-Key: $PUBLISHABLE_KEY" \
        -H "Content-Type: application/json" \
        --data "$request_body"
}

device='{"fingerprint":"scratch-swift-sdk","hostname":"scratch-swift-sdk"}'

process_body() {
    echo '{"key":"'$LICENSE_KEY'","device":'$device',"process":{"pid":"'$1'"}}'
}

send /v1/licenses/claim '{"key":"'$LICENSE_KEY'","device":'$device',"customer":{"external_ref":"scratch-swift-sdk","email":"scratch-swift-sdk@example.com"}}'

record spawn-200 /v1/processes/spawn "$(process_body 1001)"
for pid in 1002 1003 1004; do
    send /v1/processes/spawn "$(process_body $pid)"
done
record spawn-200-process-limit-reached /v1/processes/spawn "$(process_body 1005)"
record process-heartbeat-200 /v1/processes/heartbeat "$(process_body 1001)"
record exit-200 /v1/processes/exit "$(process_body 1001)"
record process-heartbeat-200-process-not-spawned /v1/processes/heartbeat "$(process_body 1001)"
record exit-200-process-not-spawned /v1/processes/exit "$(process_body 1001)"

for pid in 1002 1003 1004; do
    send /v1/processes/exit "$(process_body $pid)"
done
send /v1/licenses/release '{"key":"'$LICENSE_KEY'","device":'$device'}'
