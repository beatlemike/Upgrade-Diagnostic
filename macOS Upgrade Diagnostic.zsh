#!/bin/zsh --no-rcs

####################################################################################################
#
# macOS Upgrade Diagnostic
#
####################################################################################################
#
# Description
#
#   Collects pre-flight info before a major macOS upgrade: disk space, MDM enrollment,
#   Bootstrap/Secure Tokens, volume owners, software update deferrals, MDM and DDM update
#   state, and Software Update catalog
#
####################################################################################################
#
# HISTORY
#
#   Version 1.0.0, 12.21.2026, Mike Fredette (@beatlemike)
#
####################################################################################################

####################################################################################################
#
# Global Variables
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Jamf Parameters
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

min_free_space="${4:-"25"}"          # Minimum free space in GB before warning (eg: 25)
run_headless="${5:-"No"}"            # Skip swiftDialog and run silently (eg: Yes or No)

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Variable Types
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Where macOS keeps the Restrictions payload settings (deferrals live here)
restrictions_plist="/Library/Managed Preferences/com.apple.applicationaccess.plist"

# Where macOS keeps DDM software update enforcement state
ddm_state_plist="/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist"

# SOFA feed for macOS release dates
sofa_url="https://sofa.macadmins.io/v2/macos_data_feed.json"

# swiftDialog
dialog_bin="/usr/local/bin/dialog"
dialog_title="macOS Upgrade Diagnostic"
dialog_icon="SF=stethoscope"
command_file="/var/tmp/dialog_macos_upgrade_diagnostic.log"
use_dialog="false"
total_steps=15
current_step=0
result_items=()

# Brand colors and the banner look shared by every dialog
org_primary="#000080"
org_accent="#FFFFFF"
dialog_branding=(--title "$dialog_title" --bannerimage "colour=$org_primary" --bannertitle "$dialog_title" --bannerheight 100 --titlefont "colour=$org_accent,weight=bold,size=26" --iconsize 120)

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# User
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Get the logged in user and their home folder
logged_in_user=$(/usr/bin/stat -f %Su /dev/console)
user_home=$(/usr/bin/dscl . -read "/Users/$logged_in_user" NFSHomeDirectory | /usr/bin/awk '{print $2}')

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Use the user's Logs folder if someone's logged in, otherwise the system Logs folder
if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
	log_dir="/Library/Logs/ORG"
else
	log_dir="$user_home/Library/Logs/ORG"
fi
log_name="macOS Upgrade Diagnostic $(/bin/date "+%Y-%m-%d %H.%M.%S").log"
logfile="$log_dir/$log_name"

####################################################################################################
#
# Functions
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Logs a timestamped message to terminal
logMe() {
	local msg="$1"
	local notimestamp="$2"

	if [[ -z "$msg" || -n "$notimestamp" ]]; then
		echo "$msg"
		[[ -n "$logfile" ]] && echo "$msg" >> "$logfile"
		return
	fi

	local ts
	ts=$(date "+%b %e %T")

	echo "$ts $msg"
	[[ -n "$logfile" ]] && echo "$ts $msg" >> "$logfile"
}

# Logs a success message
logSuccess() {
	logMe "✅ $1"
}

# Logs a warning message
logWarn() {
	logMe "⚠️ $1"
}

# Logs an error message
logError() {
	logMe "❌ $1"
}

# Logs each line of piped command output without timestamps
logOutput() {
	local line
	while IFS= read -r line; do
		logMe "$line" "raw"
	done
}

