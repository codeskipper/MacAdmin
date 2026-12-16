#!/usr/bin/env zsh

# dig through the battery charging state file for battery charge limit and return the value
# requires: none (MDM-agnostic)
preference_file_path="/Library/Preferences/com.apple.powerd.charging.plist"
policies_key="policies"

# check if the preference file exists
if [[ ! -f "$preference_file_path" ]]; then
  echo "No powerd charging plist file found, should be there on macOS ≥ 26.4"
  exit 0
fi


# policies are stored as base64 plist data in this file
policies_b64=$(/usr/bin/plutil -extract "$policies_key" raw -o - "$preference_file_path" 2>/dev/null)
if [[ -z "$policies_b64" ]]; then
  echo "No battery charging policy data found"
  exit 0
fi

# decode the base64 policies plist to a temp file for parsing
tmp_plist="/tmp/battery_charging_policies.plist"
printf '%s' "$policies_b64" | /usr/bin/base64 -D 2>/dev/null > "$tmp_plist"

if [[ ! -s "$tmp_plist" ]]; then
  echo "No battery charging policies found"
  rm -f "$tmp_plist"
  exit 0
fi

# extract soclimit from the decoded NSKeyedArchiver plist
# $objects is the keyed archiver array; index 2 is the manualChargeLimit ChargeCtrlPolicy object
soclimit=$(/usr/bin/plutil -extract '$objects'.2.soclimit raw -o - "$tmp_plist" 2>/dev/null)
# rm -f "$tmp_plist"

if [[ -n "$soclimit" ]]; then
  echo "$soclimit"
else
  echo "No soclimit setting found, user may not have set it"
fi

exit 0
