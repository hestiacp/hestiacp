#!/usr/bin/env bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - Core Function Library                              #
#                                                                           #
#===========================================================================#

# Source conf function for correct variable initialisation
#
# lhs is never trusted: this is called on files that can carry
# attacker-influenced content (e.g. backup exclusion lists), so before
# ever reaching this point a hostile line could smuggle a bogus KEY to
# declare. Two independent gates below stop that:
#  - lhs must be a plain shell identifier (blocks flag-injection via a
#    leading '-', array syntax, and any other non-identifier shape)
#  - lhs must not be one of a fixed set of variables whose value the
#    rest of the codebase (or bash itself) trusts implicitly:
#     - PATH/CDPATH (command resolution), IFS (word splitting),
#       ENV/BASH_ENV/PS4 (auto-executed on shell/xtrace events),
#       LD_PRELOAD/LD_LIBRARY_PATH/LD_AUDIT (dynamic linker), TMPDIR
#       (mktemp target), and BASH_FUNC_* (exported-function smuggling,
#       the Shellshock vector)
#     - Hestia's own path/binary-location globals (BIN, HOMEDIR,
#       USER_DATA, SENDMAIL, ...): these are spliced unquoted into
#       command invocations throughout bin/* (e.g. "$BIN/v-log-action"),
#       so hijacking one is a more direct route to root RCE than PATH is
#     - the E_*/OK return-code constants: silently remapping E_INVALID
#       to 0 would turn a real validation failure into an apparent
#       success for any caller that only checks the exit code
#    ROOT_USER is deliberately not in this list: hestia.conf legitimately
#    sets it, and it's how source_conf itself learns who ROOT_USER is.
# This function can run before check_result/E_INVALID exist (it loads
# hestia.conf during main.sh's own bootstrap), so it must fail closed on
# its own rather than delegating to check_result.
# Reserved names that must never be assigned from user-controlled config.
if [[ -z "${HESTIA_RESERVED_CONF_KEYS+x}" ]]; then
	HESTIA_RESERVED_CONF_KEYS=' PATH IFS CDPATH ENV BASH_ENV PS1 PS2 PS3 PS4 PROMPT_COMMAND LD_PRELOAD LD_LIBRARY_PATH LD_AUDIT TMPDIR SHELLOPTS BASHOPTS BASH_XTRACEFD GLOBIGNORE FIGNORE HISTFILE'
	HESTIA_RESERVED_CONF_KEYS+=' HESTIA BIN HOMEDIR BACKUP USER_DATA WEBTPL MAILTPL DNSTPL RRD SENDMAIL'
	HESTIA_RESERVED_CONF_KEYS+=' HESTIA_INSTALL_DIR HESTIA_COMMON_DIR HESTIA_BACKUP HESTIA_PHP HESTIA_GIT_REPO'
	HESTIA_RESERVED_CONF_KEYS+=' HESTIA_THEMES HESTIA_THEMES_CUSTOM SCRIPT CHECK_RESULT_CALLBACK user'
	HESTIA_RESERVED_CONF_KEYS+=' OK E_ARGS E_INVALID E_NOTEXIST E_EXISTS E_SUSPENDED E_UNSUSPENDED E_INUSE'
	HESTIA_RESERVED_CONF_KEYS+=' E_LIMIT E_PASSWORD E_FORBIDEN E_DISABLED E_PARSING E_DISK E_LA E_CONNECT'
	HESTIA_RESERVED_CONF_KEYS+=' E_FTP E_DB E_RRD E_UPDATE E_RESTART HESTIA_RESERVED_CONF_KEYS HESTIA_OBJECT_KEY_EXCEPTIONS '
	readonly HESTIA_RESERVED_CONF_KEYS
fi
# Object field names that collide with HESTIA_RESERVED_CONF_KEYS but are
# legitimate in object lines (never via source_conf()).
# BACKUP: backup filename field in data/users/<user>/backup.conf.
if [[ -z "${HESTIA_OBJECT_KEY_EXCEPTIONS+x}" ]]; then
	HESTIA_OBJECT_KEY_EXCEPTIONS=' BACKUP '
	readonly HESTIA_OBJECT_KEY_EXCEPTIONS
fi

source_conf() {
	local reserved="$HESTIA_RESERVED_CONF_KEYS"
	# A key is followed by "=". A space alone doesn't separate key and value,
	# or a value that holds a line break could add a key of its own.
	local line key_value='^ *([A-Za-z_][A-Za-z0-9_]*) *= *(.*)$'
	while IFS= read -r line; do
		if [[ ! $line =~ $key_value ]]; then
			continue
		fi
		lhs="${BASH_REMATCH[1]}"
		rhs="${BASH_REMATCH[2]}"
		rhs="${rhs%"${rhs##*[! ]}"}"
		if [[ "$reserved" == *" $lhs "* ]] || [[ "$lhs" == BASH_FUNC_* ]]; then
			continue
		fi

		# Value cleanup (rhs)

		# Remove control characters (tab, newline, null, etc.)
		rhs="${rhs//[[:cntrl:]]/}"

		# Remove inline comments and trailing spaces
		rhs="${rhs%%^\#*}"
		rhs="${rhs%%*( )}"

		# Remove quotes
		rhs="${rhs%\'*}"
		rhs="${rhs#\'*}"

		# Trim leading and trailing spaces (now that quotes are gone)
		rhs="${rhs##*( )}"
		rhs="${rhs%%*( )}"

		declare -g "$lhs=$rhs"
	done < "$1"
}

if [ -z "$user" ]; then
	if [ -z "$ROOT_USER" ]; then
		if [ -z "$HESTIA" ]; then
			# shellcheck source=/etc/hestiacp/hestia.conf
			source /etc/hestiacp/hestia.conf
		fi
		source_conf "$HESTIA/conf/hestia.conf" # load config file
	fi
	user="$ROOT_USER"
fi

# Internal variables
HOMEDIR='/home'
BACKUP='/backup'
BACKUP_GZIP=9
BACKUP_DISK_LIMIT=95
BACKUP_LA_LIMIT=$(grep -c '^processor' /proc/cpuinfo)
RRD_STEP=300
BIN=$HESTIA/bin
HESTIA_INSTALL_DIR="$HESTIA/install/deb"
HESTIA_COMMON_DIR="$HESTIA/install/common"
HESTIA_BACKUP="/root/hst_backups/$(date +%d%m%Y%H%M)"
HESTIA_PHP="$HESTIA/php/bin/php"
USER_DATA=$HESTIA/data/users/$user
WEBTPL=$HESTIA/data/templates/web
MAILTPL=$HESTIA/data/templates/mail
DNSTPL=$HESTIA/data/templates/dns
RRD=$HESTIA/web/rrd
SENDMAIL="$HESTIA/web/inc/mail-wrapper.php"
HESTIA_GIT_REPO="https://raw.githubusercontent.com/hestiacp/hestiacp"
HESTIA_THEMES="$HESTIA/web/css/themes"
HESTIA_THEMES_CUSTOM="$HESTIA/web/css/themes/custom"
SCRIPT="$(basename $0)"
CHECK_RESULT_CALLBACK=""
LE_STAGING='no'

# Return codes
OK=0
E_ARGS=1
E_INVALID=2
E_NOTEXIST=3
E_EXISTS=4
E_SUSPENDED=5
E_UNSUSPENDED=6
E_INUSE=7
E_LIMIT=8
E_PASSWORD=9
E_FORBIDEN=10
E_DISABLED=11
E_PARSING=12
E_DISK=13
E_LA=14
E_CONNECT=15
E_FTP=16
E_DB=17
E_RRD=18
E_UPDATE=19
E_RESTART=20
E_BACKUP=21

# Detect operating system
detect_os() {
	if [ -e "/etc/os-release" ]; then
		get_os_type=$(grep "^ID=" /etc/os-release | cut -f 2 -d '=')
		if [ "$get_os_type" = "ubuntu" ]; then
			if [ -e '/usr/bin/lsb_release' ]; then
				OS_VERSION="$(lsb_release -s -r)"
				OS_TYPE='Ubuntu'
			fi
		elif [ "$get_os_type" = "debian" ]; then
			OS_TYPE='Debian'
			OS_VERSION=$(grep -o "[0-9]\{1,2\}" /etc/debian_version | head -n1)
		fi
	else
		OS_TYPE="Unsupported OS"
		OS_VERSION="Unknown"
	fi
}

# Generate time stamp
new_timestamp() {
	time_n_date=$(date +'%T %F')
	time=$(echo "$time_n_date" | cut -f 1 -d \ )
	date=$(echo "$time_n_date" | cut -f 2 -d \ )
}

# Event string for logger
ARGS=("$@")
for ((I = 1; I <= $#; I++)); do
	if [[ "$HIDE" != "$I" ]]; then
		ARGUMENTS="$ARGUMENTS '${ARGS[${I} - 1]}'"
	else
		ARGUMENTS="$ARGUMENTS '******'"
	fi
done

# Log event function
log_event() {
	if [ -z "$time" ]; then
		LOG_TIME="$(date +'%F %T') $(basename $0)"
	else
		LOG_TIME="$date $time $(basename $0)"
	fi
	if [ "$1" -eq 0 ]; then
		echo "$LOG_TIME $2" >> $HESTIA/log/system.log
	else
		echo "$LOG_TIME $2 [Error $1]" >> $HESTIA/log/error.log
	fi
}

# Log user history
log_history() {
	message=${1//\'/\´} # Avoid single quotes broken the log
	evt_level=${2:-$event_level}
	log_user=${3-$user}
	evt_category=${4:-$event_category}

	# Set default event level and category if not specified
	if [ -z "$evt_level" ]; then
		evt_level="Info"
	fi
	if [ -z "$evt_category" ]; then
		evt_category="System"
	fi

	# Log system events to system log file
	if [ "$log_user" = "system" ]; then
		log=$HESTIA/log/activity.log
	else
		if ! $BIN/v-list-user "$log_user" > /dev/null; then
			return $E_NOTEXIST
		fi
		log=$HESTIA/data/users/$log_user/history.log
	fi
	touch $log

	if [ '300' -lt "$(wc -l $log | cut -f 1 -d ' ')" ]; then
		tail -n 250 $log > $log.moved
		mv -f $log.moved $log
		chmod 660 $log
	fi

	if [ -z "$date" ]; then
		time_n_date=$(date +'%T %F')
		time=$(echo "$time_n_date" | cut -f 1 -d \ )
		date=$(echo "$time_n_date" | cut -f 2 -d \ )
	fi

	curr_str=$(tail -n1 $log | grep "ID=" --text | cut -f2 -d \')
	id="$((curr_str + 1))"
	echo "ID='$id' DATE='$date' TIME='$time' LEVEL='$evt_level' CATEGORY='$evt_category' MESSAGE='$message'" >> $log
}

# Result checker
check_result() {
	if [ $1 -ne 0 ]; then
		local err_code="${3:-$1}"
		if [[ -n "$CHECK_RESULT_CALLBACK" && "$(type -t "$CHECK_RESULT_CALLBACK")" == 'function' ]]; then
			$CHECK_RESULT_CALLBACK "$err_code" "$2"
		else
			echo "Error: $2"
			log_event "$err_code" "$ARGUMENTS"
		fi

		exit $err_code
	fi
}

# Argument list checker
check_args() {
	if [ "$1" -gt "$2" ]; then
		echo "Usage: $(basename $0) $3"
		check_result "$E_ARGS" "not enought arguments" > /dev/null
	fi
}

# Define version check function
version_ge() { test "$(printf '%s\n' "$@" | sort -V | head -n 1)" != "$1" -o -n "$1" -a "$1" = "$2"; }

# Subsystem checker
is_system_enabled() {
	if [ -z "$1" ] || [ "$1" = no ]; then
		check_result "$E_DISABLED" "$2 is not enabled"
	fi
}

# User package check
is_package_full() {
	case "$1" in
		WEB_DOMAINS) used=$(wc -l $USER_DATA/web.conf) ;;
		WEB_ALIASES) used=$(echo "$aliases" | tr ',' '\n' | grep -c .) ;;
		WEB_APPS) used=$(grep -cs "^DOMAIN=" "$USER_DATA/app.conf") ;;
		DNS_DOMAINS) used=$(wc -l $USER_DATA/dns.conf) ;;
		DNS_RECORDS) used=$(wc -l $USER_DATA/dns/$domain.conf) ;;
		MAIL_DOMAINS) used=$(wc -l $USER_DATA/mail.conf) ;;
		MAIL_ACCOUNTS) used=$(wc -l $USER_DATA/mail/$domain.conf) ;;
		DATABASES) used=$(wc -l $USER_DATA/db.conf) ;;
		CRON_JOBS) used=$(wc -l $USER_DATA/cron.conf) ;;
	esac
	used=$(echo "$used" | cut -f 1 -d \ )
	limit=$(grep "^$1=" $USER_DATA/user.conf | cut -f 2 -d \')
	if [ "$1" = WEB_ALIASES ]; then
		# Used is always calculated with the new alias added
		if [ "$limit" != 'unlimited' ] && [[ "$used" -gt "$limit" ]]; then
			check_result "$E_LIMIT" "$1 limit is reached :: upgrade user package"
		fi
	else
		if [ "$limit" != 'unlimited' ] && [[ "$used" -ge "$limit" ]]; then
			check_result "$E_LIMIT" "$1 limit is reached :: upgrade user package"
		fi
	fi
}