# Logs the closing banner and exits with the given code
exitScript() {
	logMe ""
	logMe "================================================================" "banner"
	if [[ "$1" -eq 0 ]]; then
		logMe " ✅ macOS Upgrade Diagnostic Complete" "banner"
	else
		logMe " ❌ macOS Upgrade Diagnostic Failed ($1)" "banner"
	fi
	logMe "================================================================" "banner"

	exit "$1"
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# SOFA
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Grabs every macOS version and release date (YYYY-MM-DD) from the SOFA feed
getSofaDates() {
	/usr/bin/curl -sfL --compressed --max-time 20 "$sofa_url" 2>/dev/null | /usr/bin/jq -r '.OSVersions[].SecurityReleases[] | "\(.ProductVersion) \(.ReleaseDate[0:10])"' 2>/dev/null
}

# Works out when a macOS version's deferral ends from its SOFA release date
deferralDate() {
	local version="$1"
	local release_date
	local deferral_days

	# Find the version's release date in the SOFA list
	release_date=$(echo "$sofa_dates" | /usr/bin/awk -v version="$version" '$1 == version { print $2; exit }')
	[[ -z "$release_date" ]] && return

	# Same major version as this Mac uses the minor deferral, anything newer uses the major one
	if [[ "${version%%.*}" == "${os_version%%.*}" ]]; then
		deferral_days="$minor_deferral"
	else
		deferral_days="$major_deferral"
	fi
	[[ -z "$deferral_days" ]] && return

	# Add the deferral to the release date
	/bin/date -j -v+"${deferral_days}"d -f "%Y-%m-%d" "$release_date" "+%b %e, %Y" | /usr/bin/tr -s ' '
}

# Adds a full installer's SOFA deferral date to the end of its line
addDeferralDate() {
	local until_date
	until_date=$(deferralDate "$2")
	if [[ -n "$until_date" ]]; then
		echo "$1 until $until_date"
	else
		echo "$1"
	fi
}

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# swiftDialog
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Opens the progress window, unless headless or swiftDialog is missing or nobody is logged in
startProgress() {
	[[ "${run_headless:l}" == "yes" ]] && return
	[[ -x "$dialog_bin" && "$user_logged_in" == "true" ]] || return
	use_dialog="true"

	# Start with a fresh, empty command file
	: > "$command_file"

	# Pop the window in the background so the checks can keep going
	"$dialog_bin" "${dialog_branding[@]}" \
		--icon "$dialog_icon" \
		--message "Checking this computer before a macOS upgrade. This takes about a minute." \
		--progress "$total_steps" \
		--progresstext "Starting..." \
		--button1text "Please Wait" \
		--button1disabled \
		--commandfile "$command_file" \
		--width 600 --height 320 \
		--moveable &> /dev/null &!

	# Give the window a second to show up
	/bin/sleep 1
}

# Bumps the progress bar and shows which check is running
updateProgress() {
	[[ "$use_dialog" == "true" ]] || return
	(( current_step++ ))
	echo "progress: $current_step" >> "$command_file"
	echo "progresstext: $1" >> "$command_file"
}

# Saves a simplified result line for the results window (no commas in the text)
addResult() {
	result_items+=(--listitem "$1,status=$2,statustext=$3")
}

# Closes the progress window and shows the results with a Show Log button
showResults() {
	[[ "$use_dialog" == "true" ]] || return
	local warning_count
	local warning_list
	local result_message
	local dialog_height

	# Close the progress window and clean up
	echo "quit:" >> "$command_file"
	/bin/sleep 1
	/bin/rm -f "$command_file"

	# Count the warnings and errors in the log
	warning_count=$(/usr/bin/grep -c -E "⚠️|❌" "$logfile")
	if (( warning_count > 0 )); then
		# Pull each warning out of the log without its timestamp and stack them one per line
		warning_list=$(/usr/bin/grep -E "⚠️|❌" "$logfile" | /usr/bin/sed -E 's/^[A-Z][a-z]{2} +[0-9]+ [0-9:]+ //' | /usr/bin/paste -sd '|' - | /usr/bin/sed 's/|/**<br>**/g')
		result_message="**$warning_list**<br>Click **Show Log** for the details."
	else
		result_message="**✅ No warnings found.** Click **Show Log** for the full results."
	fi

	# Size the window to fit every result row (two array entries each) and warning line, up to 900
	dialog_height=$(( 230 + 42 * ${#result_items[@]} / 2 ))
	(( warning_count > 1 )) && dialog_height=$(( dialog_height + 28 * (warning_count - 1) ))
	(( dialog_height > 900 )) && dialog_height=900

	# Show the results and open the log if they ask for it
	"$dialog_bin" "${dialog_branding[@]}" \
		--icon "$dialog_icon" \
		--message "$result_message" \
		"${result_items[@]}" \
		--button1text "Done" \
		--button2text "Show Log" \
		--width 850 --height "$dialog_height" \
		--moveable &> /dev/null
	if [[ $? -eq 2 ]]; then
		/bin/launchctl asuser "$(/usr/bin/id -u "$logged_in_user")" /usr/bin/open "$logfile"
	fi
}

####################################################################################################
#
# Do The Thing
#
####################################################################################################

/bin/mkdir -p "$log_dir"
[[ "$log_dir" == "$user_home"* ]] && /usr/sbin/chown -R "$logged_in_user" "$log_dir"
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Begin Log
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "================================================================" "banner"
logMe " macOS Upgrade Diagnostic" "banner"
logMe "================================================================" "banner"
logMe ""

# Make sure someone is actually logged in (uncomment if the script requires a logged in user)
# if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
# 	logError "No user logged in"
# 	exitScript 1
# fi

# Note whether someone is logged in so user checks can be skipped when nobody is
if [[ -z "$logged_in_user" || "$logged_in_user" == "root" || "$logged_in_user" == "loginwindow" ]]; then
	user_logged_in="false"
	logWarn "No user logged in"
else
	user_logged_in="true"
	logSuccess "Logged in user: $logged_in_user"
	logSuccess "User home: $user_home"
fi
logMe ""

# Show the progress window if we can, otherwise stay silent
startProgress

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# System Info
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "----------------------------------------------------------------" "banner"
logMe " System Info" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "System Info"

# Who, what, and which chip are we dealing with
os_version=$(/usr/bin/sw_vers -productVersion)
logMe "Hostname: $(/usr/sbin/scutil --get ComputerName)"
logMe "macOS Version: $os_version"
logMe "Build: $(/usr/bin/sw_vers -buildVersion)"
logMe "Architecture: $(/usr/bin/uname -m)"
logMe ""

# Add the macOS version to the results window
addResult "macOS Version" "success" "$os_version"

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Disk Space
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "----------------------------------------------------------------" "banner"
logMe " Disk Space Check" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Disk Space Check"

# Grab the boot volume's size and free space in GB, then work out what's used
read -r disk_total free_space <<< "$(/bin/df -g / | /usr/bin/awk 'NR==2 {print $2, $4}')"
logMe "Total: ${disk_total}GB"
logMe "Used: $(( disk_total - free_space ))GB"
logMe "Free: ${free_space}GB"
logMe ""

# See if there's room for the installer and add it to the results window
if [[ $free_space -lt $min_free_space ]]; then
	logWarn "Less than ${min_free_space}GB free space available (${free_space}GB)"
	addResult "Free Space" "fail" "${free_space}GB"
else
	logSuccess "Sufficient free space detected (${free_space}GB)"
	addResult "Free Space" "success" "${free_space}GB"
fi
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# MDM & Tokens
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

logMe "----------------------------------------------------------------" "banner"
logMe " MDM Enrollment Status" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "MDM Enrollment Status"

# Check whether the Mac is enrolled and user approved (trim the MDM server down to just the host)
enrollment_status=$(/usr/bin/profiles status -type enrollment 2>&1)
echo "$enrollment_status" | /usr/bin/sed -E 's#(MDM server: https?://[^/]+)/.*#\1#' | logOutput
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Supervision Status" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Supervision Status"

# On macOS 11+, ADE or user approved enrollment means the Mac is supervised
if [[ "$enrollment_status" == *"Enrolled via DEP: Yes"* || "$enrollment_status" == *"User Approved"* ]]; then
	logSuccess "Mac is supervised"
	addResult "Supervised" "success" "Yes"
else
	logWarn "Mac does not appear to be supervised"
	addResult "Supervised" "fail" "No"
fi
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Bootstrap Token Status" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Bootstrap Token Status"

# Check whether a Bootstrap Token is escrowed to Jamf and add it to the results window
bootstrap_status=$(/usr/bin/profiles status -type bootstraptoken 2>&1)
echo "$bootstrap_status" | logOutput
if [[ "$bootstrap_status" == *"escrowed to server: YES"* ]]; then
	addResult "Bootstrap Token" "success" "Escrowed"
else
	addResult "Bootstrap Token" "fail" "Not escrowed"
fi
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Secure Token Status (All Users)" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Secure Token Status (All Users)"

# Loop through every real user (UID 500+) and report their Secure Token status
/usr/bin/dscl . list /Users UniqueID | /usr/bin/awk '$2 >= 500 {print $1}' | while read -r local_user; do
	token_status=$(/usr/sbin/sysadminctl -secureTokenStatus "$local_user" 2>&1 | /usr/bin/sed 's/^.*\] //')
	echo "$token_status" | logOutput

	# Add the logged in user's Secure Token status to the results window
	if [[ "$local_user" == "$logged_in_user" ]]; then
		if [[ "$token_status" == *"ENABLED"* ]]; then
			addResult "Secure Token" "success" "Enabled"
		else
			addResult "Secure Token" "fail" "Disabled"
		fi
	fi
done
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Volume Ownership Check" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Volume Ownership Check"

# Skip the check if nobody is logged in
if [[ "$user_logged_in" == "true" ]]; then
	# Volume owners are listed by GUID on the Data volume, so look up the user's GUID first
	user_guid=$(/usr/bin/dscl . -read "/Users/$logged_in_user" GeneratedUID 2>/dev/null | /usr/bin/awk '{print $2}')

	# Pull the user's type and volume owner status out of their block in the APFS user list
	volume_owner=$(/usr/sbin/diskutil apfs listUsers /System/Volumes/Data 2>&1 | /usr/bin/awk -v guid="$user_guid" '
		index($0, guid) { found = 1; print "GUID: " guid; next }
		found && /^\+--/ { exit }
		found && /Type:/ { sub(/^[| ]+/, ""); print }
		found && /Volume Owner:/ { sub(/^[| ]+/, ""); print; owner = 1 }
		END { if (found && !owner) print "Volume Owner: No" }
	')

	# Show what we found, or warn if the user isn't in the list at all
	if [[ -n "$volume_owner" ]]; then
		echo "$volume_owner" | logOutput
	else
		logWarn "$logged_in_user isn't listed as a user on the Data volume"
	fi

	# Add the volume owner status to the results window
	if [[ "$volume_owner" == *"Volume Owner: Yes"* ]]; then
		addResult "Volume Owner" "success" "Yes"
	else
		addResult "Volume Owner" "fail" "No"
	fi
else
	logWarn "No user logged in, skipping"
fi
logMe ""

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Software Update
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Grab SOFA release dates so full installers can show when their deferral ends
sofa_dates=$(getSofaDates)

# Grab the Restrictions profile deferrals
restriction_deferrals=$(/usr/bin/defaults read "$restrictions_plist" 2>&1 | /usr/bin/grep -i -E "defer|delay")

# Convert the DDM state plist to JSON so jq can pick out each setting by name
ddm_json=$(/usr/bin/plutil -convert json -o - "$ddm_state_plist" 2>/dev/null)

# Grab the active DDM target, deadline, and deferral periods (invalid ones are ignored by macOS)
ddm_version=$(printf "%s" "$ddm_json" | /usr/bin/jq -r '[.SUCorePersistedStatePolicyFields.Declarations // {} | .[]][0].TargetOSVersion // empty')
ddm_build=$(printf "%s" "$ddm_json" | /usr/bin/jq -r '[.SUCorePersistedStatePolicyFields.Declarations // {} | .[]][0].TargetBuildVersion // empty')
ddm_deadline=$(printf "%s" "$ddm_json" | /usr/bin/jq -r '[.SUCorePersistedStatePolicyFields.Declarations // {} | .[]][0].TargetLocalDateTime // empty')
ddm_major=$(printf "%s" "$ddm_json" | /usr/bin/jq -r '.SUCorePersistedStatePolicyFields.SUCoreDDMDeclarationGlobalSettings.majorOSDeferralPeriod // empty')
ddm_minor=$(printf "%s" "$ddm_json" | /usr/bin/jq -r '.SUCorePersistedStatePolicyFields.SUCoreDDMDeclarationGlobalSettings.minorOSDeferralPeriod // empty')

# Use the DDM deferral periods for SOFA dates, or fall back to the Restrictions profile ones
major_deferral=${ddm_major:-$(echo "$restriction_deferrals" | /usr/bin/awk -F'[ =;]+' '/MajorOSDeferredInstallDelay/ { print $3 }')}
minor_deferral=${ddm_minor:-$(echo "$restriction_deferrals" | /usr/bin/awk -F'[ =;]+' '/MinorOSDeferredInstallDelay/ { print $3 }')}

logMe "----------------------------------------------------------------" "banner"
logMe " Pending Restart Check" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Pending Restart Check"

# Grab the update list once so we can reuse it in the catalog section
update_list=$(/usr/sbin/softwareupdate --list 2>&1)

# Look for any available update that wants a restart and add it to the results window
if [[ "$update_list" == *"Action: restart"* ]]; then
	logWarn "Available update(s) require a restart"
	addResult "Pending Restart" "error" "Restart needed"
else
	logSuccess "No updates requiring a restart found"
	addResult "Pending Restart" "success" "None"
fi
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Software Update Catalog" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Software Update Catalog"

# List updates Apple is currently offering this Mac, trimmed down to each update's name and version
echo "$update_list" | /usr/bin/awk '
	/^\* Label:/ { next }
	/Title:/ {
		title = $0; sub(/^[ \t]*Title: /, "", title); sub(/, Version:.*/, "", title)
		version = $0; sub(/.*Version: /, "", version); sub(/,.*/, "", version)
		print (index(title, version) ? title : title " " version)
		next
	}
	{ print }
' | logOutput
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " MDM Software Update Deferrals" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "MDM Software Update Deferrals"

# Show any deferral or delay settings pushed by a Restrictions profile
if [[ -n "$restriction_deferrals" ]]; then
	echo "$restriction_deferrals" | logOutput

	# List each deferral in the results window with a friendlier name
	echo "$restriction_deferrals" | /usr/bin/sed -e 's/^ *//' -e 's/;$//' | while IFS=' =' read -r deferral_key deferral_value; do
		case "$deferral_key" in
			enforcedSoftwareUpdateDelay) addResult "MDM Update Deferral" "pending" "$deferral_value days" ;;
			enforcedSoftwareUpdateMajorOSDeferredInstallDelay) addResult "MDM Major OS Deferral" "pending" "$deferral_value days" ;;
			enforcedSoftwareUpdateMinorOSDeferredInstallDelay) addResult "MDM Minor OS Deferral" "pending" "$deferral_value days" ;;
			enforcedSoftwareUpdateNonOSDeferredInstallDelay) addResult "MDM Non-OS Deferral" "pending" "$deferral_value days" ;;
			*) addResult "$deferral_key" "pending" "$deferral_value" ;;
		esac
	done
