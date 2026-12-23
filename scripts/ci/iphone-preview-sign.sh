#!/bin/bash
set -euo pipefail

if [[ ${GITHUB_ACTIONS:-} != true || ${RUNNER_ENVIRONMENT:-} != github-hosted ]]; then
  echo 'Run signing only in the protected GitHub-hosted iPhone preview job.' >&2
  exit 1
fi

umask 077
bundle_id=app.luis.GameJournal.preview
signing_dir="${RUNNER_TEMP:?}/tabletop-ledger-iphone-preview"
catalog_dir="$RUNNER_TEMP/tabletop-ledger-preview-catalog"
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
keychain="$signing_dir/signing.keychain-db"
profiles_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
uuid_pattern='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
archive_path="$signing_dir/LedgerPreview.xcarchive"
app_path="$archive_path/Products/Applications/GameJournal.app"

archive_preview() {
  local source_dir=$1 build_number keychain_password profile_uuid profile_name application_id
  if [[ ! ${PREVIEW_CATALOG_SHA256:-} =~ ^[a-f0-9]{64}$ ]]; then
    echo 'Missing protected Preview Firebase configuration digest.' >&2
    return 1
  fi
  : "${PREVIEW_TEAM_ID:?Set PREVIEW_TEAM_ID in the iphone-preview environment}"
  : "${PREVIEW_CERTIFICATE_BASE64:?Set the preview distribution certificate secret}"
  : "${PREVIEW_CERTIFICATE_PASSWORD:?Set the preview distribution certificate password secret}"
  : "${PREVIEW_PROFILE_BASE64:?Set the preview App Store Connect provisioning profile secret}"
  if [[ $(git -C "$source_dir" rev-parse HEAD) != "$PREVIEW_HEAD_SHA" ]]; then
    echo 'The checked-out source does not match the approved SHA.' >&2
    return 1
  fi

  # Keep the three CFBundleVersion components within Apple's 4/2/2 digit limits.
  if (( GITHUB_RUN_NUMBER < 1 || GITHUB_RUN_NUMBER > 999900 || GITHUB_RUN_ATTEMPT < 1 || GITHUB_RUN_ATTEMPT > 99 )); then
    echo 'The workflow run number or attempt exceeds the preview build numbering range.' >&2
    return 1
  fi
  build_number="$((1 + (GITHUB_RUN_NUMBER - 1) / 100)).$(((GITHUB_RUN_NUMBER - 1) % 100)).$GITHUB_RUN_ATTEMPT"

  mkdir "$signing_dir"
  printf '%s' "$PREVIEW_CERTIFICATE_BASE64" | base64 -D > "$signing_dir/distribution.p12"
  printf '%s' "$PREVIEW_PROFILE_BASE64" | base64 -D > "$signing_dir/preview.mobileprovision"
  security cms -D -i "$signing_dir/preview.mobileprovision" -o "$signing_dir/profile.plist"
  profile_uuid=$(plutil -extract UUID raw -o - "$signing_dir/profile.plist")
  profile_name=$(plutil -extract Name raw -o - "$signing_dir/profile.plist")
  application_id=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$signing_dir/profile.plist")
  if [[ ! $profile_uuid =~ $uuid_pattern || $application_id != "$PREVIEW_TEAM_ID.$bundle_id" ]]; then
    echo 'The profile must match the dedicated preview App ID and team.' >&2
    return 1
  fi

  python3 -B "$script_dir/preview_catalog.py" profile "$signing_dir/profile.plist"

  keychain_password=$(openssl rand -hex 24)
  security create-keychain -p "$keychain_password" "$keychain"
  security set-keychain-settings -lut 3600 "$keychain"
  security unlock-keychain -p "$keychain_password" "$keychain"
  security import "$signing_dir/distribution.p12" -k "$keychain" -f pkcs12 \
    -P "$PREVIEW_CERTIFICATE_PASSWORD" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
  security list-keychains -d user -s "$keychain"
  mkdir -p "$profiles_dir"
  printf '%s\n' "$profile_uuid" > "$signing_dir/profile-uuid"
  mv "$signing_dir/preview.mobileprovision" "$profiles_dir/$profile_uuid.mobileprovision"
  rm "$signing_dir/distribution.p12" "$signing_dir/profile.plist"
  unset PREVIEW_CERTIFICATE_BASE64 PREVIEW_CERTIFICATE_PASSWORD PREVIEW_PROFILE_BASE64

  python3 -B "$script_dir/app_signing.py" "$source_dir" "$PREVIEW_TEAM_ID" "$profile_name" \
    "$build_number" "$bundle_id" "$archive_path" "$signing_dir/DerivedData" "$catalog_dir"

  if [[ $(plutil -extract CFBundleIdentifier raw -o - "$app_path/Info.plist") != "$bundle_id" ||
        $(plutil -extract CFBundleVersion raw -o - "$app_path/Info.plist") != "$build_number" ]]; then
    echo 'The archive does not have the expected preview identifier and build number.' >&2
    return 1
  fi
  codesign --verify --strict "$app_path"
  if ! cmp -s "$app_path/embedded.mobileprovision" "$profiles_dir/$profile_uuid.mobileprovision"; then
    echo 'The archive must use the approved Preview profile.' >&2
    return 1
  fi
  python3 -B "$script_dir/preview_catalog.py" verify "$app_path"
  printf 'Ledger Preview · Firebase config SHA-256 %s.\n' "$PREVIEW_CATALOG_SHA256" >> "$GITHUB_STEP_SUMMARY"
}

