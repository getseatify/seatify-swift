#!/bin/sh
#
# Records answers of the Distribution API from the local Seatify stack into Recorded/.
# The replay tests prove that the SDK builds the same signing string as the API, the query
# string included, and that the SDK checks the signature of a file that Seatify signed.
#
# Copy the values from the dashboard of the local stack.
#
# - PRODUCT_ID is an open product with a published release that has one file for darwin.
# - LICENSE_KEY is an active license of that product.
# - OTHER_LICENSE_KEY is an active license of another product in the same organization.
#
#   PRODUCT_ID=... SIGNING_KEY_ID=... SIGNING_PUBLIC_KEY=... LICENSE_KEY=... OTHER_LICENSE_KEY=... \
#   ./record-distribution.sh
#
# The download of the file needs the download Worker of edge/downloads on port 8787.
#
# Requires curl, jq and uuidgen.

set -eu

cd "$(dirname "$0")"
mkdir -p Recorded

base_url=https://dist.seatify.test
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

record() {
    name=$1
    path=$2
    license_key=$3
    nonce=$(uuidgen | tr '[:upper:]' '[:lower:]')

    if [ -n "$license_key" ]; then
        curl -s -D "$work/headers" -o "$work/body" "$base_url$path" \
            -H "Seatify-License-Key: $license_key" \
            -H "Seatify-Signing-Key: $SIGNING_KEY_ID" \
            -H "Seatify-Nonce: $nonce"
    else
        curl -s -D "$work/headers" -o "$work/body" "$base_url$path" \
            -H "Seatify-Signing-Key: $SIGNING_KEY_ID" \
            -H "Seatify-Nonce: $nonce"
    fi

    status=$(head -n 1 "$work/headers" | cut -d ' ' -f 2)

    sed 1d "$work/headers" | tr -d '\r' \
        | jq -R -n '[inputs | select(length > 0) | capture("^(?<key>[^:]+): (?<value>.*)$")] | from_entries' \
        > "$work/headers.json"

    jq -n \
        --arg url "$base_url$path" \
        --arg license_key "$license_key" \
        --arg signing_key_id "$SIGNING_KEY_ID" \
        --arg signing_public_key "$SIGNING_PUBLIC_KEY" \
        --arg nonce "$nonce" \
        --argjson status "$status" \
        --slurpfile headers "$work/headers.json" \
        --rawfile body "$work/body" \
        '{
            request: {method: "GET", url: $url, license_key: (if $license_key == "" then null else $license_key end), signing_key_id: $signing_key_id, nonce: $nonce, body: null},
            signing_public_key: $signing_public_key,
            response: {status: $status, headers: $headers[0], body: $body}
        }' > "Recorded/$name.json"

    echo "Recorded $name with the status $status."
}

update=/v1/products/$PRODUCT_ID/update

# The version has build metadata, so the recording proves the encoding of the plus sign.
record update-200 "$update?version=1.0.0%2Bbuild.7&platform=darwin&arch=arm64" "$LICENSE_KEY"
record update-200-no-update "$update?version=99.0.0&platform=darwin&arch=arm64" ""
record update-200-product-mismatch "$update?version=1.0.0&platform=darwin&arch=arm64" "$OTHER_LICENSE_KEY"
record update-401 "$update?version=1.0.0&platform=darwin&arch=arm64" NOT-A-LICENSE-KEY
record update-404 "/v1/products/zzzzzzzzzzzzzzzz/update?version=1.0.0&platform=darwin&arch=arm64" ""

artifact_url=$(jq -r '.response.body | fromjson | .update.artifact.url' Recorded/update-200.json)
curl -s -f -L -o Recorded/update-200-artifact.bin "$artifact_url" -H "Seatify-License-Key: $LICENSE_KEY"
echo "Downloaded the file of update-200."
