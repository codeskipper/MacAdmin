#!/usr/bin/env zsh

DIALOG_BIN="/usr/local/bin/dialog"
BATTERY_SETTINGS_URL="x-apple.systempreferences:com.apple.Battery-Settings.extension"

# 1. Verify swiftDialog is installed and this is a laptop with a battery
if [[ ! -x "$DIALOG_BIN" ]]; then
    echo "swiftDialog not found at $DIALOG_BIN"
    exit 1
fi

if ! system_profiler SPPowerDataType 2>/dev/null | grep -q "Battery Information"; then
    echo "No battery detected (desktop Mac). Exiting."
    exit 0
fi

# 2. Check the current Charge Limit (macOS 26.4+ Apple Silicon)
# Same source as sensors/battery_charge_limit.zsh: the "policies" key holds a base64
# NSKeyedArchiver plist; $objects index 2 is the manualChargeLimit ChargeCtrlPolicy.
CHARGING_PLIST="/Library/Preferences/com.apple.powerd.charging.plist"

if [[ ! -f "$CHARGING_PLIST" ]]; then
    echo "No powerd charging plist found (requires macOS 26.4+). Exiting."
    exit 0
fi

CURRENT_LIMIT=$(/usr/bin/plutil -extract policies raw -o - "$CHARGING_PLIST" 2>/dev/null \
    | /usr/bin/base64 -D 2>/dev/null \
    | /usr/bin/plutil -extract '$objects.2.soclimit' raw -o - - 2>/dev/null)

# No manual limit set means macOS charges to 100%
[[ "$CURRENT_LIMIT" == <-> ]] || CURRENT_LIMIT=100

if (( CURRENT_LIMIT <= 80 )); then
    echo "Battery Charge Limit is set to ${CURRENT_LIMIT}%, no nudge needed."
    exit 0
fi
echo "Battery Charge Limit is ${CURRENT_LIMIT}%, nudging user."

# 3. Get the currently logged-in console user (needed if running as root via MDM/LaunchDaemon)
CURRENT_USER=$(stat -f "%Su" /dev/console)
CURRENT_UID=$(id -u "$CURRENT_USER")

if [[ -z "$CURRENT_USER" || "$CURRENT_USER" == "root" ]]; then
    echo "No active user session. Exiting."
    exit 0
fi

# 4. Display the swiftDialog nudge in the user's session
run_as_user() {
    launchctl asuser "$CURRENT_UID" sudo -u "$CURRENT_USER" "$@"
}

run_as_user "$DIALOG_BIN" \
    --title "Extend Your Mac's Battery Lifespan" \
    --message "Your Mac's **Charge Limit** is currently set to **${CURRENT_LIMIT}%**.<br><br>Keeping your battery capped at **80%** significantly reduces chemical wear when plugged in for long periods.<br><br>**How to update:**<br>1. Click **Open Battery Settings** below.<br>2. Click the **info button (ⓘ)** next to **Charging**.<br>3. Drag the **Charge Limit** slider to **80%** and click **Done**." \
    --icon "SF=battery.75percent,colour=green" \
    --button1text "Open Battery Settings" \
    --button2text "Remind Me Later" \
    --infobuttontext "More Info" \
    --infobuttonaction "https://support.apple.com/en-us/102338" \
    --width 520 \
    --height 310 \
    --moveable

DIALOG_EXIT=$?

# 5. If the user clicked "Open Battery Settings" (exit code 0), open the pane & info sheet
if [[ $DIALOG_EXIT -eq 0 ]]; then
    run_as_user open "$BATTERY_SETTINGS_URL"

    # Optional: Automatically click the "Charging" info (i) button via AppleScript
    # Requires Accessibility permissions for Terminal/MDM agent; fails silently if not granted
    sleep 1.2
    run_as_user osascript -e '
        tell application "System Settings" to activate
        tell application "System Events"
            tell process "System Settings"
                try
                    -- Clicks the info button next to Charging in the Battery pane
                    click (first button of group 1 of scroll area 1 of group 1 of group 2 of splitter group 1 of group 1 of window 1 whose description contains "Charging" or help contains "Charging")
                end try
            end tell
        end tell
    ' 2>/dev/null
fi

exit 0
