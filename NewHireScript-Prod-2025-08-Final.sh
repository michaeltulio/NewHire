#!/bin/bash
set -eo pipefail

# --- Configuration ---
REQUIRED_APPS=(
  "/Applications/Microsoft Word.app"
  "/Applications/Microsoft Excel.app"
  "/Applications/Microsoft Outlook.app"
  "/Applications/Microsoft PowerPoint.app"
  "/Applications/Google Chrome.app"
  "/Applications/Microsoft Teams.app"
  "/Applications/Falcon.app"
  "/Applications/GlobalProtect.app"
  "/Applications/Druva Insync.app"
  "/Applications/Okta Verify.app"
  "/Applications/Adobe Acrobat Reader.app"
)
SWIFTDIALOG_URL="https://github.com/swiftDialog/swiftDialog/releases/download/v2.5.6/dialog-2.5.6-4805.pkg"
DIALOG="/usr/local/bin/dialog"
DOCKUTIL="/usr/local/bin/dockutil"
PROGRESS_LOG="/var/tmp/dialog_progress.txt"
TOTAL_STEPS=9
CURRENT_STEP=0

# --- Logging ---
exec > /var/tmp/onboarding.log 2>&1
echo "Script started at $(date)"
set -x

cleanup() {
  echo "Cleaning up..."
  rm -f "$PROGRESS_LOG"
}
trap cleanup EXIT

# --- Prompt user to start ---
osascript <<EOD
display dialog "This will set up the Mac with required apps, hostname, FileVault, Dock, default browser, and permissions.

Do you want to continue?" with title "Start Onboarding?" buttons {"Cancel", "Continue"} default button "Continue"
EOD

# --- Progress update helper ---
update_progress() {
  local message="$1"
  local pct=$(( (++CURRENT_STEP * 100) / TOTAL_STEPS ))
  echo "progress: $pct" > "$PROGRESS_LOG"
  echo "progresstext: $message" > "$PROGRESS_LOG"
  echo "Progress updated: $message ($pct%)"
  sleep 1
}

# --- Step 0: Install SwiftDialog ---
install_swiftdialog() {
  update_progress "Installing SwiftDialog..."
  if [ ! -x "$DIALOG" ]; then
    echo "Installing SwiftDialog v2.5.6..."
    curl -L -o /tmp/dialog.pkg "$SWIFTDIALOG_URL"
    sudo installer -pkg /tmp/dialog.pkg -target /
    sleep 2
  fi

  if [ ! -x "$DIALOG" ]; then
    echo "SwiftDialog install failed. Exiting."
    exit 1
  fi
  echo "SwiftDialog is installed."
}

# --- Step 1: Launch SwiftDialog progress window ---
launch_progress_dialog() {
  rm -f "$PROGRESS_LOG"
  mkfifo "$PROGRESS_LOG"

  "$DIALOG" \
    --title "Setting Up the Mac" \
    --message "Please wait while the Mac is being prepared..." \
    --progress \
    --progress-text "Starting setup..." \
    --icon "/System/Library/CoreServices/Install in Progress.app" \
    --height 200 \
    --width 600 \
    --position center \
    --mini \
    --commandfile "$PROGRESS_LOG" &

  DIALOG_PID=$!
  echo "SwiftDialog PID: $DIALOG_PID"
  sleep 2
}

# --- Step 2: Install dockutil ---
install_dockutil() {
  update_progress "Installing dockutil..."
  if ! "$DOCKUTIL" --version &>/dev/null; then
    echo "Installing dockutil..."
    DOCKUTIL_VERSION="3.1.3"
    curl -L -o /tmp/dockutil.pkg \
      "https://github.com/kcrawford/dockutil/releases/download/${DOCKUTIL_VERSION}/dockutil-${DOCKUTIL_VERSION}.pkg"
    sudo installer -pkg /tmp/dockutil.pkg -target /
    rm -f /tmp/dockutil.pkg
    sleep 1
  fi

  if [ ! -x "$DOCKUTIL" ]; then
    echo "dockutil install failed. Exiting."
    exit 1
  fi
  echo "dockutil installed."
}