find_testflight_build() {
  local api_key=$1 build_number=$2 token build_id delay_seconds
  # Apple can accept an upload before it appears in the builds API.
  token=$(xcrun altool --generate-jwt --apiKey "$PREVIEW_ASC_KEY_ID" \
    --apiIssuer "$PREVIEW_ASC_ISSUER_ID" --p8-file-path "$api_key" 2>/dev/null |
    LC_ALL=C grep -Eo 'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+') || return 0
  for delay_seconds in 0 15 30; do
    sleep "$delay_seconds"
    build_id=$(curl --silent --fail --max-time 10 --get 'https://api.appstoreconnect.apple.com/v1/builds' \
      --header "Authorization: Bearer $token" --data-urlencode "filter%5Bapp%5D=$PREVIEW_APP_ID" \
      --data-urlencode "filter%5Bversion%5D=$build_number" --data-urlencode 'limit=2' |
      jq -er 'select(.data | length == 1) | .data[0].id') || continue
    if [[ $build_id =~ $uuid_pattern ]]; then
      printf '%s\n' "$build_id"
      return 0
    fi
  done
  return 0
}

upload_preview() {
  local api_key build_number version profile_uuid testflight_build_id run_url
  : "${PREVIEW_ASC_KEY_BASE64:?Set the protected App Store Connect private key secret}"
  : "${PREVIEW_ASC_KEY_ID:?Set the protected App Store Connect key ID secret}"
  : "${PREVIEW_ASC_ISSUER_ID:?Set the protected App Store Connect issuer ID secret}"
  if [[ ! ${PREVIEW_APP_ID:-} =~ ^[0-9]+$ || ! $PREVIEW_ASC_KEY_ID =~ ^[A-Z0-9]+$ ]]; then
    echo 'Set the numeric preview App Store Connect app ID and a valid key ID.' >&2
    return 1
  fi
  profile_uuid=$(cat "$signing_dir/profile-uuid")
  api_key="$signing_dir/AuthKey_$PREVIEW_ASC_KEY_ID.p8"
  printf '%s' "$PREVIEW_ASC_KEY_BASE64" | base64 -D > "$api_key"
  unset PREVIEW_ASC_KEY_BASE64

  python3 -B - "$signing_dir/ExportOptions.plist" "$bundle_id" "$profile_uuid" "$PREVIEW_TEAM_ID" <<'PY'
import plistlib
import sys

path, bundle, profile, team = sys.argv[1:]
with open(path, "wb") as options:
    plistlib.dump({
        "destination": "upload",
        "method": "app-store-connect",
        "signingStyle": "manual",
        "signingCertificate": "Apple Distribution",
        "provisioningProfiles": {bundle: profile},
        "teamID": team,
        "manageAppVersionAndBuildNumber": False,
        "testFlightInternalTestingOnly": True,
    }, options)
PY

  build_number=$(plutil -extract CFBundleVersion raw -o - "$app_path/Info.plist")
  version=$(plutil -extract CFBundleShortVersionString raw -o - "$app_path/Info.plist")
  if [[ ! $version =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo 'The preview marketing version must be numeric.' >&2
    return 1
  fi
  xcodebuild -quiet -exportArchive -archivePath "$archive_path" \
    -exportOptionsPlist "$signing_dir/ExportOptions.plist" -exportPath "$signing_dir/export" \
    -allowProvisioningUpdates -authenticationKeyPath "$api_key" \
    -authenticationKeyID "$PREVIEW_ASC_KEY_ID" -authenticationKeyIssuerID "$PREVIEW_ASC_ISSUER_ID"

  testflight_build_id=$(find_testflight_build "$api_key" "$build_number")
  rm "$api_key"
  run_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT"
  printf 'version=%s\nbuild=%s\nrun_url=%s\napp_id=%s\ntestflight_build_id=%s\n' \
    "$version" "$build_number" "$run_url" "$PREVIEW_APP_ID" "$testflight_build_id" >> "$GITHUB_OUTPUT"
  printf 'Uploaded internal TestFlight preview %s (%s) for PR #%s at `%s`.\n' \
    "$version" "$build_number" "$PREVIEW_PR_NUMBER" "$PREVIEW_HEAD_SHA" >> "$GITHUB_STEP_SUMMARY"
}

cleanup() {
  local profile_uuid
  rm -rf "$catalog_dir"
  if [[ -f "$signing_dir/profile-uuid" ]]; then
    profile_uuid=$(cat "$signing_dir/profile-uuid")
    if [[ $profile_uuid =~ $uuid_pattern ]]; then
      rm -f "$profiles_dir/$profile_uuid.mobileprovision"
    fi
  fi
  if [[ -f "$keychain" ]]; then
    security delete-keychain "$keychain"
  fi
  rm -rf "$signing_dir"
}

case "${1:-}" in
  archive) archive_preview "$2" ;;
  upload) upload_preview ;;
  cleanup) cleanup ;;
  *) echo 'Usage: iphone-preview-sign.sh {archive <source-directory>|upload|cleanup}' >&2; exit 2 ;;
esac