else
	logSuccess "No Profile Restriction"
	addResult "MDM Deferrals" "success" "None"
fi
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Available Full Installers" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Available Full Installers"

# List full macOS installers minus the "Title:" and size clutter, with SOFA deferral dates
/usr/sbin/softwareupdate --list-full-installers 2>&1 | /usr/bin/sed -E -e 's/^\* Title: //' -e 's/Size: [0-9]+KiB, Build: //' | while IFS= read -r installer_line; do
	if [[ "$installer_line" == *", Deferred: YES" ]]; then
		# Swap "YES" for the SOFA deferral date, or just say Deferred if SOFA doesn't know it
		until_date=$(deferralDate "$(echo "$installer_line" | /usr/bin/sed -E 's/.*Version: ([0-9.]+),.*/\1/')")
		installer_line="${installer_line%: YES}${until_date:+: $until_date}"
	else
		# Drop the not deferred tag
		installer_line="${installer_line%, Deferred: NO}"
	fi
	logMe "$installer_line" "raw"
done
logMe ""

# Grab what the Mac reports back to Jamf for available updates
mdm_updates=$(/usr/libexec/mdmclient AvailableOSUpdates 2>&1)

# Skip both MDM sections on macOS 27, which dropped this mdmclient command
if [[ "$mdm_updates" != *"Unrecognized command"* ]]; then
	logMe "----------------------------------------------------------------" "banner"
	logMe " MDM Available OS Updates" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""
	updateProgress "MDM Available OS Updates"

	# Boil each update down to one line with its type, sorted by name then newest version first
	available_updates=$(echo "$mdm_updates" | /usr/bin/awk '
		# Start a new record at each title and grab its version, deferral, and installer type
		/^Title:/ { n++; sub(/^Title: +/, ""); title[n] = $0 }
		/^Version:/ { version[n] = $2 }
		/^Deferred:/ { sub(/^Deferred: +/, ""); gsub(/ +/, " "); sub(/ \(Date: \)$/, ""); deferred[n] = $0 }
		/^Tags:/ && /InstallAssistant/ { installer[n] = 1 }
		END {
			# Learn the full macOS name for each major version from the full installers
			for (i = 1; i <= n; i++) {
				split(version[i], v, ".")
				if (installer[i]) full_name[v[1]] = title[i]
			}
			for (i = 1; i <= n; i++) {
				split(version[i], v, ".")
				type = ""

				# Label macOS items as a full installer or a software update
				if (installer[i]) type = " (Full Installer)"
				else if (title[i] ~ /^macOS/) type = " (Software Update)"

				# Swap a bare "macOS 27.3" for the full name so both types read the same
				if (!installer[i] && title[i] == "macOS " version[i] && full_name[v[1]] != "") title[i] = full_name[v[1]]

				# Full installer dates are off, so only software updates get a date here
				status = "Not deferred"
				if (deferred[i] ~ /^YES/) {
					status = "Deferred"
					date = deferred[i]
					if (!installer[i] && sub(/.*\(Date: /, "", date) && sub(/\)$/, "", date)) status = "Deferred until " date
				}

				name = (index(title[i], version[i]) ? title[i] : title[i] " " version[i])
				split(title[i], words, " ")
				print words[1] "\t" version[i] "\t" name type " - " status
			}
		}
	' | /usr/bin/sort -t $'\t' -k1,1f -k2,2Vr | /usr/bin/cut -f3-)

	# Show the updates with SOFA deferral dates on full installers, or say there aren't any
	if [[ -n "$available_updates" ]]; then
		echo "$available_updates" | while IFS= read -r available_update; do
			if [[ "$available_update" == *"(Full Installer) - Deferred" ]]; then
				available_update=$(addDeferralDate "$available_update" "$(echo "$available_update" | /usr/bin/sed -E 's/.* ([0-9.]+) \(Full Installer\).*/\1/')")
			fi
			logMe "$available_update" "raw"
		done
	else
		logMe "No available OS updates found"
	fi
	logMe ""

	logMe "----------------------------------------------------------------" "banner"
	logMe " Updates Reported to MDM" "banner"
	logMe "----------------------------------------------------------------" "banner"
	logMe ""
	updateProgress "Updates Reported to MDM"

	# List what gets reported to MDM with deferral dates, sorted by name then newest version
	reported_updates=$(echo "$mdm_updates" | /usr/bin/awk '
		# Remember the deferral for each title
		/^Title:/ { sub(/^Title: +/, ""); title = $0 }
		/^Deferred:/ { sub(/^Deferred: +/, ""); gsub(/ +/, " "); deferral[title] = $0 }

		# Collect the names that actually get reported
		/HumanReadableName =/ { gsub(/.*= |;|"/, ""); reported[++n] = $0 }
		END {
			for (i = 1; i <= n; i++) {
				# Match each reported update to its deferral date
				status = "Not deferred"
				date = deferral[reported[i]]
				if (date ~ /^YES/) {
					status = "Deferred"
					if (sub(/.*\(Date: /, "", date) && sub(/\)$/, "", date)) status = "Deferred until " date
				}
				word_count = split(reported[i], words, " ")
				version = (reported[i] ~ / [0-9.]+$/ ? words[word_count] : "0")
				print words[1] "\t" version "\t" reported[i] " - " status
			}
		}
	' | /usr/bin/sort -t $'\t' -k1,1f -k2,2Vr | /usr/bin/cut -f3-)

	# Show reported updates and add each to the results window (commas break swiftDialog lists)
	if [[ -n "$reported_updates" ]]; then
		echo "$reported_updates" | while IFS= read -r reported_update; do
			logMe "$reported_update" "raw"
			reported_status="${reported_update#* - }"
			if [[ "$reported_status" == "Not deferred" ]]; then
				addResult "${reported_update%% - *}" "success" "Not deferred"
			else
				addResult "${reported_update%% - *}" "pending" "${reported_status//,/}"
			fi
		done
	else
		logMe "No updates reported to MDM"
		addResult "Reported to MDM" "success" "None"
	fi
	logMe ""
else
	# Keep the progress bar in step with the two skipped sections
	(( current_step += 2 ))
fi

logMe "----------------------------------------------------------------" "banner"
logMe " DDM Software Update State" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "DDM Software Update State"

# Turn the deadline into "Dec 21, 2026 at 11:55 PM" for the log and "12/21/2026 11:55PM" for the results window
if [[ -n "$ddm_deadline" ]]; then
	ddm_deadline_short=$(/bin/date -j -f "%Y-%m-%dT%H:%M:%S" "$ddm_deadline" "+%m/%d/%Y %l:%M%p" | /usr/bin/tr -s ' ')
	ddm_deadline=$(/bin/date -j -f "%Y-%m-%dT%H:%M:%S" "$ddm_deadline" "+%b %e, %Y at %l:%M %p" | /usr/bin/tr -s ' ')
fi

# Show the DDM settings in plain English, or say there's nothing set
if [[ -n "$ddm_version$ddm_build$ddm_deadline$ddm_major$ddm_minor" ]]; then
	[[ -n "$ddm_version" ]] && logMe "Update target: macOS $ddm_version" "raw"
	[[ -n "$ddm_build" ]] && logMe "Target build: $ddm_build" "raw"
	[[ -n "$ddm_deadline" ]] && logMe "Deadline: $ddm_deadline" "raw"
	[[ -n "$ddm_major" ]] && logMe "Major OS deferral: $ddm_major days" "raw"
	[[ -n "$ddm_minor" ]] && logMe "Minor OS deferral: $ddm_minor days" "raw"
else
	logMe "No DDM update deadlines or deferrals set"
fi

# Add the DDM target and deferrals to the results window (commas break swiftDialog lists)
if [[ -n "$ddm_version" ]]; then
	addResult "DDM Update Target" "success" "$ddm_version by $ddm_deadline_short"
else
	addResult "DDM Update Target" "success" "None"
fi
if [[ -n "$ddm_major" || -n "$ddm_minor" ]]; then
	addResult "DDM Deferrals" "pending" "Major ${ddm_major:-0} days / Minor ${ddm_minor:-0} days"
else
	addResult "DDM Deferrals" "success" "None"
fi
logMe ""

logMe "----------------------------------------------------------------" "banner"
logMe " Software Update History" "banner"
logMe "----------------------------------------------------------------" "banner"
logMe ""
updateProgress "Software Update History"

# Show the last 20 lines of update history
/usr/sbin/softwareupdate --history 2>&1 | /usr/bin/tail -20 | logOutput
logMe ""

# Point folks to where the receipts live
logSuccess "Log saved to $log_dir"

# Show the results window if the progress window was up
showResults

####################################################################################################
#
# Exit
#
####################################################################################################

exitScript 0