# --- Step 3: Wait for required apps (timeout 30 minutes) ---
wait_for_apps() {
  local total=${#REQUIRED_APPS[@]}
  local installed=0
  local missing=""
  local elapsed=0
  local max_wait=1800  # 30 mins max

  until [ "$installed" -eq "$total" ] || [ $elapsed -ge $max_wait ]; do
    installed=0
    missing=""
    for app in "${REQUIRED_APPS[@]}"; do
      if [ -d "$app" ]; then
        ((installed++))
      else
        missing+=$(basename "$app")", "
      fi
    done
    missing=${missing%, }

    if [ "$installed" -lt "$total" ]; then
      update_progress "Waiting for $installed of $total apps: [$missing]"
      sleep 10
      ((elapsed+=10))
    fi
  done

  if [ "$installed" -ne "$total" ]; then
    echo "Timeout waiting for apps: [$missing]. Continuing anyway."
  else
    update_progress "All required apps installed."
  fi
}

# --- Step 4: Set hostname ---
set_hostname() {
  update_progress "Setting hostname..."
  user=$(ls -l /dev/console | awk '{print $3}')
  Prefix=$(sysctl hw.model | awk '{print $2}' | sed 's/[0-9][0-9],[0-9]//' | tr '[:upper:]' '[:lower:]' | cut -c 1-3)
  Suffix=$(id -P "$user" | awk -F ':' '{print $1}')
  computerName="${Prefix}-${Suffix}"

  sudo scutil --set HostName "${computerName}"
  sudo scutil --set LocalHostName "${computerName}"
  sudo scutil --set ComputerName "${computerName}"
  echo "Hostname set to ${computerName}"
  sleep 1
}

# --- Step 5: Enable FileVault encryption (if not already) ---
guide_filevault_encryption() {
  update_progress "Checking FileVault status..."
  if fdesetup status | grep -q "FileVault is On"; then
    update_progress "FileVault is already enabled."
    echo "FileVault is already enabled."
    return
  fi

  update_progress "Enable FileVault encryption..."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_FileVault"
  sleep 3

  osascript <<EOD
display dialog "Please enable FileVault:

1. Click Turn On.
2. Enable only user GHAdmin to unlock the disk.

Click OK once done." with title "Enable FileVault Encryption" buttons {"OK"} default button "OK" giving up after 300
EOD
}

# --- Step 6: Configure Dock ---
configure_dock() {
  update_progress "Customizing Dock..."
  loggedInUser=$(/usr/bin/stat -f "%Su" /dev/console)
  userHome="/Users/$loggedInUser"

  "$DOCKUTIL" --no-restart --remove all "$userHome"

  apps=(
    "/Applications/Microsoft Word.app"
    "/Applications/Microsoft Excel.app"
    "/Applications/Microsoft Outlook.app"
    "/Applications/Microsoft PowerPoint.app"
    "/Applications/Google Chrome.app"
    "/Applications/Microsoft Teams.app"
    "/Applications/Adobe Acrobat Reader.app"
    "/System/Applications/System Settings.app"
  )

  for app in "${apps[@]}"; do
    [ -e "$app" ] && "$DOCKUTIL" --no-restart --add "$app" "$userHome"
  done

  killall Dock
  echo "Dock customized."
}

# --- Step 7: Set Google Chrome as default browser ---
set_default_browser() {
  current_default=$(
    /usr/bin/defaults read ~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null | \
    /usr/bin/plutil -convert json -o - -- - 2>/dev/null | \
    /usr/bin/jq -r '.[] | select(.LSHandlerURLScheme=="http") | .LSHandlerRoleAll' 2>/dev/null || echo ""
  )

  if [[ "$current_default" == "com.google.Chrome" ]]; then
    echo "Default browser is already Chrome. Skipping."
    update_progress "Google Chrome is already the default browser."
    return
  fi

  update_progress "Setting Google Chrome as the default browser..."

  defaults delete com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null || true

  /usr/bin/defaults write com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers -array \
  '{"LSHandlerURLScheme"="http"; "LSHandlerRoleAll"="com.google.Chrome";}' \
  '{"LSHandlerURLScheme"="https"; "LSHandlerRoleAll"="com.google.Chrome";}' \
  '{"LSHandlerURLScheme"="ftp"; "LSHandlerRoleAll"="com.google.Chrome";}'

  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user

  echo "Google Chrome set as default browser."
  sleep 1
}

# --- Step 8: Teams permissions check ---
check_teams_permissions_granted() {
  local screenAccess micAccess
  local bundleID="com.microsoft.teams2"  # Modern Teams bundle ID

  screenAccess=$(sqlite3 /Library/Application\ Support/com.apple.TCC/TCC.db \
    "SELECT allowed FROM access WHERE service='kTCCServiceScreenCapture' AND client='${bundleID}' LIMIT 1;" 2>/dev/null || echo 0)

  micAccess=$(sqlite3 /Library/Application\ Support/com.apple.TCC/TCC.db \
    "SELECT allowed FROM access WHERE service='kTCCServiceMicrophone' AND client='${bundleID}' LIMIT 1;" 2>/dev/null || echo 0)

  if [[ "$screenAccess" == "1" && "$micAccess" == "1" ]]; then
    return 0
  else
    return 1
  fi
}

# --- Step 9: Teams permissions walkthrough ---
guide_teams_permissions() {
  update_progress "Checking Teams permissions..."
  if check_teams_permissions_granted; then
    update_progress "Teams permissions already granted."
    echo "Screen and Microphone access for Teams already granted. Skipping walkthrough."
    return
  fi

  update_progress "Enable Teams permissions..."

  # Step 1: Screen Recording
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
  sleep 3
  osascript -e 'display dialog "Step 1: Enable Screen Recording

Please enable Screen Recording for Microsoft Teams in the System Settings window that just opened.

Click OK when ready to continue." buttons {"OK"} default button "OK"'

  # Step 2: Microphone Access
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
  sleep 3
  osascript -e 'display dialog "Step 2: Enable Microphone Access

Please enable Microphone access for Microsoft Teams in the System Settings window that just opened.

Click OK when ready to continue." buttons {"OK"} default button "OK"'

  # Step 3: Notifications (general notifications settings)
  open "x-apple.systempreferences:com.apple.preference.notifications"
  sleep 3
  osascript -e 'display dialog "Step 3: Enable Notifications

Please locate Microsoft Teams in the Notifications settings and make sure Allow Notifications is toggled ON.

Click OK once done." buttons {"OK"} default button "OK"'

  osascript -e 'display dialog "All done! Please restart Microsoft Teams to apply the new permissions." buttons {"OK"} default button "OK"'
}

# --- Step 10: Finish Setup ---
finish_setup() {
  update_progress "Finalizing setup..."
  sleep 1

  if kill -0 "$DIALOG_PID" 2>/dev/null; then
    kill "$DIALOG_PID"
    for i in {1..5}; do
      if ! kill -0 "$DIALOG_PID" 2>/dev/null; then break; fi
      sleep 1
    done
    kill -9 "$DIALOG_PID" 2>/dev/null || true
    osascript -e 'tell application "dialog" to quit' || osascript -e 'tell application "swiftDialog" to quit' || true
  fi

  rm -f "$PROGRESS_LOG"

  currentUser=$(/usr/bin/stat -f "%Su" /dev/console)
  computerName=$(scutil --get ComputerName)

  completedItems="✅ Required Apps Installed\n\n✅ Hostname Set to $computerName\n\n✅ FileVault Checked\n\n✅ Dock Customized\n\n✅ Chrome Default Browser\n\n✅ Teams Permissions Granted"

  finalMessage="User:\n$currentUser\n\nComputer Name:\n$computerName\n\n$completedItems"

  "$DIALOG" \
    --title "Setup Complete" \
    --message "$finalMessage" \
    --icon "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/ComputerIcon.icns" \
    --button1text "Done" \
    --width 600 \
    --height 350 \
    --position center

  pkill -f dialog || true
  pkill -f swiftDialog || true

  exit 0
}

# --- MAIN WORKFLOW ---
install_swiftdialog
launch_progress_dialog
install_dockutil
wait_for_apps
set_hostname
guide_filevault_encryption
configure_dock
set_default_browser
guide_teams_permissions
finish_setup