# User owner for reseller plugin
get_user_owner() {
	if [ -z "$RESELLER_KEY" ]; then
		owner="$ROOT_USER"
	else
		owner=$(grep "^OWNER" $USER_DATA/user.conf | cut -f 2 -d \')
		if [ -z "$owner" ]; then
			owner="$ROOT_USER"
		fi
	fi
}

# Random password generator
generate_password() {
	matrix=$1
	length=$2
	if [ -z "$matrix" ]; then
		matrix="A-Za-z0-9"
	fi
	if [ -z "$length" ]; then
		length=16
	fi

	attempt=0
	while [ $attempt -lt 100 ]; do
		pass=$(head /dev/urandom | tr -dc "$matrix" | head -c "$length")

		valid=true
		[[ "$matrix" == *"A-Z"* ]] && [[ ! "$pass" =~ [[:upper:]] ]] && valid=false
		[[ "$matrix" == *"a-z"* ]] && [[ ! "$pass" =~ [[:lower:]] ]] && valid=false
		[[ "$matrix" == *"0-9"* ]] && [[ ! "$pass" =~ [[:digit:]] ]] && valid=false

		if [[ "$matrix" =~ [^A-Za-z0-9-] ]]; then
			[[ ! "$pass" =~ [^a-zA-Z0-9] ]] && valid=false
		fi

		if [ "$valid" = true ]; then
			printf "%s" "$pass"
			return
		fi
		attempt=$((attempt + 1))
	done
	# Fallback if impossible
	printf "%s" "$pass"
}

# Package existence check
is_package_valid() {
	if [ -z $1 ]; then
		if [ ! -e "$HESTIA/data/packages/$package.pkg" ]; then
			check_result "$E_NOTEXIST" "package $package doesn't exist"
		fi
	else
		if [ ! -e "$HESTIA/data/packages/$1.pkg" ]; then
			check_result "$E_NOTEXIST" "package $1 doesn't exist"
		fi
	fi

}

is_package_new() {
	if [ -e "$HESTIA/data/packages/$1.pkg" ]; then
		echo "Error: package $1 already exists."
		log_event "$E_EXISTS" "$ARGUMENTS"
		exit "$E_EXISTS"
	fi
}

# Validate system type
is_type_valid() {
	if [ -z "$(echo $1 | grep -w $2)" ]; then
		check_result "$E_INVALID" "$2 type is invalid"
	fi
}

# Check user backup settings
is_backup_enabled() {
	BACKUPS=$(grep "^BACKUPS=" $USER_DATA/user.conf | cut -f2 -d \')
	if [ -z "$BACKUPS" ] || [[ "$BACKUPS" -le '0' ]]; then
		check_result "$E_DISABLED" "user backup is disabled"
	fi
}

is_incremental_backup_enabled() {
	BACKUPS_INCREMENTAL=$(grep "^BACKUPS_INCREMENTAL=" $USER_DATA/user.conf | cut -f2 -d \')
	if [ -z "$BACKUPS_INCREMENTAL" ] || [[ "$BACKUPS_INCREMENTAL" != "yes" ]]; then
		check_result "$E_DISABLED" "incremental backups are disabled"
	fi
}

# Check user backup settings
is_backup_scheduled() {
	if [ -e "$HESTIA/data/queue/backup.pipe" ]; then
		check_q=$(grep " $user " $HESTIA/data/queue/backup.pipe | grep $1)
		if [ -n "$check_q" ]; then
			check_result "$E_EXISTS" "$1 is already scheduled"
		fi
	fi
}

# Check if object is new
is_object_new() {
	if [ $2 = 'USER' ]; then
		if [ -d "$USER_DATA" ]; then
			object="OK"
		fi
	else
		object=$(grep -F "$2='$3'" $USER_DATA/$1.conf)
	fi
	if [ -n "$object" ]; then
		check_result "$E_EXISTS" "$2=$3 already exists"
	fi
}

# Check if object is valid
is_object_valid() {
	if [ $2 = 'USER' ]; then
		tstpath="$(readlink -f "$HESTIA/data/users/$3")"
		if [ "$(dirname "$tstpath")" != "$(readlink -f "$HESTIA/data/users")" ] || [ ! -d "$HESTIA/data/users/$3" ]; then
			check_result "$E_NOTEXIST" "$1 $3 doesn't exist"
		fi
	elif [ $2 = 'KEY' ]; then
		local key="$(basename "$3")"

		if [[ -z "$key" || ${#key} -lt 16 ]] || [[ ! -f "$HESTIA/data/access-keys/${key}" && ! -f "$HESTIA/data/access-keys/$key" ]]; then
			check_result "$E_NOTEXIST" "$1 $3 doesn't exist"
		fi
	else
		object=$(grep -F "$2='$3'" $HESTIA/data/users/$user/$1.conf)
		if [ -z "$object" ]; then
			arg1=$(basename $1)
			arg2=$(echo $2 | tr '[:upper:]' '[:lower:]')
			check_result "$E_NOTEXIST" "$arg1 $arg2 $3 doesn't exist"
		fi
	fi
}

# Check if a object string with key values pairs has the correct format and load it afterwards
parse_object_kv_list_non_eval() {
	local str
	local objkv obj_key obj_val
	local OLD_IFS="$IFS"

	str=${@//$'\n'/ }
	str=${str//\"/\\\"}
	str=${str//$/\\$}
	IFS=$'\n'

	# Extract and loop trough each key-value pair. (Regex test: https://regex101.com/r/eiMufk/5)
	for objkv in $(echo "$str" | perl -n -e "while(/\b([a-zA-Z]+[\w]*)='(.*?)'(\s|\$)/g) {print \$1.'='.\$2 . \"\n\" }"); do

		if ! [[ "$objkv" =~ ^([[:alnum:]][_[:alnum:]]{0,64}[[:alnum:]])=(\'?[^\']+?\'?)?$ ]]; then
			check_result "$E_INVALID" "Invalid key value format [$objkv]"
		fi

		obj_key=${objkv%%=*} # strip everything after first  '=' char
		obj_val=${objkv#*=}  # strip everything before first '=' char
		if [[ ! "$obj_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
			continue
		fi
		if [[ "$HESTIA_OBJECT_KEY_EXCEPTIONS" != *" $obj_key "* ]] \
			&& { [[ "$HESTIA_RESERVED_CONF_KEYS" == *" $obj_key "* ]] || [[ "$obj_key" == BASH_FUNC_* ]]; }; then
			continue
		fi
		declare -g "$obj_key=$obj_val"

	done
	IFS="$OLD_IFS"
}

# Check if a object string with key values pairs has the correct format and load it afterwards
_parse_object_kv_list_php() {
	local str check_status validated_output
	local IFS=$'\n'

	str=${@//$'\n'/ }

	validated_output=$(
		"$HESTIA_PHP" "$HESTIA/func/object-parser.php" \
			line-shell \
			"$str" \
			"$HESTIA_RESERVED_CONF_KEYS" \
			"$HESTIA_OBJECT_KEY_EXCEPTIONS"
	)
	check_status=$?

	check_result "$check_status" "Invalid object format: ${str}" "$E_INVALID"

	eval "$validated_output"
}

parse_object_kv_list() {
	_parse_object_kv_list_php "$@"
}

# Parse a key=value file from an untrusted source (a backup or a snapshot) and
# import only the named keys. Every other key is ignored, so the file can't
# overwrite script variables such as tmpdir or HOMEDIR.
# Usage: parse_untrusted_conf_file FILE KEY...
parse_untrusted_conf_file() {
	local file="$1" key output
	shift
	output=$(
		parse_object_kv_list "$(cat -- "$file")" || exit $?
		for key in "$@"; do
			printf '%s=%q\n' "$key" "${!key-}"
		done
	) || return $?
	eval "$output"
}

# Check if object is supended
is_object_suspended() {
	if [ "$2" = 'USER' ]; then
		spnd=$(grep "SUSPENDED='yes'" $USER_DATA/$1.conf)
	else
		spnd=$(grep -F "$2='$3'" $USER_DATA/$1.conf | grep "SUSPENDED='yes'")
	fi
	if [ -z "$spnd" ]; then
		check_result "$E_UNSUSPENDED" "$(basename $1) $3 is not suspended"
	fi
}

# Check if object is unsupended
is_object_unsuspended() {
	if [ $2 = 'USER' ]; then
		spnd=$(grep "SUSPENDED='yes'" "$USER_DATA/$1.conf")
	else
		spnd=$(grep -F "$2='$3'" $USER_DATA/$1.conf | grep "SUSPENDED='yes'")
	fi
	if [ -n "$spnd" ]; then
		check_result "$E_SUSPENDED" "$(basename $1) $3 is suspended"
	fi
}

# Check if object value is empty
is_object_value_empty() {
	str=$(grep -F "$2='$3'" $USER_DATA/$1.conf)
	parse_object_kv_list "$str"
	local varname="${4#\$}"
	value="${!varname}"
	if [ -n "$value" ] && [ "$value" != 'no' ]; then
		check_result "$E_EXISTS" "${4//$/}=$value already exists"
	fi
}

# Check if object value is empty
is_object_value_exist() {
	str=$(grep -F "$2='$3'" $USER_DATA/$1.conf)
	parse_object_kv_list "$str"
	local varname="${4#\$}"
	value="${!varname}"
	if [ -z "$value" ] || [ "$value" = 'no' ]; then
		check_result "$E_NOTEXIST" "${4//$/}=$value doesn't exist"
	fi
}

# Check if a secret is passed via a temporary file
is_secret_file() {
	local file="$1"
	local owner

	# Only accept the temp files Hestia itself creates for this purpose
	[[ "$file" =~ ^/tmp/(vst|php|hst[_.]?|tmp\.)[A-Za-z0-9]{6,32}$ ]] || return 1
	[[ -f "$file" && ! -L "$file" ]] || return 1

	owner="$(stat -c '%u' "$file" 2> /dev/null)" || return 1
	[[ "$owner" == "0" || "$owner" == "${SUDO_UID:--1}" ]]
}

# Check if password is transmitted via file
is_password_valid() {
	[[ "$password" == /tmp/* ]] || return 0
	is_secret_file "$password" || check_result "$E_INVALID" "Invalid password file"
	password="$(head -n1 "$password")"
}

# Check if hash is transmitted via file
is_hash_valid() {
	[[ "$hash" == /tmp/* ]] || return 0
	is_secret_file "$hash" || check_result "$E_INVALID" "Invalid hash file"
	hash="$(head -n1 "$hash")"
}

# Check if directory is a symlink
is_dir_symlink() {
	if [[ -L "$1" ]]; then
		check_result "$E_FORBIDEN" "$1 directory is a symlink"
	fi
}

# Change the working directory to a directory inside a user's home without
# following symlinks.
#
# Depending on the setup the user owns $HOMEDIR/$user (shell users, or when the
# SFTP jail is disabled) and can then rename or replace any entry in it,
# including root-owned ones such as "web" and "mail". Directories below those
# (web/$domain, mail/$domain, .ssh, ...) are always owned by the user. Checking
# a path once with is_dir_symlink and operating on the same path name as root
# afterwards is therefore racy.
#
# This function enters every path component one at a time and then verifies
# the physical working directory (getcwd, which is bound to the inode), so
# that subsequent *relative* operations stay inside the verified directory
# even if the user swaps path components afterwards.
#
# With "root" as third argument the final directory must also be owned by root
# and not be writable by group or others (this is enforced if it isn't the
# case), which guarantees that the user can't add, rename or replace entries
# directly inside it. Only use it for directories that are meant to be owned
# by root, such as "web" and "mail".
#
# Returns non-zero and sets $cd_user_dir_error on failure. The working
# directory is changed, so call it from a subshell unless that is intended:
#   (cd_user_dir "$user" "web/$domain" && chmod 751 .)
# Usage: cd_user_dir USER RELATIVE_PATH [root]
cd_user_dir() {
	local dir_user="$1" dir_path="$2" home expected part owner_mode
	local -a parts
	cd_user_dir_error=''

	if [ -z "$dir_user" ] || [ -z "$dir_path" ]; then
		cd_user_dir_error="cd_user_dir: missing argument"
		return "$E_ARGS"
	fi

	home=$(realpath -e -- "$HOMEDIR/$dir_user" 2> /dev/null)
	if [ -z "$home" ] || ! cd -P -- "$home" 2> /dev/null; then
		cd_user_dir_error="home directory of $dir_user doesn't exist"
		return "$E_NOTEXIST"
	fi

	expected="$home"
	IFS='/' read -r -a parts <<< "$dir_path"
	for part in "${parts[@]}"; do
		if [ -z "$part" ] || [ "$part" = '.' ] || [ "$part" = '..' ]; then
			cd_user_dir_error="invalid path $dir_path"
			return "$E_INVALID"
		fi
		expected="$expected/$part"
		# The "./" prefix keeps cd from searching $CDPATH
		if [ -L "./$part" ] || [ ! -d "./$part" ] || ! cd -P -- "./$part" 2> /dev/null \
			|| [ "$(realpath -e -- . 2> /dev/null)" != "$expected" ]; then
			cd_user_dir_error="$HOMEDIR/$dir_user/$dir_path is not a directory or is a symlink"
			return "$E_FORBIDEN"
		fi
	done

	if [ "$3" = 'root' ]; then
		owner_mode=$(stat -c '%u:%a' -- . 2> /dev/null)
		if [ "${owner_mode%%:*}" != '0' ] || ((8#${owner_mode##*:} & 8#022)); then
			# Older versions left "web" owned by the user in some cases (e.g.
			# after a restic restore). "." is the verified directory itself,
			# so it is safe to take it over: from here on the user can't
			# change its entries any more. What is already inside stays
			# untrusted, callers must not follow symlinks in it.
			chown root . 2> /dev/null && chmod go-w . 2> /dev/null
			owner_mode=$(stat -c '%u:%a' -- . 2> /dev/null)
			if [ "${owner_mode%%:*}" != '0' ] || ((8#${owner_mode##*:} & 8#022)); then
				cd_user_dir_error="$HOMEDIR/$dir_user/$dir_path is not owned by root or is writable by others"
				return "$E_FORBIDEN"
			fi
		fi
	fi

	return 0
}

# Same as cd_user_dir, but reports the error and exits on failure. Call it from
# a subshell to keep the working directory and to decide yourself whether the
# failure is fatal for the script:
#   (
#       enter_user_dir "$user" "mail" root
#       chown -h "$user:mail" -- "./$domain_idn"
#       exit 0
#   ) || exit $?
# Usage: enter_user_dir USER RELATIVE_PATH [root]
enter_user_dir() {
	cd_user_dir "$@"
	check_result $? "$cd_user_dir_error"
}

# Move NAME from the root-owned directory SUBDIR (e.g. "web") in the home of
# OLD_USER to the same directory in the home of NEW_USER, without following
# symlinks either user could have swapped in. The verified destination is held
# open on fd 3 and addressed through /proc/self/fd/3, so it can't be redirected
# after verification.
# Usage: move_user_dir_entry OLD_USER NEW_USER SUBDIR NAME
move_user_dir_entry() {
	(
		enter_user_dir "$2" "$3" root
		exec 3< .
		enter_user_dir "$1" "$3" root
		if [ -L "./$4" ] || [ ! -e "./$4" ]; then
			check_result "$E_FORBIDEN" "$HOMEDIR/$1/$3/$4 doesn't exist or is a symlink"
		fi
		if [ -e "/proc/self/fd/3/$4" ] || [ -L "/proc/self/fd/3/$4" ]; then
			check_result "$E_EXISTS" "$HOMEDIR/$2/$3/$4 already exists"
		fi
		mv -- "./$4" "/proc/self/fd/3/$4"
	)
}

# chown everything below a directory in a user's home that matches the given
# find tests. find starts in the verified directory, never follows symlinks
# and -execdir doesn't race on intermediate path components.
# Usage: chown_user_dir_files USER RELATIVE_PATH OWNER[:GROUP] FIND_TESTS...
chown_user_dir_files() {
	local dir_user="$1" dir_path="$2" owner="$3"
	shift 3
	(
		cd_user_dir "$dir_user" "$dir_path" || exit
		# find refuses -execdir if PATH contains relative or empty entries
		PATH='/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
			find . "$@" -execdir chown -h "$owner" -- {} +
	)
}

# Restore a path from a restic snapshot into the home directory of $user.
#
# Nothing in a snapshot can be trusted: a user who owns the home directory
# (shell users, or the SFTP jail is disabled) can replace any entry in it with
# a symlink before the backup runs, and restic recreates such symlinks when
# restoring. Root therefore never resolves a path through the restored tree
# and never writes below the home directory through a path the user controls:
#  - restic restores into a root only staging directory, which the user can't
#    change afterwards. Every component of the staged path is checked not to
#    be a symlink before root uses it, a restored symlink there is rejected.
#  - Excluded entries are left out while root archives the staged tree (tar
#    doesn't follow symlinks). Nothing is ever deleted from the staged tree.
#  - The archive is unpacked with the privileges of the user, so a symlink
#    below the home directory can't redirect a write to anything the user
#    couldn't write to anyway.
# The home directory of a SFTP jailed user is owned by root and the user
# can't create entries in it. Missing top level entries are created by root
# instead, which is safe because nothing in a root owned directory can be
# renamed or replaced by the user. The owner of the home directory is never
# changed. Ownership of the restored files is the user's, ACLs and extended
# attributes are not restored.
#
# Usage: restic_restore_user_path SNAPSHOT [RELATIVE_PATH] [--exclude ABSOLUTE_PATH]...
#   RELATIVE_PATH is relative to /home/$user (empty for the whole home dir)
restic_restore_user_path() {
	local snapshot="$1" rel="$2" home="$HOMEDIR/$user" staging staged part prefix ex name top
	local rc=0 skip i
	local -a rel_parts=() excludes=() tar_excludes=() walk=()
	shift 2

	while [[ "$rel" == */ ]]; do rel="${rel%/}"; done
	if [[ "$rel" == *$'\n'* ]] || { [ -n "$rel" ] \
		&& [[ "/$rel/" == *'/../'* || "/$rel/" == *'/./'* || "/$rel/" == *'//'* ]]; }; then
		echo "Error: invalid restore path $rel"
		return "$E_INVALID"
	fi
	prefix="/home/$user${rel:+/$rel}/"
	while [ "$#" -gt 0 ]; do
		ex="$2"
		while [[ "$ex" == */ ]]; do ex="${ex%/}"; done
		if [ "$1" != '--exclude' ] || [[ "$ex" != "/home/$user/"?* ]] \
			|| [[ "$ex/" == *'/../'* || "$ex" == *$'\n'* ]]; then
			echo "Error: unsupported restore option $1 $2"
			return "$E_INVALID"
		fi
		excludes+=("$ex")
		# The same exclude relative to the restored path, for tar
		if [[ "$ex" == "$prefix"?* ]]; then
			tar_excludes+=("--exclude=./${ex#"$prefix"}")
		fi
		shift 2
	done
	if [ "${#tar_excludes[@]}" -gt 0 ]; then
		tar_excludes=(--anchored --no-wildcards "${tar_excludes[@]}")
	fi

	# Stage inside the caller's root only $tmpdir when there is one: the
	# restore scripts parse backup.conf, which overwrites $BACKUP with the
	# value stored in the backup.
	if [ -n "$tmpdir" ] && [ -d "$tmpdir" ] && [ ! -L "$tmpdir" ]; then
		staging=$(mktemp -p "$tmpdir" -d) || return "$E_NOTEXIST"
	else
		staging=$(mktemp -p "${BACKUP_TEMP:-$BACKUP}" -d) || return "$E_NOTEXIST"
	fi
	chmod 700 "$staging"

	# restic doesn't accept --include together with --exclude. The excludes of
	# a single path are applied when the staged tree is archived below.
	if [ -z "$rel" ]; then
		restic --repo "${REPO%/}/$user" --password-file "$USER_DATA/restic.conf" \
			restore "$snapshot" "${excludes[@]/#/--exclude=}" \
			--target "$staging" || rc=$?
	else
		restic --repo "${REPO%/}/$user" --password-file "$USER_DATA/restic.conf" \
			restore "$snapshot" --include "/home/$user/$rel" \
			--target "$staging" || rc=$?
		IFS='/' read -r -a rel_parts <<< "$rel"
	fi

	# Walk the staged path component by component, without following anything.
	# The restored path itself may be a symlink (e.g. a single file restored
	# with v-restore-file-restic): it is put in place by the user and root
	# never resolves it. Every component above it has to be a directory.
	staged="$staging"
	walk=(home "$user" "${rel_parts[@]}")
	if [ "$rc" -eq 0 ]; then
		for i in "${!walk[@]}"; do
			staged="$staged/${walk[$i]}"
			if [ -L "$staged" ]; then
				if [ -n "$rel" ] && [ "$i" -eq "$((${#walk[@]} - 1))" ]; then
					break
				fi
				echo "Error: ${staged#"$staging"} is a symlink in the snapshot, not restored"
				rc="$E_FORBIDEN"
				break
			elif [ ! -e "$staged" ]; then
				# Not in the snapshot, nothing to restore
				staged=''
				break
			fi
		done
	fi

	if [ "$rc" -eq 0 ] && [ -n "$staged" ]; then
		if [ "$(stat -c '%u' -- "$home")" = "$(id -u "$user")" ]; then
			# The user owns the home directory and can create everything
			restic_unpack_as_user "$staged" "$home${rel:+/$rel}" "${tar_excludes[@]}" || rc=$?
		elif [ -z "$rel" ]; then
			while IFS= read -r -d '' name; do
				skip=no
				for ex in "${excludes[@]}"; do
					[ "$ex" = "/home/$user/$name" ] && skip=yes
				done
				if [ "$skip" = no ]; then
					restic_restore_top_entry "$staged/$name" "$name" || rc=$?
				fi
			done < <(find "$staged" -mindepth 1 -maxdepth 1 -printf '%f\0')
		else
			top="${rel%%/*}"
			if [ "$rel" = "$top" ]; then
				restic_restore_top_entry "$staged" "$top" "${tar_excludes[@]}" || rc=$?
			else
				if [ ! -e "$home/$top" ] && [ ! -L "$home/$top" ]; then
					# The staged $top was checked above to be a directory
					restic_create_top_dir "$staging/home/$user/$top" "$top" || rc=$?
				fi
				if [ "$rc" -eq 0 ]; then
					restic_unpack_as_user "$staged" "$home/$rel" "${tar_excludes[@]}" || rc=$?
				fi
			fi
		fi
	fi

	rm -rf -- "$staging"
	return "$rc"
}

# Helper of restic_restore_user_path: archive the checked staged path SOURCE
# as root (tar doesn't follow symlinks) and unpack it with the privileges of
# the user as DEST.
# Usage: restic_unpack_as_user SOURCE DEST [TAR_OPTIONS...]
restic_unpack_as_user() {
	local src="$1" dest="$2"
	local -a status
	shift 2

	if [ -d "$src" ] && [ ! -L "$src" ]; then
		user_exec mkdir -p -- "$dest" || return "$E_NOTEXIST"
		tar -C "$src" -cf - "$@" . \
			| user_exec tar -xpf - -C "$dest" --no-overwrite-dir
		status=("${PIPESTATUS[@]}")
	else
		user_exec mkdir -p -- "${dest%/*}" || return "$E_NOTEXIST"
		tar -C "${src%/*}" -cf - -- "${src##*/}" \
			| user_exec tar -xpf - -C "${dest%/*}" --no-overwrite-dir
		status=("${PIPESTATUS[@]}")
	fi
	if [ "${status[0]}" -ne 0 ] || [ "${status[1]}" -ne 0 ]; then
		return "$E_NOTEXIST"
	fi
}

# Helper of restic_restore_user_path: create the missing top level directory
# NAME in a home directory owned by root, owned by the user and with the mode of
# the checked staged directory SOURCE. The user can't replace anything in a
# root owned directory, so the path based chown and chmod are safe.
# conf, web and mail must stay owned by root, they are never created here.
# Usage: restic_create_top_dir SOURCE NAME
restic_create_top_dir() {
	local src="$1" dest="$HOMEDIR/$user/$2"

	case "$2" in
		conf | web | mail)
			echo "Error: $dest doesn't exist, not restored"
			return "$E_NOTEXIST"
			;;
	esac
	mkdir -m 700 -- "$dest" \
		&& chown "$(id -u "$user"):$(id -g "$user")" -- "$dest" \
		&& chmod "$(stat -c '%a' -- "$src")" -- "$dest" \
		|| return "$E_NOTEXIST"
}

# Helper of restic_restore_user_path: put the checked staged entry SOURCE in
# place as $HOMEDIR/$user/NAME, for a home directory owned by root. The user
# can't create, rename or replace anything in a root owned directory, so root
# can safely work on that one path. An existing entry is only replaced when it
# belongs to the user. The content of a directory is unpacked with the
# privileges of the user.
# Usage: restic_restore_top_entry SOURCE NAME [TAR_OPTIONS...]
restic_restore_top_entry() {
	local src="$1" dest="$HOMEDIR/$user/$2" uid gid
	shift 2
	uid=$(id -u "$user") && gid=$(id -g "$user") || return "$E_NOTEXIST"

	if { [ -e "$dest" ] || [ -L "$dest" ]; } \
		&& [ "$(stat -c '%u' -- "$dest")" != "$uid" ]; then
		echo "Error: $dest isn't owned by $user, not restored"
		return "$E_FORBIDEN"
	fi

	if [ -d "$src" ] && [ ! -L "$src" ]; then
		if [ -L "$dest" ] || { [ -e "$dest" ] && [ ! -d "$dest" ]; }; then
			echo "Error: $dest is not a directory, not restored"
			return "$E_FORBIDEN"
		fi
		if [ ! -e "$dest" ]; then
			restic_create_top_dir "$src" "${dest##*/}" || return $?
		fi
		restic_unpack_as_user "$src" "$dest" "$@"
	elif [ -L "$src" ] || [ -f "$src" ]; then
		if [ -d "$dest" ] && [ ! -L "$dest" ]; then
			echo "Error: $dest is a directory, not restored"
			return "$E_FORBIDEN"
		fi
		rm -f -- "$dest" \
			&& cp -P --preserve=mode,timestamps -- "$src" "$dest" \
			&& chown -h "$uid:$gid" -- "$dest" \
			|| return "$E_NOTEXIST"
		if [ -f "$dest" ] && [ ! -L "$dest" ]; then
			chmod ug-s -- "$dest"
		fi
	else
		echo "Error: $src is not a file, directory or symlink, not restored"
		return "$E_FORBIDEN"
	fi
}

# Check a tree that restic restored into the root only staging directory
# STAGING before root reads from it. ~/backup is part of the user's home, the
# user can plant a symlink there (e.g. backup/pam/passwd -> /etc/passwd) or a
# FIFO, and root would follow or block on it when it copies or parses the staged
# files. Hestia only puts plain files and directories in ~/backup, so the
# restore is rejected if there is anything else. Nothing in the staging
# directory can change after the check.
# Usage: restic_check_staged_tree STAGING RELATIVE_PATH
restic_check_staged_tree() {
	local path="$1" part found
	local -a parts
	IFS='/' read -r -a parts <<< "$2"
	for part in "${parts[@]}"; do
		path="$path/$part"
		if [ -L "$path" ]; then
			echo "Error: /$2 contains a symlink in the snapshot, not restored"
			return "$E_FORBIDEN"
		fi
	done
	# Not in the snapshot, nothing to check
	if [ ! -e "$path" ]; then
		return 0
	fi
	# v-add-letsencrypt-domain creates this link in the configuration of mail
	# domains. A restore doesn't need it, so drop it instead of refusing the backup
	find "$path" -type l -name 'nginx.ssl.conf_letsencrypt' -delete || return "$E_FORBIDEN"
	found=$(find "$path" ! -type f ! -type d -print -quit) || return "$E_FORBIDEN"
	if [ -n "$found" ]; then
		echo "Error: ${found#"$1"} is not a regular file or directory in the snapshot, not restored"
		return "$E_FORBIDEN"
	fi
}

# Validate a list of names read from backup.conf of a backup. The backup is
# made from the user's home directory and can be tampered with by the user,
# while root uses the names as path components. Exits on the first invalid or
# empty name.
# Usage: is_backup_list_valid domain|database NAME...
is_backup_list_valid() {
	local list_type="$1" name
	shift
	for name in "$@"; do
		if [ -z "$name" ] || [ "$name" = '.' ] || [ "$name" = '..' ]; then
			check_result "$E_INVALID" "invalid $list_type format in backup :: $name"
		fi
		case "$list_type" in
			domain) is_domain_format_valid "$name" ;;
			database) is_database_format_valid "$name" 'database' ;;
			*) check_result "$E_INVALID" "is_backup_list_valid: unknown type $list_type" ;;
		esac
	done
}

# Get object value
get_object_value() {
	object=$(grep -F "$2='$3'" $USER_DATA/$1.conf)
	parse_object_kv_list "$object"
	local varname="${4#\$}"
	value="${!varname}"
	echo "$value"
}

get_object_values() {
	parse_object_kv_list $(grep -F "$2='$3'" $USER_DATA/$1.conf)
}

# Update object value
update_object_value() {
	local conf="$USER_DATA/$1.conf"
	local row lnr object varname old new old_target new_target
	row=$(grep -nF "$2='$3'" "$conf")
	lnr=${row%%:*}
	object=${row#*:}
	parse_object_kv_list "$object"
	varname="${4#\$}"
	old="${!varname}"
	old="${old//[$'\n\r']/}"
	new="${5//[$'\n\r']/}"
	old_target=${old//\'/\'\\\'\'}
	new_target=${new//\'/\'\\\'\'}
	old=$(printf '%s' "$old_target" | sed -e 's/[][\\/^$.*]/\\&/g')
	new=$(printf '%s' "$new_target" | sed -e 's/\\/\\\\/g' -e 's/[&/]/\\&/g')
	sed -i "$lnr s/${4//$/}='${old}'/${4//$/}='${new}'/g" "$conf"
}

# Add object key
add_object_key() {
	row=$(grep -nF "$2='$3'" "$USER_DATA/$1.conf")
	lnr=$(echo "$row" | cut -f 1 -d ':')
	object=$(echo "$row" | sed "s/^$lnr://")

	# If lnr or $5 is empty, do not run sed
	if [[ -z "$lnr" || -z "$5" ]]; then
		return 1
	fi

	if [[ -z "$(echo "$object" | grep "$4=")" ]]; then
		local varname="${4#\$}"
		old="${!varname}"
		sed -i "$lnr s/$5='/$4='' $5='/" "$USER_DATA/$1.conf"
	fi
}

# Search objects. $3 is a pattern: callers pass "*" to match every value
search_objects() {
	OLD_IFS="$IFS"
	IFS=$'\n'
	if [ -f $USER_DATA/$1.conf ]; then
		for line in $(grep $2=\'$3\' $USER_DATA/$1.conf); do
			parse_object_kv_list "$line"
			echo "${!4}"
		done
	fi
	IFS="$OLD_IFS"
}

# Get user value
get_user_value() {
	grep "^${1//$/}=" $USER_DATA/user.conf | head -1 | awk -F "'" '{print $2}'
}

# Update user value in user.conf
update_user_value() {
	key="${2//$/}"
	lnr=$(grep -m 1 -n "^$key='" $HESTIA/data/users/$1/user.conf | cut -f 1 -d ':')
	if [ -n "$lnr" ]; then
		# A single "change line" pass, not delete-then-insert-at-the-same-
		# line-number: if the key were the last line, deleting it first
		# would shift the line count so the follow-up insert's address no
		# longer existed, silently dropping the value instead of updating it.
		sed -i "$lnr c\\$key='${3}'" $HESTIA/data/users/$1/user.conf
	else
		# The key doesn't exist yet (e.g. a field introduced after this
		# user was created) - append it instead of silently doing nothing,
		# so callers can rely on the value actually being set.
		echo "$key='${3}'" >> $HESTIA/data/users/$1/user.conf
	fi
}

# Increase user counter
increase_user_value() {
	key="${2//$/}"
	factor="${3-1}"
	conf="$HESTIA/data/users/$1/user.conf"
	old=$(grep "$key=" $conf | cut -f 2 -d \')
	if [ -z "$old" ]; then
		old=0
	fi
	new=$((old + factor))
	sed -i "s/$key='$old'/$key='$new'/g" $conf
}

# Decrease user counter
decrease_user_value() {
	key="${2//$/}"
	factor="${3-1}"
	conf="$HESTIA/data/users/$1/user.conf"
	old=$(grep "$key=" $conf | cut -f 2 -d \')
	if [ -z "$old" ]; then
		old=0
	fi
	if [ "$old" -le 1 ]; then
		new=0
	else
		new=$((old - factor))
	fi
	if [ "$new" -lt 0 ]; then
		new=0
	fi
	sed -i "s/$key='$old'/$key='$new'/g" $conf
}

# Notify user
send_notice() {
	topic=$1
	notice=$2

	if [ "$notify" = 'yes' ]; then
		touch $USER_DATA/notifications.conf
		chmod 660 $USER_DATA/notifications.conf

		time_n_date=$(date +'%T %F')
		time=$(echo "$time_n_date" | cut -f 1 -d \ )
		date=$(echo "$time_n_date" | cut -f 2 -d \ )

		nid=$(grep "NID=" $USER_DATA/notifications.conf | cut -f 2 -d \')
		nid=$(echo "$nid" | sort -n | tail -n1)
		if [ -n "$nid" ]; then
			nid="$((nid + 1))"
		else
			nid=1
		fi

		str="NID='$nid' TOPIC='$topic' NOTICE='$notice' TYPE='$type'"
		str="$str ACK='no' TIME='$time' DATE='$date'"

		echo "$str" >> $USER_DATA/notifications.conf

		if [ -z "$(grep NOTIFICATIONS $USER_DATA/user.conf)" ]; then
			sed -i "s/^TIME/NOTIFICATIONS='yes'\nTIME/g" $USER_DATA/user.conf
		else
			update_user_value "$user" '$NOTIFICATIONS' "yes"
		fi
	fi
}

# Recalculate U_DISK value
recalc_user_disk_usage() {
	u_usage=0
	if [ -f "$USER_DATA/web.conf" ]; then
		usage=0
		dusage=$(grep 'U_DISK=' $USER_DATA/web.conf \
			| awk -F "U_DISK='" '{print $2}' | cut -f 1 -d \')
		for disk_usage in $dusage; do
			usage=$((usage + disk_usage))
		done
		d=$(grep "U_DISK_WEB='" $USER_DATA/user.conf | cut -f 2 -d \')
		sed -i "s/U_DISK_WEB='$d'/U_DISK_WEB='$usage'/g" $USER_DATA/user.conf
		u_usage=$((u_usage + usage))
	fi

	if [ -f "$USER_DATA/mail.conf" ]; then
		usage=0
		dusage=$(grep 'U_DISK=' $USER_DATA/mail.conf \
			| awk -F "U_DISK='" '{print $2}' | cut -f 1 -d \')
		for disk_usage in $dusage; do
			usage=$((usage + disk_usage))
		done
		d=$(grep "U_DISK_MAIL='" $USER_DATA/user.conf | cut -f 2 -d \')
		sed -i "s/U_DISK_MAIL='$d'/U_DISK_MAIL='$usage'/g" $USER_DATA/user.conf
		u_usage=$((u_usage + usage))
	fi

	if [ -f "$USER_DATA/db.conf" ]; then
		usage=0
		dusage=$(grep 'U_DISK=' $USER_DATA/db.conf \
			| awk -F "U_DISK='" '{print $2}' | cut -f 1 -d \')
		for disk_usage in $dusage; do
			usage=$((usage + disk_usage))
		done
		d=$(grep "U_DISK_DB='" $USER_DATA/user.conf | cut -f 2 -d \')
		sed -i "s/U_DISK_DB='$d'/U_DISK_DB='$usage'/g" $USER_DATA/user.conf
		u_usage=$((u_usage + usage))
	fi
	usage=$(grep -m 1 'U_DISK_DIRS=' $USER_DATA/user.conf | cut -f 2 -d "'")
	u_usage=$((u_usage + usage))
	old=$(grep "U_DISK='" $USER_DATA/user.conf | cut -f 2 -d \')
	sed -i "s/U_DISK='$old'/U_DISK='$u_usage'/g" $USER_DATA/user.conf
}

# Recalculate U_BANDWIDTH value
recalc_user_bandwidth_usage() {
	usage=0
	bandwidth_usage=$(grep 'U_BANDWIDTH=' $USER_DATA/web.conf \
		| awk -F "U_BANDWIDTH='" '{print $2}' | cut -f 1 -d \')
	for bandwidth in $bandwidth_usage; do
		usage=$((usage + bandwidth))
	done
	old=$(grep "U_BANDWIDTH='" $USER_DATA/user.conf | cut -f 2 -d \')
	sed -i "s/U_BANDWIDTH='$old'/U_BANDWIDTH='$usage'/g" $USER_DATA/user.conf
}

# Get next cron job id
get_next_cronjob() {
	if [ -z "$job" ]; then
		curr_str=$(grep "JOB=" $USER_DATA/cron.conf | cut -f 2 -d \' \
			| sort -n | tail -n1)
		job="$((curr_str + 1))"
	fi
}

# Sort cron jobs by id
sort_cron_jobs() {
	sort -n -k 2 -t \' $USER_DATA/cron.conf > $USER_DATA/cron.tmp
	mv -f $USER_DATA/cron.tmp $USER_DATA/cron.conf
}

# Sync cronjobs with system cron
sync_cron_jobs() {
	source_conf "$USER_DATA/user.conf"
	tmp_crontab=$(mktemp) || return 1

	# Strip CR/LF from CONTACT to prevent injecting extra cron entries
	contact="${CONTACT//[$'\r\n']/}"

	if [[ "$CRON_REPORTS" == 'yes' ]]; then
		{
			printf 'MAILTO=%s\n' "$contact"
			printf 'CONTENT_TYPE="text/plain; charset=utf-8"\n'
		} > "$tmp_crontab"
	else
		printf 'MAILTO=""\n' > "$tmp_crontab"
	fi

	while IFS= read -r line; do
		parse_object_kv_list "$line"
		if [[ "$SUSPENDED" == 'no' ]]; then
			echo "$MIN $HOUR $DAY $MONTH $WDAY $CMD" \
				| sed -e "s/%quote%/'/g" -e "s/%dots%/:/g" \
					>> "$tmp_crontab"
		fi
	done < "$USER_DATA/cron.conf"

	if ! crontab -u "$user" "$tmp_crontab"; then
		rm -f "$tmp_crontab"
		echo "Error: unable to install crontab for user $user" >&2
		return 1
	fi

	rm -f "$tmp_crontab"
	return 0
}

# Validates Local part email and mail alias
is_localpart_format_valid() {
	if [ ${#1} -eq 1 ]; then
		if ! [[ "$1" =~ ^[[:alnum:]]$ ]]; then
			check_result "$E_INVALID" "invalid $2 format :: $1"
		fi
	else
		if [ -n "$3" ]; then
			maxlenght=$(($3 - 2))
			# Allow leading and trailing special characters by adjusting the regex
			if ! [[ "$1" =~ ^[[:alnum:]_.-][[:alnum:]_.-]{0,$maxlenght}[[:alnum:]_.-]$ ]]; then
				check_result "$E_INVALID" "invalid $2 format :: $1"
			fi
		else
			# Allow leading and trailing special characters by adjusting the regex
			if ! [[ "$1" =~ ^[[:alnum:]_.-][[:alnum:]_.-]{0,28}[[:alnum:]_.-]$ ]]; then
				check_result "$E_INVALID" "invalid $2 format :: $1"
			fi
		fi
	fi
	if [ "$1" != "${1//[^[:ascii:]]/}" ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Backup name format validator: user.YYYY-MM-DD[_HH-MM-SS].tar
# Username part follows is_user_format_valid (dots allowed for existing users)
is_backup_format_valid() {
	local re='^[[:alnum:]]([-._[:alnum:]]{0,28}[[:alnum:]])?\.[0-9]{4}-[0-9]{2}-[0-9]{2}(_[0-9]{2}-[0-9]{2}-[0-9]{2})?\.tar$'
	if ! [[ "$1" =~ $re ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Username / ftp username format validator
is_user_format_valid() {
	if [ ${#1} -eq 1 ]; then
		if ! [[ "$1" =~ ^[[:alnum:]]$ ]]; then
			check_result "$E_INVALID" "invalid $2 format :: $1"
		fi
	else
		if [ -n "$3" ]; then
			maxlenght=$(($3 - 2))
			if ! [[ "$1" =~ ^[[:alnum:]][-._[:alnum:]]{0,$maxlenght}[[:alnum:]]$ ]]; then
				check_result "$E_INVALID" "invalid $2 format :: $1"
			fi
		else
			if ! [[ "$1" =~ ^[[:alnum:]][-._[:alnum:]]{0,28}[[:alnum:]]$ ]]; then
				check_result "$E_INVALID" "invalid $2 format :: $1"
			fi
		fi
	fi
	if [ "$1" != "${1//[^[:ascii:]]/}" ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# Only for new users
	if [[ "$FROM_V_ADD_USER" == "true" ]]; then
		if ! [[ "$1" =~ ^[a-zA-Z][-_[:alnum:]]{0,28}[[:alnum:]]$ ]]; then
			check_result "$E_INVALID" "invalid $2 format :: $1"
		fi
	fi
}

# Domain format validator
is_domain_format_valid() {
	object_name=${2-domain}
	exclude='[][!@#$^&*()+={},<>?_/\\"|'\''`;%[:space:]]'
	if [[ $1 =~ $exclude ]] \
		|| [[ $1 =~ ^[0-9]+$ ]] \
		|| [[ $1 =~ \.\. ]] \
		|| [[ $1 =~ ^- ]] \
		|| [[ $1 =~ -$ ]] \
		|| [[ $1 =~ ^\. ]] \
		|| [[ $1 =~ \.$ ]] \
		|| [[ $1 =~ \.- ]] \
		|| [[ $1 =~ -\. ]] \
		|| [[ "$1" = "www" ]]; then
		check_result "$E_INVALID" "invalid $object_name format :: $1"
	fi
	is_no_new_line_format "$1"
}

# Non-exiting variant of is_domain_format_valid, for domain names that come
# from a backup or snapshot and are used as a single path component below a
# verified directory. Returns 1 instead of calling check_result.
# Usage: is_domain_name_safe NAME
is_domain_name_safe() {
	local exclude='[][!@#$^&*()+={},<>?_/\\"|'\''`;%[:space:]]'
	[ -n "$1" ] \
		&& [[ ! "$1" =~ $exclude ]] \
		&& [[ ! "$1" =~ ^[0-9]+$ ]] \
		&& [[ ! "$1" =~ \.\. ]] \
		&& [[ ! "$1" =~ ^- ]] \
		&& [[ ! "$1" =~ -$ ]] \
		&& [[ ! "$1" =~ ^\. ]] \
		&& [[ ! "$1" =~ \.$ ]] \
		&& [[ ! "$1" =~ \.- ]] \
		&& [[ ! "$1" =~ -\. ]] \
		&& [[ "$1" != "www" ]]
}

# Alias forman validator
is_alias_format_valid() {
	for object in ${1//,/ }; do
		exclude='[][!@#$^&()+={},<>?_/\\"|'\''`;%[:space:]]'
		if [[ $object =~ $exclude ]] \
			|| [[ $object =~ \.\. ]] \
			|| [[ $object =~ ^- ]] \
			|| [[ $object =~ -$ ]] \
			|| [[ $object =~ ^\. ]] \
			|| [[ $object =~ \.$ ]] \
			|| [[ $object =~ \.- ]] \
			|| [[ $object =~ -\. ]]; then
			check_result "$E_INVALID" "invalid alias format :: $object"
		fi
		if [[ "$object" =~ [*] ]] && ! [[ "$object" =~ ^[*]\..* ]]; then
			check_result "$E_INVALID" "invalid alias format :: $object"
		fi
	done
}

# IP format validator
is_ip_format_valid() {
	object_name=${2-ip}
	valid=$($HESTIA_PHP -r '$ip=$argv[1]; echo (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4) ? 0 : 1);' "$1")
	if [ "$valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid $object_name :: $1"
	fi
}

# IPv6 format validator
is_ipv6_format_valid() {
	object_name=${2-ipv6}
	valid=$($HESTIA_PHP -r '$ip=$argv[1]; echo (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV6) ? 0 : 1);' "$1")
	if [ "$valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid $object_name :: $1"
	fi
}

is_ip46_format_valid() {
	valid=$($HESTIA_PHP -r '$ip=$argv[1]; echo (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4 | FILTER_FLAG_IPV6) ? 0 : 1);' "$1")
	if [ "$valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid IP format :: $1"
	fi
}

is_ipv4_cidr_format_valid() {
	object_name=${2-ip}
	valid=$($HESTIA_PHP -r '[$ip, $net] = [...explode("/", $argv[1]), "32"]; echo (preg_match("/^(\d{1,3}\.){3}\d{1,3}$/", $ip) && filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4) && is_numeric($net) && $net >= 0 && $net <= 32) ? 0 : 1;' "$1")
	if [ "$valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid $object_name :: $1"
	fi
}

is_ipv6_cidr_format_valid() {
	object_name=${2-ipv6}
	valid=$($HESTIA_PHP -r '$parts = explode("/", $argv[1]); [$ip, $net] = [...$parts, "128"]; echo (count($parts) <= 2 && filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV6) && preg_match("/^\d{1,3}\z/", $net) && $net <= 128) ? 0 : 1;' "$1")
	if [ "$valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid $object_name :: $1"
	fi
}

# ---------------------------------------------------------------------------
# hst_detect_ip_version() — pure-bash IP version detector
#
# Purpose:
#   Determines whether an address string is IPv4 or IPv6 without spawning a
#   PHP subprocess. Used by bin/ scripts that need to branch behavior based
#   on IP version (e.g. choosing iptables vs ip6tables, routing to the right
#   firewall chain, deciding whether to bracket an address in nginx configs).
#
# Input:  $1 — bare IP or CIDR notation (10.0.0.1, 10.0.0.1/24,
#               2001:db8::1, 2001:db8::1/64)
# Output: echoes "4" (IPv4), "6" (IPv6), or "" (invalid/unrecognized)
#
# Exit status bit-flags (for callers that need fine-grained error info):
#   bit 0 (1) — address part is not a valid IPv4 quad
#   bit 1 (2) — IPv4 prefix length out of range (>32)
#   bit 2 (4) — address part is not a valid IPv6 string
#   bit 3 (8) — IPv6 prefix length out of range (>128)
#
# Compatibility:
#   Works on bash 4.x (Debian 10+). Does NOT require Python, PHP, or ipcalc.
#   The existing PHP-based validators (is_ip_format_valid, is_ipv6_format_valid)
#   remain the authoritative format validators; this function is for branching
#   logic, not for validation that exits on failure.
#
# get_ip_format() is a short alias of hst_detect_ip_version used by the
# v-*-sys-ip scripts.
# ---------------------------------------------------------------------------
hst_detect_ip_version() {
	local input_addr="${1}"
	local status_bits=0
	local detected_version=""

	# Strip prefix/CIDR to get bare IP
	local ip_without_prefix="${input_addr%/*}"

	# ── IPv4 detection ─────────────────────────────────────────────────
	local ipv4_octet='([1-9]?[0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])'
	if [[ $ip_without_prefix =~ ^$ipv4_octet\.$ipv4_octet\.$ipv4_octet\.$ipv4_octet$ ]]; then
		detected_version="4"
	else
		status_bits=1 # BIT 0: not a valid IPv4 address
	fi

	# If a prefix/CIDR was supplied, validate it AND re-check IPv4 address validity
	if [ "$input_addr" != "$ip_without_prefix" ]; then
		local prefix_len="${input_addr#${ip_without_prefix}/}"
		detected_version="" # reset until both address and prefix validate
		# Re-validate the bare IPv4 address before accepting the CIDR form
		if [[ $ip_without_prefix =~ ^$ipv4_octet\.$ipv4_octet\.$ipv4_octet\.$ipv4_octet$ ]]; then
			if [[ "$prefix_len" =~ ^[0-9]+$ ]] && [ "$prefix_len" -le 32 ]; then
				detected_version="4"
			else
				status_bits=$((status_bits | 2)) # BIT 1: bad prefix length
			fi
		else
			status_bits=$((status_bits | 1)) # BIT 0: invalid IPv4 address
		fi
	fi

	# Return early if already identified as IPv4
	if [ -n "$detected_version" ]; then
		echo "$detected_version"
		return $status_bits
	fi

	# ── IPv6 detection ─────────────────────────────────────────────────
	local ipv6_addr="${input_addr%%/*}"
	local ipv6_prefix_len="${input_addr#*/}"
	[ "$ipv6_prefix_len" = "$input_addr" ] && ipv6_prefix_len=""

	# Build a single regex covering all valid IPv6 compressed/expanded forms
	local hex_grp='[0-9A-Fa-f]\{1,4\}'
	local ipv6_regex
	ipv6_regex="^${hex_grp}\(:${hex_grp}\)\{7\}$"
	ipv6_regex="${ipv6_regex}\|^\(${hex_grp}:\)\{1,1\}\(:${hex_grp}\)\{1,6\}$"
	ipv6_regex="${ipv6_regex}\|^\(${hex_grp}:\)\{1,2\}\(:${hex_grp}\)\{1,5\}$"
	ipv6_regex="${ipv6_regex}\|^\(${hex_grp}:\)\{1,3\}\(:${hex_grp}\)\{1,4\}$"
	ipv6_regex="${ipv6_regex}\|^\(${hex_grp}:\)\{1,4\}\(:${hex_grp}\)\{1,3\}$"
	ipv6_regex="${ipv6_regex}\|^\(${hex_grp}:\)\{1,5\}\(:${hex_grp}\)\{1,2\}$"
	ipv6_regex="${ipv6_regex}\|^\(${hex_grp}:\)\{1,6\}\(:${hex_grp}\)\{1,1\}$"
	ipv6_regex="${ipv6_regex}\|^\(\(${hex_grp}:\)\{1,7\}\|:\):$"
	ipv6_regex="${ipv6_regex}\|^:\(:${hex_grp}\)\{1,7\}$"

	if ! echo "$ipv6_addr" | grep --silent "$ipv6_regex"; then
		status_bits=$((status_bits | 4)) # BIT 2: not a valid IPv6 address
		echo ""
		return $status_bits
	fi

	# Validate prefix length is within IPv6 range (0-128)
	if [ -n "$ipv6_prefix_len" ]; then
		if ! [[ "$ipv6_prefix_len" =~ ^[0-9]+$ ]] \
			|| [ "$ipv6_prefix_len" -lt 0 ] || [ "$ipv6_prefix_len" -gt 128 ]; then
			status_bits=$((status_bits | 8)) # BIT 3: prefix out of range
			echo ""
			return $status_bits
		fi
	fi

	detected_version="6"
	echo "$detected_version"
	return 0
}

# Short alias
get_ip_format() { hst_detect_ip_version "$@"; }

is_netmask_format_valid() {
	object_name=${2-netmask}
	valid=$($HESTIA_PHP -r '$netmask=$argv[1]; echo (preg_match("/^(128|192|224|240|248|252|254|255)\.(0|128|192|224|240|248|252|254|255)\.(0|128|192|224|240|248|252|254|255)\.(0|128|192|224|240|248|252|254|255)/", $netmask) ? 0 : 1);' "$1")
	if [ "$valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid $object_name :: $1"
	fi
}

# Proxy extension format validator
is_extension_format_valid() {
	local ascii

	# Reject invalid UTF-8 sequences.
	if ! printf '%s' "$1" | iconv -f UTF-8 -t UTF-8 > /dev/null 2>&1; then
		check_result "$E_INVALID" "invalid proxy extension format :: $1"
	fi

	# Allow Unicode characters; validate the remaining ASCII characters.
	ascii=$(printf '%s' "$1" | LC_ALL=C tr -d '\200-\377')

	# Allow only letters, numbers, underscore, dot, hyphen and comma.
	if [[ ! "$ascii" =~ ^[A-Za-z0-9_.,-]*$ ]]; then
		check_result "$E_INVALID" "invalid proxy extension format :: $1"
	fi

	# No leading, trailing, or consecutive commas.
	if [[ "$1" == ,* || "$1" == *, || "$1" == *,,* ]]; then
		check_result "$E_INVALID" "invalid proxy extension format :: $1"
	fi

	# No leading, trailing, or consecutive dots.
	if [[ "$1" == .* || "$1" == *. || "$1" == *..* ]]; then
		check_result "$E_INVALID" "invalid proxy extension format :: $1"
	fi

	is_no_new_line_format "$1"
}

# Number format validator
is_number_format_valid() {
	object_name=${2-number}
	if ! [[ "$1" =~ ^[0-9]+$ ]]; then
		check_result "$E_INVALID" "invalid $object_name format :: $1"
	fi
}

# Autoreply format validator
is_autoreply_format_valid() {
	if [ 10240 -le ${#1} ]; then
		check_result "$E_INVALID" "invalid autoreply format :: $1"
	fi
}

# Boolean format validator
is_boolean_format_valid() {
	if [ "$1" != 'yes' ] && [ "$1" != 'no' ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Refresh IPset format validator
is_refresh_ipset_format_valid() {
	if [ "$1" != 'load' ] && [ "$1" != 'yes' ] && [ "$1" != 'no' ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Common format validator
is_common_format_valid() {
	exclude="[!|#|$|^|&|(|)|+|=|{|}|:|<|>|?|/|\|\"|'|;|%|\`| ]"
	if [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [ 400 -le ${#1} ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ "$1" =~ @ ]] && [ ${#1} -gt 1 ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ $1 =~ \* ]]; then
		if [[ "$(echo $1 | grep -o '\*\.' | wc -l)" -eq 0 ]] && [[ $1 != '*' ]]; then
			check_result "$E_INVALID" "invalid $2 format :: $1"
		fi
	fi
	if [[ $(echo -n "$1" | tail -c 1) =~ [^a-zA-Z0-9_*@.] ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ $(echo -n "$1" | grep -c '\.\.') -gt 0 ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ $(echo -n "$1" | head -c 1) =~ [^a-zA-Z0-9_*@] ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ $(echo -n "$1" | grep -c '\-\-') -gt 0 ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ $(echo -n "$1" | grep -c '\_\_') -gt 0 ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	is_no_new_line_format "$1"
}

# Common format validator for fields that need spaces
is_common_format_spaces_valid() {
	# Block injection chars but allow spaces
	exclude="[!|#|$|^|&|(|)|+|=|{|}|:|<|>|?|/|\|\"|'|;|%|\`]"

	# Block tabs, newlines, carriage returns
	if [[ "$1" == *$'\t'* || "$1" == *$'\n'* || "$1" == *$'\r'* || "$1" == *$'\v'* || "$1" == *$'\f'* ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No leading/trailing spaces
	if [[ "$1" == " "* || "$1" == *" " ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No multiple consecutive spaces
	if [[ "$1" =~ "  " ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# Check excluded chars
	if [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# Max length
	if [ 400 -le ${#1} ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No @ (except single char)
	if [[ "$1" =~ @ ]] && [ ${#1} -gt 1 ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No wildcards
	if [[ "$1" =~ \* ]]; then
		if [[ "$(echo "$1" | grep -o '\*\.' | wc -l)" -eq 0 ]] && [[ "$1" != '*' ]]; then
			check_result "$E_INVALID" "invalid $2 format :: $1"
		fi
	fi

	# Must end with alphanumeric
	if [[ $(echo -n "$1" | tail -c 1) =~ [^a-zA-Z0-9] ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No consecutive dots
	if [[ $(echo -n "$1" | grep -c '\.\.') -gt 0 ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# Must start with alphanumeric
	if [[ $(echo -n "$1" | head -c 1) =~ [^a-zA-Z0-9] ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No consecutive dashes
	if [[ $(echo -n "$1" | grep -c '\-\-') -gt 0 ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	# No consecutive underscores
	if [[ $(echo -n "$1" | grep -c '\_\_') -gt 0 ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi

	is_no_new_line_format "$1"
}

is_no_new_line_format() {
	test=$(echo "$1" | head -n1)
	if [[ "$test" != "$1" ]]; then
		check_result "$E_INVALID" "invalid value :: $1"
	fi
}

is_string_format_valid() {
	exclude="[!|#|$|^|&|(|)|+|=|{|}|:|<|>|?|/|\|\"|'|;|%|\`]"
	if [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	is_no_new_line_format "$1"
}
is_cron_command_valid_format() {
	if [[ "$1" == *'`'* ]] || [[ "$1" != "${1//$'\n'/}" ]]; then
		check_result "$E_INVALID" "Invalid cron command format"
	fi
}
# Database format validator
is_database_format_valid() {
	exclude="[!|@|#|$|^|&|*|(|)|+|=|{|}|:|,|<|>|?|/|\|\"|'|;|%|\`| ]"
	if [[ "$1" =~ $exclude ]] || [ 64 -le ${#1} ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	is_no_new_line_format "$1"
}

# Date format validator
is_date_format_valid() {
	if ! [[ "$1" =~ ^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$ ]]; then
		check_result "$E_INVALID" "invalid date format :: $1"
	fi
}

# Database user validator
is_dbuser_format_valid() {
	exclude="[!|@|#|$|^|&|*|(|)|+|=|{|}|:|,|<|>|?|/|\|\"|'|;|%|\`| ]"
	if [ 33 -le ${#1} ]; then
		check_result "$E_INVALID" "mysql username can be up to 32 characters long"
	fi
	if [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	is_no_new_line_format "$1"
}

# DNS record type validator
is_dns_type_format_valid() {
	is_valid=$(
		$HESTIA_PHP -- "$1" << 'EOPHP'
	<?php
	$type = $argv[1];
	$known_types = array("A","AAAA","NS","CNAME","MX","TXT","SRV","DNSKEY",
	"KEY","IPSECKEY","PTR","SPF","TLSA","CAA","DS");
	echo in_array($type, $known_types, true) ? "0" : "1";
EOPHP
	)
	if [ "$is_valid" -ne 0 ]; then
		check_result "$E_INVALID" "invalid dns record type format :: $1"
	fi
}

# DNS record validator
is_dns_record_format_valid() {
	is_no_new_line_format "$1"

	json_from_php=$(
		$HESTIA_PHP "$HESTIA/func/internal/dns_record_validator.php" "$1" "$rtype" "$priority"
	)
	check_result $? "dns record validation failed :: $1" "$E_INVALID"

	is_valid=$(jq -er '.valid' <<< "$json_from_php")
	if [ $? -ne 0 ]; then
		check_result "$E_INVALID" "dns record validation failed :: $1"
	fi
	if [ "$is_valid" != 'true' ]; then
		error_message=$(jq -r '.error_message // "invalid dns record format"' <<< "$json_from_php")
		check_result "$E_INVALID" "$error_message :: $1"
	fi
	cleaned_record=$(jq -r '.cleaned_record // empty' <<< "$json_from_php")
	if [ -n "$cleaned_record" ]; then
		dvalue="$cleaned_record"
	fi
	updated_priority=$(jq -r '.new_priority // empty' <<< "$json_from_php")
	if [ -n "$updated_priority" ]; then
		priority="$updated_priority"
	fi
}

# Email format validator
is_email_format_valid() {
	if [[ ! "$1" =~ ^[A-Za-z0-9._%+-]+@[[:alnum:].-]+\.[A-Za-z]{2,63}$ ]]; then
		if [[ ! "$1" =~ ^[A-Za-z0-9._%+-]+@[[:alnum:].-]+\.(xn--)[[:alnum:]]{2,63}$ ]]; then
			check_result "$E_INVALID" "invalid email format :: $1"
		fi
	fi
}

# Firewall action validator
is_fw_action_format_valid() {
	if [ "$1" != "ACCEPT" ] && [ "$1" != 'DROP' ]; then
		check_result "$E_INVALID" "invalid action format :: $1"
	fi
}

# Firewall protocol validator
is_fw_protocol_format_valid() {
	if [ "$1" != "ICMP" ] && [ "$1" != 'UDP' ] && [ "$1" != 'TCP' ]; then
		check_result "$E_INVALID" "invalid protocol format :: $1"
	fi
}

# Firewall port validator
is_fw_port_format_valid() {
	if [ "${#1}" -eq 1 ]; then
		if ! [[ "$1" =~ [0-9] ]]; then
			check_result "$E_INVALID" "invalid port format :: $1"
		fi
	else
		if ! [[ "$1" =~ ^[0-9][-|,|:|0-9]{0,76}[0-9]$ ]]; then
			check_result "$E_INVALID" "invalid port format and/or more than 78 chars used :: $1"
		fi
	fi
}

# DNS record id validator
is_id_format_valid() {
	if ! echo "$1" | grep -qE '^[1-9][0-9]{0,}$'; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Integer validator
is_int_format_valid() {
	if ! [[ "$1" =~ ^[0-9]+$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Interface validator
is_interface_format_valid() {
	nic_names="$(ip -d -j link show | jq -r '.[] | if .link_type == "loopback" then empty else .ifname, if .altnames then .altnames[] else empty end end')"
	if [ -z "$(echo "$nic_names" | grep -x "$1")" ]; then
		check_result "$E_INVALID" "invalid interface format :: $1"
	fi
}

# IP status validator
is_ip_status_format_valid() {
	if [ -z "$(echo shared,dedicated | grep -w "$1")" ]; then
		check_result "$E_INVALID" "invalid status format :: $1"
	fi
}

# Comment validator
is_comment_format_valid() {
	# A space, but no line break: the comment is written into a configuration file
	local comment_regex='^[[:alnum:]][[:alnum:] ._-]{0,64}[[:alnum:]]$'
	if ! [[ "$1" =~ $comment_regex ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# User notification topic validator - plain text, single line only.
# Rendered client-side with Alpine's x-text, but line breaks would still
# corrupt the flat-file notifications.conf format, so they're rejected here.
is_notification_topic_valid() {
	local str="$1"

	if [[ "$str" == *$'\n'* ]] || [[ "$str" == *$'\r'* ]]; then
		check_result "$E_INVALID" "invalid topic format :: line breaks are not allowed"
	fi
	if [ ${#str} -gt 255 ]; then
		check_result "$E_INVALID" "invalid topic format :: too long"
	fi
}

# User notification body validator. NOTICE is rendered client-side with
# Alpine's x-html (raw HTML), and its actual sanitization is done by
# func/internal/sanitize_html.php (Symfony HtmlSanitizer allow-list) before
# it's stored. This just guards the flat-file notifications.conf format,
# which breaks if a value spans multiple lines or is unreasonably large.
is_notification_notice_valid() {
	local str="$1"

	if [[ "$str" == *$'\n'* ]] || [[ "$str" == *$'\r'* ]]; then
		check_result "$E_INVALID" "invalid notice format :: line breaks are not allowed"
	fi
	if [ ${#str} -gt 4000 ]; then
		check_result "$E_INVALID" "invalid notice format :: too long"
	fi
}

# Cron validator
is_cron_format_valid() {
	limit=59
	check_format=''
	if [ "$2" = 'hour' ]; then
		limit=23
	fi

	if [ "$2" = 'day' ]; then
		limit=31
	fi
	if [ "$2" = 'month' ]; then
		limit=12
	fi
	if [ "$2" = 'wday' ]; then
		limit=7
	fi
	if [ "$1" = '*' ]; then
		check_format='ok'
	fi
	if [[ ! "$1" =~ ^[0-9*/,-]+$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
	if [[ "$1" =~ ^[\*]+[/]+[0-9] ]]; then
		if [ "$(echo $1 | cut -f 2 -d /)" -lt $limit ]; then
			check_format='ok'
		fi
	fi
	if [[ "$1" =~ ^[0-9][-|,|0-9]{0,70}[\/][0-9]$ ]]; then
		check_format='ok'
		crn_values=${1//,/ }
		crn_values=${crn_values//-/ }
		crn_values=${crn_values//\// }
		for crn_vl in $crn_values; do
			if [ "$crn_vl" -gt $limit ]; then
				check_format='invalid'
			fi
		done
	fi
	crn_values=$(echo $1 | tr "," " " | tr "-" " ")
	for crn_vl in $crn_values; do
		if [[ "$crn_vl" =~ ^[0-9]+$ ]] && [ "$crn_vl" -le $limit ]; then
			check_format='ok'
		fi
	done
	if [ "$check_format" != 'ok' ]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Validate CPU Quota:
is_valid_cpu_quota() {
	local cpu_quota="$1"
	if [[ ! "$cpu_quota" =~ ^[1-9][0-9]*%$ ]]; then
		check_result "$E_INVALID" "Invalid CPU Quota format: $cpu_quota"
	fi
}

# Validate CPU Quota Period:
is_valid_cpu_quota_period() {
	if [[ ! "$1" =~ ^[0-9]+(ms|s)$ ]]; then
		check_result "$E_INVALID" "Invalid CPU Quota Period format :: $1"
	fi
}

# Validate Memory Size:
is_valid_memory_size() {
	if [[ ! "$1" =~ ^[0-9]+[KMGTK]?$ ]]; then
		check_result "$E_INVALID" "Invalid Memory Size format :: $1"
	fi
}

# Validate Swap Size:
is_valid_swap_size() {
	if [[ ! "$1" =~ ^[0-9]+[KMGTK]?$ ]]; then
		check_result "$E_INVALID" "Invalid Swap Size format :: $1"
	fi
}

is_object_name_format_valid() {
	if ! [[ "$1" =~ ^[-|\ |\.|_[:alnum:]]{0,50}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}
# Name validator
is_name_format_valid() {
	exclude="['|\"|<|>]"
	if [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "Invalid $2 contains qoutes (\" or ') :: $1"
	fi
	is_no_new_line_format "$1"
}

# Object validator
is_object_format_valid() {
	if ! [[ "$1" =~ ^[[:alnum:]][-|\.|_[:alnum:]]{0,64}[[:alnum:]]$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Role validator
is_role_valid() {
	if ! [[ "$1" =~ ^admin$|^user$|^dns-cluster$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Password validator
is_password_format_valid() {
	if [ "${#1}" -lt '6' ]; then
		check_result "$E_INVALID" "invalid password format :: $1"
	fi
}
# Missing function -
# Before: validate_format_shell
# After: is_format_valid_shell
is_format_valid_shell() {
	if [ -z "$(grep -w $1 /etc/shells)" ]; then
		echo "Error: shell $1 is not valid"
		log_event "$E_INVALID" "$EVENT"
		exit $E_INVALID
	fi
}

# Service name validator
is_service_format_valid() {
	if ! [[ "$1" =~ ^[[:alnum:]][-|\.|_[:alnum:]]{0,64}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

is_hash_format_valid() {
	if ! [[ "$1" =~ ^[[:alnum:]|\:|\=|_|-]{1,80}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Certificates Key Algorithm validator
is_key_algo_format_valid() {
	if ! [[ "$1" =~ ^(rsa|ecdsa-256|ecdsa-384)$ ]]; then
		check_result "$E_INVALID" "invalid key_algo format :: $1"
	fi
}

# DKIM selector format validator
is_dkim_selector_format_valid() {
	object_name=${2-dkim selector}
	#selector=${1,,}
	selector=${1}

	if [[ -z "$selector" ]] \
		|| [[ ${#selector} -gt 63 ]] \
		|| [[ ! "$selector" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
		check_result "$E_INVALID" "invalid $object_name format :: $1"
	fi

	is_no_new_line_format "$selector"
}

# Strict directory path validation.
# Accepts only a path with an optional leading "/" made of non-empty
# segments separated by "/". Any UTF-8 character is allowed except
# whitespace, control characters and shell/sed metacharacters.
#
# NOTE: this validator is intentionally more restrictive than Linux itself.
#
# Usage: is_dir_path_format_valid VALUE [NAME]
is_dir_path_format_valid() {
	local value="$1" name="${2:-dir_path}"
	local err="invalid $name format :: $value"

	# 1. Strict: reject control characters (\n, \r, \t, ...) and whitespace
	if [[ "$value" =~ [[:cntrl:][:space:]] ]]; then
		check_result "$E_INVALID" "$err"
	fi

	# 2. Strict: reject shell/sed metacharacters and the ":" separator
	#    (valid on Linux, but restricted for security reasons)
	case "$value" in
		*[\\:\;\#\%\&\$\`\"\'\<\>\|\*\?\!\(\)\{\}\[\]\~\^\=]*)
			check_result "$E_INVALID" "$err"
			;;
	esac

	# 3. Strict structure: optional leading "/", non-empty segments,
	#    optional trailing "/" (no empty segments such as "a//b")
	local re='^/?([^/]+(/[^/]+)*/?)?$'
	if [[ ! "$value" =~ $re ]]; then
		check_result "$E_INVALID" "$err"
	fi

	# 4. Strict: reject "." and ".." segments to prevent path traversal
	case "/$value/" in
		*/../* | */./*) check_result "$E_INVALID" "$err" ;;
	esac

	# 5. Strict: input must be valid UTF-8 (rejects stray or overlong bytes)
	if ! printf '%s' "$value" | LC_ALL=C.UTF-8 iconv -f UTF-8 -t UTF-8 > /dev/null 2>&1; then
		check_result "$E_INVALID" "$err"
	fi
}

# Generate ten single-use 2FA backup codes, comma separated as stored in user.conf
generate_twofa_backup_codes() {
	local code codes=()
	while [ "${#codes[@]}" -lt 10 ]; do
		code=$(generate_password 'A-Z0-9' 10)
		if [ "${#code}" -eq 10 ]; then
			codes+=("$code")
		fi
	done
	local IFS=,
	echo "${codes[*]}"
}

# Base32 TOTP secret (RFC 4648 alphabet, no padding)
is_twofa_secret_format_valid() {
	if ! [[ "$1" =~ ^[A-Z2-7]{16,64}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# 6-digit TOTP token
is_twofa_token_format_valid() {
	if ! [[ "$1" =~ ^[0-9]{6}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# 10-character 2FA backup code
is_backup_code_format_valid() {
	if ! [[ "$1" =~ ^[A-Z0-9]{10}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $1"
	fi
}

# Format validation controller
is_format_valid() {
	for arg_name in $*; do
		arg="${!arg_name}"
		if [ -n "$arg" ]; then
			case $arg_name in
				access_key_id) is_access_key_id_format_valid "$arg" "$arg_name" ;;
				account) is_localpart_format_valid "$arg" "$arg_name" '64' ;;
				action) is_fw_action_format_valid "$arg" ;;
				active) is_boolean_format_valid "$arg" 'active' ;;
				aliases) is_alias_format_valid "$arg" ;;
				alias) is_alias_format_valid "$arg" ;;
				antispam) is_boolean_format_valid "$arg" 'antispam' ;;
				antivirus) is_boolean_format_valid "$arg" 'antivirus' ;;
				autoreply) is_autoreply_format_valid "$arg" ;;
				backup) is_backup_format_valid "$arg" 'backup' ;;
				backup_code) is_backup_code_format_valid "$arg" "$arg_name" ;;
				charset) is_object_format_valid "$arg" "$arg_name" ;;
				charsets) is_common_format_valid "$arg" 'charsets' ;;
				chain) is_object_format_valid "$arg" 'chain' ;;
				comment) is_comment_format_valid "$arg" 'comment' ;;
				cron_command) is_cron_command_valid_format "$arg" ;;
				database) is_database_format_valid "$arg" 'database' ;;
				device_name) is_comment_format_valid "$arg" "$arg_name" ;;
				day) is_cron_format_valid "$arg" $arg_name ;;
				dbpass) is_password_format_valid "$arg" ;;
				dbuser) is_dbuser_format_valid "$arg" 'dbuser' ;;
				dkim) is_boolean_format_valid "$arg" 'dkim' ;;
				dkim_selector) is_dkim_selector_format_valid "$arg" ;;
				dkim_size) is_int_format_valid "$arg" ;;
				domain) is_domain_format_valid "$arg" ;;
				dom_alias) is_alias_format_valid "$arg" ;;
				dvalue) is_dns_record_format_valid "$arg" ;;
				email) is_email_format_valid "$arg" ;;
				email_forward) is_email_format_valid "$arg" ;;
				exp) is_date_format_valid "$arg" ;;
				extensions) is_extension_format_valid "$arg" ;;
				format) is_type_valid 'plain json shell csv' "$arg" ;;
				ftp_password) is_password_format_valid "$arg" ;;
				ftp_path) is_dir_path_format_valid "$arg" "$arg_name" ;;
				ftp_user) is_user_format_valid "$arg" "$arg_name" ;;
				hash) is_hash_format_valid "$arg" "$arg_name" ;;
				host) is_object_format_valid "$arg" "$arg_name" ;;
				hour) is_cron_format_valid "$arg" $arg_name ;;
				id) is_id_format_valid "$arg" 'id' ;;
				iface) is_interface_format_valid "$arg" ;;
				ip) is_ip_format_valid "$arg" ;;
				ipv6) is_ipv6_format_valid "$arg" ;;
				ip46) is_ip46_format_valid "$arg" ;;
				ipv4_cidr) is_ipv4_cidr_format_valid "$arg" ;;
				ipv6_cidr) is_ipv6_cidr_format_valid "$arg" ;;
				ip_name) is_domain_format_valid "$arg" 'IP name' ;;
				ip_status) is_ip_status_format_valid "$arg" ;;
				job) is_int_format_valid "$arg" 'job' ;;
				key) is_common_format_valid "$arg" "$arg_name" ;;
				key_algo) is_key_algo_format_valid "$arg" ;;
				malias) is_localpart_format_valid "$arg" "$arg_name" '64' ;;
				max_db) is_int_format_valid "$arg" 'max db' ;;
				min) is_cron_format_valid "$arg" $arg_name ;;
				month) is_cron_format_valid "$arg" $arg_name ;;
				name) is_name_format_valid "$arg" "name" ;;
				nat_ip) is_ip_format_valid "$arg" ;;
				netmask) is_netmask_format_valid "$arg" 'netmask' ;;
				newid) is_int_format_valid "$arg" 'id' ;;
				notice) is_notification_notice_valid "$arg" ;;
				ns1) is_domain_format_valid "$arg" 'ns1' ;;
				ns2) is_domain_format_valid "$arg" 'ns2' ;;
				ns3) is_domain_format_valid "$arg" 'ns3' ;;
				ns4) is_domain_format_valid "$arg" 'ns4' ;;
				ns5) is_domain_format_valid "$arg" 'ns5' ;;
				ns6) is_domain_format_valid "$arg" 'ns6' ;;
				ns7) is_domain_format_valid "$arg" 'ns7' ;;
				ns8) is_domain_format_valid "$arg" 'ns8' ;;
				object) is_object_name_format_valid "$arg" 'object' ;;
				package) is_object_format_valid "$arg" "$arg_name" ;;
				password) is_password_format_valid "$arg" ;;
				priority) is_int_format_valid $arg ;;
				port) is_int_format_valid "$arg" 'port' ;;
				port_ext) is_fw_port_format_valid "$arg" ;;
				protocol) is_fw_protocol_format_valid "$arg" ;;
				proxy_ext) is_extension_format_valid "$arg" ;;
				quota) is_int_format_valid "$arg" 'quota' ;;
				rate) is_int_format_valid "$arg" 'rate' ;;
				record) is_common_format_valid "$arg" 'record' ;;
				reject) is_boolean_format_valid "$arg" 'reject' ;;
				restart) is_restart_format_valid "$arg" 'restart' ;;
				role) is_role_valid "$arg" 'role' ;;
				rtype) is_dns_type_format_valid "$arg" ;;
				rule) is_int_format_valid "$arg" "rule id" ;;
				service) is_service_format_valid "$arg" "$arg_name" ;;
				secret_access_key) is_secret_access_key_format_valid "$arg" "$arg_name" ;;
				snapshot) is_object_format_valid "$arg" 'snapshot' ;;
				soa) is_domain_format_valid "$arg" 'SOA' ;;
				#missing command: is_format_valid_shell
				shell) is_format_valid_shell "$arg" ;;
				ssl_dir) is_folder_exists "$arg" "$arg_name" ;;
				stats_pass) is_password_format_valid "$arg" ;;
				stats_user) is_user_format_valid "$arg" "$arg_name" ;;
				template) is_object_format_valid "$arg" "$arg_name" ;;
				theme) is_common_format_valid "$arg" "$arg_name" ;;
				topic) is_notification_topic_valid "$arg" ;;
				ttl) is_int_format_valid "$arg" 'ttl' ;;
				twofa_secret) is_twofa_secret_format_valid "$arg" "$arg_name" ;;
				twofa_token) is_twofa_token_format_valid "$arg" "$arg_name" ;;
				user) is_user_format_valid "$arg" $arg_name ;;
				wday) is_cron_format_valid "$arg" $arg_name ;;
				value) is_common_format_valid "$arg" $arg_name ;;
			esac
		fi
	done
}

is_folder_exists() {
	if [ ! -d "$1" ]; then
		check_result "$E_NOTEXIST" "folder $1 does not exist"
	fi
}

is_command_valid_format() {
	if [[ ! "$1" =~ ^v-[[:alnum:]][-|\.|_[:alnum:]]{0,64}[[:alnum:]]$ ]]; then
		check_result "$E_INVALID" "Invalid command format"
	fi
	if [[ -n $(echo "$1" | grep -e '\-\-') ]]; then
		check_result "$E_INVALID" "Invalid command format"
	fi
}
# Check access_key_id name
# Don't work with legacy key format
is_access_key_id_format_valid() {
	local hash="$1"

	# ACCESS_KEY_ID format validation
	if ! [[ "$hash" =~ ^[[:alnum:]]{20}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format :: $hash"
	fi
}

# SECRET_ACCESS_KEY format validation
is_secret_access_key_format_valid() {
	local hash="$1"

	if ! [[ "$hash" =~ ^[[:alnum:]|_|\.|\+|/|\^|~|=|%|\-]{40}$ ]]; then
		check_result "$E_INVALID" "invalid $2 format"
	fi
}

# Checks if the secret belongs to the access key
check_access_key_secret() {
	local access_key_id="$(basename "$1")"
	local secret_access_key=$2
	local -n key_user=$3

	if [[ -z "$access_key_id" || ! -f "$HESTIA/data/access-keys/${access_key_id}" ]]; then
		check_result "$E_PASSWORD" "Access key $access_key_id doesn't exist"
	fi

	if [[ -z "$secret_access_key" ]]; then
		check_result "$E_PASSWORD" "Secret key not provided for key $access_key_id"
	elif ! [[ "$secret_access_key" =~ ^[[:alnum:]|_|\.|\+|/|\^|~|=|%|\-]{40}$ ]]; then
		check_result "$E_PASSWORD" "Invalid secret key for key $access_key_id"
	else
		SECRET_ACCESS_KEY=""
		source_conf "$HESTIA/data/access-keys/${access_key_id}"

		if [[ -z "$SECRET_ACCESS_KEY" || "$SECRET_ACCESS_KEY" != "$secret_access_key" ]]; then
			check_result "$E_PASSWORD" "Invalid secret key for key $access_key_id"
		fi
	fi

	key_user="$USER"
}

# Checks if the key belongs to the user
check_access_key_user() {
	local access_key_id="$(basename "$1")"
	local user=$2

	if [[ -z "$access_key_id" || ! -f "$HESTIA/data/access-keys/${access_key_id}" ]]; then
		check_result "$E_FORBIDEN" "Access key $access_key_id doesn't exist"
	fi

	if [[ -z "$user" ]]; then
		check_result "$E_FORBIDEN" "User not provided"
	else
		USER=""
		source_conf "$HESTIA/data/access-keys/${access_key_id}"

		if [[ -z "$USER" || "$USER" != "$user" ]]; then
			check_result "$E_FORBIDEN" "key $access_key_id does not belong to the user $user"
		fi
	fi
}

# Checks if the key is allowed to run the command
check_access_key_cmd() {
	local access_key_id="$(basename "$1")"
	local cmd=$2
	local -n user_arg_position=$3

	if [[ "$DEBUG_MODE" = "true" ]]; then
		new_timestamp
		echo "[$date:$time] $1 $2" >> /var/log/hestia/api.log
	fi
	if [[ -z "$access_key_id" || ! -f "$HESTIA/data/access-keys/${access_key_id}" ]]; then
		check_result "$E_FORBIDEN" "Access key $access_key_id doesn't exist"
	fi

	if [[ -z "$cmd" ]]; then
		check_result "$E_FORBIDEN" "Command not provided"
	elif [[ "$cmd" = 'v-make-tmp-file' ]]; then
		USER="" PERMISSIONS=""
		source_conf "${HESTIA}/data/access-keys/${access_key_id}"
		local allowed_commands
		if [[ -n "$PERMISSIONS" ]]; then
			allowed_commands="$(get_apis_commands "$PERMISSIONS")"
			if [[ -z "$(echo ",${allowed_commands}," | grep ",${hst_command},")" ]]; then
				check_result "$E_FORBIDEN" "Key $access_key_id don't have permission to run the command $hst_command"
			fi
		elif [[ -z "$PERMISSIONS" && "$USER" != "$ROOT_USER" ]]; then
			check_result "$E_FORBIDEN" "Key $access_key_id don't have permission to run the command $hst_command"
		fi
		user_arg_position="0"
	elif [[ ! -e "$BIN/$cmd" ]]; then
		check_result "$E_FORBIDEN" "Command $cmd not found"
	else
		USER="" PERMISSIONS=""
		source_conf "${HESTIA}/data/access-keys/${access_key_id}"

		local allowed_commands
		if [[ -n "$PERMISSIONS" ]]; then
			allowed_commands="$(get_apis_commands "$PERMISSIONS")"
			if [[ -z "$(echo ",${allowed_commands}," | grep ",${hst_command},")" ]]; then
				check_result "$E_FORBIDEN" "Key $access_key_id don't have permission to run the command $hst_command"
			fi
		elif [[ -z "$PERMISSIONS" && "$USER" != "$ROOT_USER" ]]; then
			check_result "$E_FORBIDEN" "Key $access_key_id don't have permission to run the command $hst_command"
		fi

		if [[ "$USER" == "$ROOT_USER" ]]; then
			# Admin can run commands for any user
			user_arg_position="0"
		else
			user_arg_position="$(search_command_arg_position "$hst_command" "USER")"
			if ! [[ "$user_arg_position" =~ ^[0-9]+$ ]]; then
				check_result "$E_FORBIDEN" "Command $hst_command not found"
			fi
		fi
	fi
}

# Domain argument formatting
format_domain() {
	if [[ "$domain" = *[![:ascii:]]* ]]; then
		if [[ "$domain" =~ [[:upper:]] ]]; then
			domain=$(echo "$domain" | sed 's/[[:upper:]].*/\L&/')
		fi
	else
		if [[ "$domain" =~ [[:upper:]] ]]; then
			domain=$(echo "$domain" | tr '[:upper:]' '[:lower:]')
		fi
	fi
	if [[ "$domain" =~ ^www\..* ]]; then
		domain=$(echo "$domain" | sed -e "s/^www.//")
	fi
	if [[ "$domain" =~ .*\.$ ]]; then
		domain=$(echo "$domain" | sed -e "s/[.]*$//g")
	fi
	if [[ "$domain" =~ ^\. ]]; then
		domain=$(echo "$domain" | sed -e "s/^[.]*//")
	fi
	# Remove white spaces
	domain=$(echo $domain | sed 's/^[ \t]*//;s/[ \t]*$//')
}

format_domain_idn() {
	if [ -z "$domain_idn" ]; then
		domain_idn=$domain
	fi
	if [[ "$domain_idn" = *[![:ascii:]]* ]]; then
		# idn2 fails when the locale is not UTF-8
		domain_idn=$(LC_ALL=C.UTF-8 idn2 --quiet $domain_idn)
	fi
}

format_aliases() {
	if [ -n "$aliases" ] && [ "$aliases" != 'none' ]; then
		aliases=$(echo $aliases | tr '[:upper:]' '[:lower:]' | tr ',' '\n')
		aliases=$(echo "$aliases" | sed -e "s/\.$//" | sort -u)
		aliases=$(echo "$aliases" | tr -s '.')
		aliases=$(echo "$aliases" | sed -e "s/[.]*$//g")
		aliases=$(echo "$aliases" | sed -e "s/^[.]*//")
		aliases=$(echo "$aliases" | sed -e "/^$/d")
		aliases=$(echo "$aliases" | tr '\n' ',' | sed -e "s/,$//")
	fi
}

is_restart_format_valid() {
	if [ -n "$1" ]; then
		if [ "$1" != 'yes' ] && [ "$1" != 'no' ] && [ "$1" != 'ssl' ] && [ "$1" != 'reload' ] && [ "$1" != 'updatessl' ] && [ "$1" != "scheduled" ] && [ "$1" != 'now' ]; then
			check_result "$E_INVALID" "invalid $2 format :: $1"
		fi
	fi
}

# Remove the calling v-restart-* script from the restart queue.
# Call this right before the restart is attempted, not after it succeeded:
# a failing entry that stays queued is retried, and mailed to the admin, on
# every queue run. It also keeps requests that are queued during the restart.
clear_restart_queue() {
	local queue="$HESTIA/data/queue/restart.pipe"
	if [ -e "$queue" ]; then
		sed -i -E "/\/$SCRIPT (now|ssl)$/d" "$queue"
	fi
}

check_backup_conditions() {
	# Checking load average
	la=$(awk -F'[. ]' '{print $1}' /proc/loadavg)
	# i=0
	while [ "$la" -ge "$BACKUP_LA_LIMIT" ]; do
		echo -e "$(date "+%F %T") Load Average $la"
		sleep 60
		la=$(awk -F'[. ]' '{print $1}' /proc/loadavg)
	done
}

# Define download function
download_file() {
	local url=$1
	local destination=$2
	local force=$3

	# Default destination is the curent working directory
	local dstopt=""

	if [ -n "$(echo "$url" | grep -E "\.(gz|gzip|bz2|zip|xz)$")" ]; then
		# When an archive file is downloaded it will be first saved localy
		dstopt="--directory-prefix=$ARCHIVE_DIR"
		local is_archive="true"
		local filename="${url##*/}"
		if [ -z "$filename" ]; then
			echo >&2 "[!] No filename was found in url, exiting ($url)"
			exit 1
		fi
		if [ -n "$force" ] && [ -f "$ARCHIVE_DIR/$filename" ]; then
			rm -f $ARCHIVE_DIR/$filename
		fi
	elif [ -n "$destination" ]; then
		# Plain files will be written to specified location
		dstopt="-O $destination"
	fi
	# check for corrupted archive
	if [ -f "$ARCHIVE_DIR/$filename" ] && [ "$is_archive" = "true" ]; then
		tar -tzf "$ARCHIVE_DIR/$filename" > /dev/null 2>&1
		if [ $? -ne 0 ]; then
			echo >&2 "[!] Archive $ARCHIVE_DIR/$filename is corrupted, redownloading"
			rm -f $ARCHIVE_DIR/$filename
		fi
	fi

	if [ ! -f "$ARCHIVE_DIR/$filename" ]; then
		wget $url -q $dstopt --show-progress --progress=bar:force --limit-rate=3m
	fi

	if [ -n "$destination" ] && [ "$is_archive" = "true" ]; then
		if [ "$destination" = "-" ]; then
			cat "$ARCHIVE_DIR/$filename"
		elif [ -d "$(dirname $destination)" ]; then
			cp "$ARCHIVE_DIR/$filename" "$destination"
		fi
	fi
}

check_hestia_demo_mode() {
	demo_mode=$(grep DEMO_MODE /usr/local/hestia/conf/hestia.conf | cut -d '=' -f2 | sed "s|'||g")
	if [ -n "$demo_mode" ] && [ "$demo_mode" = "yes" ]; then
		echo "ERROR: Unable to perform operation due to security restrictions that are in place."
		exit 1
	fi
}

multiphp_count() {
	$BIN/v-list-sys-php plain | wc -l
}

multiphp_versions() {
	local -a php_versions_list
	local php_ver
	if [ "$(multiphp_count)" -gt 0 ]; then
		for php_ver in $($BIN/v-list-sys-php plain); do
			[ ! -d "/etc/php/$php_ver/fpm/pool.d/" ] && continue
			php_versions_list+=($php_ver)
		done
		echo "${php_versions_list[@]}"
	fi
}

multiphp_default_version() {
	# Get system wide default php version (set by update-alternatives)
	local sys_phpversion=$(php -r "echo substr(phpversion(),0,3);")

	# Check if the system php also has php-fpm enabled, otherwise return
	# the most recent php version which does have it installed.
	if [ ! -d "/etc/php/$sys_phpversion/fpm/pool.d/" ]; then
		local all_versions="$(multiphp_versions)"
		if [ -n "$all_versions" ]; then
			sys_phpversion="${all_versions##*\ }"
		fi
	fi

	echo "$sys_phpversion"
}

is_hestia_package() {
	check=false
	for pkg in $1; do
		if [ "$pkg" == "$2" ]; then
			check="true"
		fi
	done
	if [ "$check" != "true" ]; then
		check_result $E_INVALID "$2 package is not controlled by hestiacp"
	fi
}

# Run arbitrary cli commands with dropped privileges
# Note: setpriv --init-groups is not available on debian9 (util-linux 2.29.2)
# Input:
#     - $user : Vaild hestia user
user_exec() {
	is_object_valid 'user' 'USER' "$user"

	local user_groups=$(id -G "$user")
	user_groups=${user_groups//\ /,}

	# Always run / as the working directory instead of the
	# caller's working directory, which the user may not be able to access
	# (e.g. /root) and breaks tools like find. Pass absolute paths.
	(
		cd /
		setpriv --groups "$user_groups" --reuid "$user" --regid "$user" -- "${@}"
	)
}

# Usage: absolute_path VAR PATH
# Store PATH in VAR, made absolute against the caller's working directory.
# user_exec runs from /, so a relative path that was validated here would
# otherwise point somewhere else. Symlinks are not resolved, so commands that
# act on a link (rm, mv) still act on the link itself. Empty stays empty.
# The result is assigned instead of printed: capturing it with $(...) would
# strip trailing newlines and change which file the command acts on.
absolute_path() {
	local __abs_var="$1" __abs_path="$2" __abs_cwd
	if [[ ! "$__abs_var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || [[ "$__abs_var" == __abs_* ]]; then
		echo "absolute_path: invalid variable name '$__abs_var'" >&2
		return 1
	fi
	if [ -n "$__abs_path" ] && [[ "$__abs_path" != /* ]]; then
		# Keep trailing newlines of the directory name: add a marker after
		# pwd's own newline, then remove the marker and that one newline.
		__abs_cwd=$(
			pwd -P || exit
			printf x
		) || return 1
		__abs_cwd=${__abs_cwd%x}
		__abs_cwd=${__abs_cwd%$'\n'}
		# Strip the trailing slash so running from / doesn't give //path
		__abs_path="${__abs_cwd%/}/$__abs_path"
	fi
	printf -v "$__abs_var" '%s' "$__abs_path"
}

# Run a command as $user while the user owned directory DIR is temporarily
# writable for its owner (web domain directories are 551 by default).
# Everything, including the mode changes, runs with the user's privileges.
user_exec_in_writable_dir() {
	local dir="$1" mode rc=0
	shift
	mode=$(user_exec stat -c '%a' -- "$dir") || return $?
	user_exec chmod u+w -- "$dir" || return $?
	user_exec "$@" || rc=$?
	user_exec chmod "$mode" -- "$dir"
	return "$rc"
}

# Simple chmod wrapper that skips symlink files after glob expand
no_symlink_chmod() {
	local filemode=$1
	shift

	for i in "$@"; do
		[[ -L ${i} ]] && continue

		chmod "${filemode}" "${i}"
	done
}

format_no_quotes() {
	exclude="['|\"]"
	if [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "Invalid $2 contains qoutes (\" or ' or | ) :: $1"
	fi
	is_no_new_line_format "$1"
}

is_username_format_valid() {
	if [[ ! "$1" =~ ^[A-Za-z0-9._%+-]+@[[:alnum:].-]+\.[A-Za-z]{2,63}$ ]] \
		&& [[ ! "$1" =~ ^[A-Za-z0-9._%+-]+(/|\\)[A-Za-z0-9._%+-]+$ ]]; then
		is_string_format_valid "$1" "$2"
	fi
}

change_sys_value() {
	check_ckey=$(grep "^$1='" "$HESTIA/conf/hestia.conf")
	if [ -z "$check_ckey" ]; then
		echo "$1='$2'" >> "$HESTIA/conf/hestia.conf"
	else
		sed -i "s|^$1=.*|$1='$2'|g" "$HESTIA/conf/hestia.conf"
	fi
}

# Checks the format of APIs that will be allowed for the key
is_key_permissions_format_valid() {
	local permissions="$1"
	local user="$2"

	if [[ "$user" != "$ROOT_USER" && -z "$permissions" ]]; then
		check_result "$E_INVALID" "Non-admin users need a permission list"
	fi

	while IFS=',' read -ra permissions_arr; do
		for permission in "${permissions_arr[@]}"; do
			permission="$(basename "$permission" | sed -E "s/^\s*|\s*$//g")"

			#            if [[ -z "$(echo "$permission" | grep -E "^v-")" ]]; then
			if [[ ! -e "$HESTIA/data/api/$permission" ]]; then
				check_result "$E_NOTEXIST" "API $permission doesn't exist"
			fi

			source_conf "$HESTIA/data/api/$permission"
			if [ "$ROLE" = "admin" ] && [ "$user" != "$ROOT_USER" ]; then
				check_result "$E_INVALID" "Only the admin can run this API"
			fi
			#            elif [[ ! -e "$BIN/$permission" ]]; then
			#                check_result "$E_NOTEXIST" "Command $permission doesn't exist"
			#            fi
		done
	done <<< "$permissions"
}

# Remove whitespaces, and bin path from commands
cleanup_key_permissions() {
	local permissions="$1"

	# Bash builtins only: this runs on every API call made with a key that has a
	# permission list, for every command in it, so a subshell per item made such
	# calls take more than a second for a long list.
	local -A seen=()
	local final="" permission
	local -a permissions_arr
	while IFS=',' read -ra permissions_arr; do
		for permission in "${permissions_arr[@]}"; do
			# basename, then trim surrounding whitespace
			permission="${permission%"${permission##*[!/]}"}"
			permission="${permission##*/}"
			permission="${permission#"${permission%%[![:space:]]*}"}"
			permission="${permission%"${permission##*[![:space:]]}"}"

			# Avoid empty and duplicate items
			if [[ -n "$permission" && -z "${seen[$permission]:-}" ]]; then
				seen[$permission]=1
				final+="${final:+,}${permission}"
			fi
		done
	done <<< "$permissions"

	echo "$final"
}

# Extract all allowed commands from a permission list
get_apis_commands() {
	local permissions="$1"

	local allowed_commands quote commands_to_add
	while IFS=',' read -ra permissions_arr; do
		for permission in "${permissions_arr[@]}"; do
			permission="$(basename "$permission" | sed -E "s/^\s*|\s*$//g")"

			commands_to_add=""
			#            if [[ -n "$(echo "$permission" | grep -E "^v-")" ]]; then
			#                commands_to_add="$permission"
			#            el
			if [[ -e "$HESTIA/data/api/$permission" ]]; then
				source_conf "$HESTIA/data/api/$permission"
				commands_to_add="$COMMANDS"
			fi

			if [[ -n "$commands_to_add" ]]; then
				allowed_commands+="${quote}${commands_to_add}"
				quote=','
			fi
		done
	done <<< "$permissions"

	cleanup_key_permissions "$allowed_commands"
}

# Get the position of an argument by name in a hestia command using the command's documentation comment.
#
# Return:
# * 0:   It doesn't have the argument;
# * 1-9: The position of the argument in the command.
search_command_arg_position() {
	local hst_command="$(basename "$1")"
	local arg_name="$2"

	local command_path="$BIN/$hst_command"
	if [[ -z "$hst_command" || ! -e "$command_path" ]]; then
		echo "-1"
		return
	fi

	local position=0
	local count=0
	local command_options="$(sed -En 's|^(//)?# options: (.+)|\2|p' "$command_path")"
	while IFS=' ' read -ra options_arr; do
		for option in "${options_arr[@]}"; do
			count=$((count + 1))

			option_name="$(echo "  $option   " | sed -E 's/^(\s|\[)*|(\s|\])*$//g')"
			if [[ "${option_name^^}" == "$arg_name" ]]; then
				position=$count
			fi
		done
	done <<< "$command_options"

	echo "$position"
}

add_chroot_jail() {
	local user=$1

	mkdir -p /srv/jail/$user
	chown 0:0 /srv /srv/jail /srv/jail/$user
	chmod 755 /srv /srv/jail /srv/jail/$user
	if [ ! -d /srv/jail/$user/home ]; then
		mkdir -p /srv/jail/$user/home
		chown 0:0 /srv/jail/$user/home
		chmod 755 /srv/jail/$user/home
	fi
	if [ ! -d /srv/jail/$user/home/$user ]; then
		mkdir -p /srv/jail/$user/home/$user
		chown 0:0 /srv/jail/$user/home/$user
		chmod 755 /srv/jail/$user/home/$user
	fi

	systemd=$(systemd-escape -p --suffix=mount "/srv/jail/$user/home/$user")
	cat > "/etc/systemd/system/$systemd" << EOF
[Unit]
Description=Mount $user's home directory to the jail chroot
Before=local-fs.target

[Mount]
What=$(getent passwd | awk -F: -v u="$user" '$1 == u {print $6}')
Where=/srv/jail/$user/home/$user
Type=none
Options=bind
LazyUnmount=yes

[Install]
RequiredBy=local-fs.target
EOF

	systemctl daemon-reload > /dev/null 2>&1
	systemctl enable "$systemd" > /dev/null 2>&1
	systemctl start "$systemd" > /dev/null 2>&1
}

delete_chroot_jail() {
	local user=$1

	# Backwards compatibility with old style home jail
	systemd=$(systemd-escape -p --suffix=mount "/srv/jail/$user/home")
	systemctl stop "$systemd" > /dev/null 2>&1
	systemctl disable "$systemd" > /dev/null 2>&1
	rm -f "/etc/systemd/system/$systemd"

	# Remove the new style home jail
	systemd=$(systemd-escape -p --suffix=mount "/srv/jail/$user/home/$user")
	systemctl stop "$systemd" > /dev/null 2>&1
	systemctl disable "$systemd" > /dev/null 2>&1
	rm -f "/etc/systemd/system/$systemd"

	systemctl daemon-reload > /dev/null 2>&1
	rm -r /srv/jail/$user/ > /dev/null 2>&1
	rmdir /srv/jail/$user > /dev/null 2>&1
}

# Refresh cached Restic snapshot count in user.conf (best-effort; never fail backups/deletes)
update_user_restic_snapshot_count() {
	local target_user="$1"
	local snapshots_json u_snapshots
	if snapshots_json=$(restic --no-lock --repo "${REPO%/}/$target_user" --password-file "$USER_DATA/restic.conf" --json snapshots 2> /dev/null) \
		&& u_snapshots=$(printf '%s' "$snapshots_json" | jq -er 'if type == "array" and all(.[]; type == "object" and (.id | type == "string")) then length else error("Invalid Restic snapshot list") end'); then
		if grep -q "^U_BACKUPS_INCREMENTAL=" "$USER_DATA/user.conf"; then
			update_user_value "$target_user" '$U_BACKUPS_INCREMENTAL' "$u_snapshots"
		elif grep -q "^U_BACKUPS=" "$USER_DATA/user.conf"; then
			sed -i "s/^U_BACKUPS=/U_BACKUPS_INCREMENTAL='$u_snapshots'\nU_BACKUPS=/" "$USER_DATA/user.conf"
		else
			echo "U_BACKUPS_INCREMENTAL='$u_snapshots'" >> "$USER_DATA/user.conf"
		fi
	fi
}
