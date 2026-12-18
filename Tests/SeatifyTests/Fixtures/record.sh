#!/bin/sh
#
# Records answers of the License API from the local Seatify stack into Recorded/.
# The replay tests prove that the SDK builds the same signing string as the API.
#
# Copy the values from the dashboard of the local stack. All three licenses belong to one
# organization, and their policies bind devices.
#
# - LICENSE_KEY is an active license of the product of PUBLISHABLE_KEY. Its policy binds customers
#   and does not allow offline validation.
# - PLAIN_LICENSE_KEY is an active license of the same product. Its policy allows offline
#   validation and does not encrypt license files.
# - ENCRYPTED_LICENSE_KEY is an active license of the product of ENCRYPTED_PUBLISHABLE_KEY. Its
#   policy encrypts license files.
#
#   PUBLISHABLE_KEY=sfy_pk_... SIGNING_KEY_ID=... SIGNING_PUBLIC_KEY=... LICENSE_KEY=... \
#   PLAIN_LICENSE_KEY=... ENCRYPTED_PUBLISHABLE_KEY=sfy_pk_... ENCRYPTED_LICENSE_KEY=... ./record.sh
#
# The script claims each license for the device scratch-swift-sdk and releases the device again.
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
    method=$2
    path=$3
    publishable_key=$4
    signing_key_id=$5
    request_body=${6:-}
    nonce=$(uuidgen | tr '[:upper:]' '[:lower:]')

    if [ -n "$request_body" ]; then
        curl -s -D "$work/headers" -o "$work/body" -X "$method" "$base_url$path" \
            -H "Seatify-Publishable-Key: $publishable_key" \
            -H "Seatify-Signing-Key: $signing_key_id" \
            -H "Seatify-Nonce: $nonce" \
            -H "Content-Type: application/json" \
            --data "$request_body"
    else
        curl -s -D "$work/headers" -o "$work/body" -X "$method" "$base_url$path" \
            -H "Seatify-Publishable-Key: $publishable_key" \
            -H "Seatify-Signing-Key: $signing_key_id" \
            -H "Seatify-Nonce: $nonce"
    fi

    status=$(head -n 1 "$work/headers" | cut -d ' ' -f 2)

    sed 1d "$work/headers" | tr -d '\r' \
        | jq -R -n '[inputs | select(length > 0) | capture("^(?<key>[^:]+): (?<value>.*)$")] | from_entries' \
        > "$work/headers.json"

    jq -n \
        --arg method "$method" \
        --arg url "$base_url$path" \
        --arg request_body "$request_body" \
        --arg publishable_key "$publishable_key" \
        --arg signing_key_id "$signing_key_id" \
        --arg signing_public_key "$SIGNING_PUBLIC_KEY" \
        --arg nonce "$nonce" \
        --argjson status "$status" \
        --slurpfile headers "$work/headers.json" \
        --rawfile body "$work/body" \
        '{
            request: {method: $method, url: $url, publishable_key: $publishable_key, signing_key_id: $signing_key_id, nonce: $nonce, body: (if $request_body == "" then null else ($request_body | fromjson) end)},
            signing_public_key: $signing_public_key,
            response: {status: $status, headers: $headers[0], body: $body}
        }' > "Recorded/$name.json"

    echo "Recorded $name with the status $status."
}

send() {
    path=$1
    publishable_key=$2
    request_body=$3

    curl -s -o /dev/null -w "Sent $path with the status %{http_code}.\n" -X POST "$base_url$path" \
        -H "Seatify-Publishable-Key: $publishable_key" \
        -H "Content-Type: application/json" \
        --data "$request_body"
}

device='{"fingerprint":"scratch-swift-sdk","hostname":"scratch-swift-sdk"}'
claim_body='{"key":"'$LICENSE_KEY'","device":'$device',"customer":{"external_ref":"scratch-swift-sdk","email":"scratch-swift-sdk@example.com"}}'
device_body='{"key":"'$LICENSE_KEY'","device":'$device'}'
unknown_key_body='{"key":"NOT-A-LICENSE-KEY","device":'$device'}'

record ping-200 GET /v1/ping "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID"
record ping-400-unknown-signing-key GET /v1/ping "$PUBLISHABLE_KEY" zzzzzzzzzzzzzzzz
record ping-401 GET /v1/ping sfy_pk_notavalidkey00000000000 "$SIGNING_KEY_ID"
record claim-200 POST /v1/licenses/claim "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$claim_body"
record validate-200 POST /v1/licenses/validate "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$device_body"
record validate-200-license-not-found POST /v1/licenses/validate "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$unknown_key_body"
record heartbeat-200-not-required POST /v1/licenses/heartbeat "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$device_body"
record release-200 POST /v1/licenses/release "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$device_body"
record release-200-not-claimed POST /v1/licenses/release "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$device_body"
record check-out-200-offline-validation-not-enabled POST /v1/licenses/check-out "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$device_body"

plain_body='{"key":"'$PLAIN_LICENSE_KEY'","device":'$device'}'
send /v1/licenses/claim "$PUBLISHABLE_KEY" "$plain_body"
record check-out-200-plain POST /v1/licenses/check-out "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$plain_body"
send /v1/licenses/release "$PUBLISHABLE_KEY" "$plain_body"
record check-out-200-not-claimed POST /v1/licenses/check-out "$PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$plain_body"

encrypted_body='{"key":"'$ENCRYPTED_LICENSE_KEY'","device":'$device'}'
send /v1/licenses/claim "$ENCRYPTED_PUBLISHABLE_KEY" "$encrypted_body"
record check-out-200-encrypted POST /v1/licenses/check-out "$ENCRYPTED_PUBLISHABLE_KEY" "$SIGNING_KEY_ID" "$encrypted_body"
send /v1/licenses/release "$ENCRYPTED_PUBLISHABLE_KEY" "$encrypted_body"
