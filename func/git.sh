#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - Web Domain Git Deployment Function Library         #
#                                                                           #
#===========================================================================#

# A web domain can deploy a branch of a remote Git repository. The deployment:
#   - is stored as one line in $USER_DATA/git.conf
#   - keeps its history and last log in $USER_DATA/git/$domain.{history,log}
#   - fetches into a bare repository outside of the web domain folder, so .git
#     is never served and an FTP account of the domain can't change its config
#   - never pulls or merges: the files are checked out at the exact commit, so
#     there are no conflicts with changes made on the server
#   - uses its own SSH key, ~/.ssh/hestia-git-$domain
#   - runs git and the post-deployment command as the domain owner, never as root

# shellcheck source=/usr/local/hestia/func/app.sh
source $HESTIA/func/app.sh

GIT_RESERVED_DIRS='stats logs document_errors cgi-bin'
GIT_HISTORY_LIMIT='20'
GIT_LOG_SIZE='262144'
GIT_TIMEOUT='600'
GIT_ACTION_TIMEOUT='1800'

git_repo_dir() {
	echo "$HOMEDIR/$1/.local/share/hestia-git/$2.git"
}

git_key_file() {
	echo "$HOMEDIR/$1/.ssh/hestia-git-$2"
}

#----------------------------------------------------------#
#                    Validation                            #
#----------------------------------------------------------#

is_git_installed() {
	if ! command -v git > /dev/null; then
		check_result "$E_NOTEXIST" "git is not installed"
	fi
}

# https://host/path, ssh://user@host[:port]/path or user@host:path. No part may
# start with "-", and credentials in a URL would end up in logs and the panel.
is_git_repo_valid() {
	local host='[A-Za-z0-9][A-Za-z0-9.-]*' path='[A-Za-z0-9._~%+/-]+'
	local login='[A-Za-z0-9_][A-Za-z0-9._-]*'
	if [[ "$1" =~ ^https://[^/]*@ ]]; then
		# Not the value: check_result prints it
		check_result "$E_INVALID" "credentials in the repository URL are not allowed, use SSH and the deploy key"
	fi
	if [ "${#1}" -gt 512 ] \
		|| { ! [[ "$1" =~ ^https://$host(:[0-9]{1,5})?/$path$ ]] \
			&& ! [[ "$1" =~ ^ssh://$login@$host(:[0-9]{1,5})?/$path$ ]] \
			&& ! [[ "$1" =~ ^$login@$host:[A-Za-z0-9._~/]$path$ ]]; }; then
		check_result "$E_INVALID" "invalid repository format :: $1"
	fi
}

is_git_branch_valid() {
	# Stricter than git: also refuses quotes and shell characters
	is_dir_path_format_valid "$1" 'branch'
	if [[ "$1" == -* ]] || ! git check-ref-format "refs/heads/$1"; then
		check_result "$E_INVALID" "invalid branch format :: $1"
	fi
}

# Relative to the web domain folder
is_git_path_valid() {
	if [ -z "$1" ] || [[ "$1" == /* ]]; then
		check_result "$E_INVALID" "invalid path :: must be relative to the domain folder"
	fi
	is_dir_path_format_valid "$1" 'path'
	if [[ " $GIT_RESERVED_DIRS " == *" ${1%%/*} "* ]]; then
		check_result "$E_INVALID" "invalid path :: ${1%%/*} is reserved by Hestia"
	fi
}

# is_type_valid would take the value as a grep pattern
is_git_mode_valid() {
	if [[ ! "$1" =~ ^(auto|manual|off)$ ]]; then
		check_result "$E_INVALID" "invalid mode :: $1 (supported: auto, manual, off)"
	fi
}

git_exists() {
	app_conf_line "$HESTIA/data/users/$1/git.conf" "$2" > /dev/null
}

is_git_valid() {
	if ! git_exists "$user" "$1"; then
		check_result "$E_NOTEXIST" "git deployment for domain $1 doesn't exist"
	fi
}

is_git_new() {
	if git_exists "$user" "$1"; then
		check_result "$E_EXISTS" "git deployment for domain $1 already exists"
	fi
}

#----------------------------------------------------------#
#                    Configuration                         #
#----------------------------------------------------------#

# Load GIT_REPO GIT_BRANCH GIT_PATH GIT_MODE GIT_SECRET GIT_ACTION GIT_COMMIT
get_git_values() {
	parse_object_kv_list "$(app_conf_line "$USER_DATA/git.conf" "$1")"
	GIT_ACTION="${GIT_ACTION//%quote%/\'}"
}

# Run a command while git.conf is locked: sed replaces the file and would drop
# a change that is made for another domain of the user at the same time
with_git_conf_lock() {
	(
		flock -w 60 7 || check_result "$E_DISK" "unable to lock git configuration"
		"$@"
	) 7> "$USER_DATA/git/conf.lock" || exit $?
}

# Set value $2 of domain $1 to $3, more pairs may follow
update_git_values() {
	local domain="$1"
	shift
	while [ "$#" -ge 2 ]; do
		with_git_conf_lock update_object_value 'git' 'DOMAIN' "$domain" "$1" "$(app_conf_encode "$2")"
		shift 2
	done
}

# Append the line of $domain from the GIT_* variables. Callers must hold the lock.
add_git_conf() {
	is_git_new "$domain"
	echo "DOMAIN='$domain' GIT_REPO='$GIT_REPO' GIT_BRANCH='$GIT_BRANCH' GIT_PATH='$GIT_PATH'\
 GIT_MODE='$GIT_MODE' GIT_SECRET='$GIT_SECRET'\
 GIT_ACTION='$(app_conf_encode "$GIT_ACTION")' GIT_COMMIT='$GIT_COMMIT'\
 TIME='$(date +%T)' DATE='$(date +%F)'" >> "$USER_DATA/git.conf"
	chmod 660 "$USER_DATA/git.conf"
}

create_git_data_dir() {
	mkdir -p "$USER_DATA/git"
	chmod 750 "$USER_DATA/git"
}

# Create the deploy key of domain $1 as the user, who owns ~/.ssh
create_git_key() {
	local key
	key=$(git_key_file "$user" "$1")
	user_exec mkdir -p -m 700 -- "${key%/*}" \
		&& user_exec rm -f -- "$key" "$key.pub" \
		&& user_exec ssh-keygen -q -t ed25519 -N '' -C "$user@$1" -f "$key"
	check_result $? "unable to create the deploy key" "$E_DISK"
}

# The user can replace a key file with a FIFO or a link to an endless device
read_git_key_file() {
	user_exec timeout 5 head -c 16384 -- "$1" 2> /dev/null
}

print_git_public_key() {
	read_git_key_file "$(git_key_file "$1" "$2").pub" | head -n 1 | tr -d '[:cntrl:]'
}

# Make sure that no deployment of $domain runs until fd 9 is closed
lock_git_deploy() {
	exec 9> "$USER_DATA/git/$domain.lock"
	flock -n 9
	check_result $? "a deployment of $domain is running" "$E_INUSE"
}

# Let nginx pass https://$2/.well-known/git to the webhook of the panel, so that
# the port of the panel can stay closed. Only in automatic mode. The templates
# include the file when the domain has SSL.
write_git_webhook_conf() {
	local user="$1" domain="$2" conf
	conf="${HOMEDIR:?}/${user:?}/conf/web/${domain:?}/nginx.ssl.conf_git"
	rm -f "${HOMEDIR:?}/${user:?}/conf/web/${domain:?}/nginx.ssl.conf_git"
	[ "$WEB_SYSTEM" = 'nginx' ] || [ "$PROXY_SYSTEM" = 'nginx' ] || return 0
	app_conf_line "$HESTIA/data/users/$user/git.conf" "$domain" | grep -q "GIT_MODE='auto'" || return 0
	# "break" skips a redirect of the whole domain (nginx.ssl.conf_redirect)
	cat > "$conf" << EOF
# Generated by Hestia Control Panel (git webhook), do not edit
if (\$uri = /.well-known/git) {
	break;
}
location = /.well-known/git {
	auth_basic off;
	client_max_body_size 9m;
	set \$args "domain=$domain";
	proxy_pass https://127.0.0.1:${BACKEND_PORT:-8083}/webhook/git/;
}
EOF
	chown root:"$user" "$conf"
	chmod 640 "$conf"
}

# Move settings, key, history and repository of $domain to the name $1.
# Callers must hold the deployment lock.
rename_git() {
	local new="$1" old_key new_key old_repo new_repo file
	old_key=$(git_key_file "$user" "$domain")
	new_key=$(git_key_file "$user" "$new")
	old_repo=$(git_repo_dir "$user" "$domain")
	new_repo=$(git_repo_dir "$user" "$new")

	with_git_conf_lock sed -i "s/^DOMAIN='${domain//./[.]}' /DOMAIN='$new' /" "$USER_DATA/git.conf"
	for file in history log; do
		if [ -f "$USER_DATA/git/$domain.$file" ]; then
			mv -f "$USER_DATA/git/$domain.$file" "$USER_DATA/git/$new.$file"
		fi
	done
	user_exec mv -f -T -- "$old_key" "$new_key"
	user_exec mv -f -T -- "$old_key.pub" "$new_key.pub"
	# Without it the next deployment clones the repository again
	if user_exec test -d "$old_repo"; then
		user_exec rm -rf -- "$new_repo"
		user_exec mv -T -- "$old_repo" "$new_repo"
	fi
	rm -f "$USER_DATA/git/$domain.wait" "$USER_DATA/git/$domain.lock"
	# The settings have the new name already: this only removes the old file, the
	# rebuild of the renamed domain writes the new one
	write_git_webhook_conf "$user" "$domain"
}

# Remove everything but the deployed files
remove_git() {
	local user="$1" domain="$2" USER_DATA="$HESTIA/data/users/$1" file key
	systemctl stop "$(git_unit_name "$user" "$domain").service" > /dev/null 2>&1
	key=$(git_key_file "$user" "$domain")
	(
		# Let a running deployment end, or it would write its history again
		flock -w 60 9
		with_git_conf_lock app_conf_delete "$USER_DATA/git.conf" "$domain"
		write_git_webhook_conf "$user" "$domain"
		user_exec rm -rf -- "$(git_repo_dir "$user" "$domain")" "$key" "$key.pub"
		for file in history log wait lock; do
			rm -f "$USER_DATA/git/$domain.$file"
		done
	) 9> "$USER_DATA/git/$domain.lock"
}

#----------------------------------------------------------#
#                    Deployment                            #
#----------------------------------------------------------#

git_unit_name() {
	local unit
	unit=$(app_unit_name "$1" "$2")
	unit="${unit/#hestia-app-/hestia-git-}"
	echo "${unit%.service}"
}

# Run git on the repository of $user/$domain as the user. The environment of
# root is dropped and the lock files stay closed: ssh or git may leave a
# process in the background that would keep the lock.
git_exec() {
	user_exec timeout "$GIT_TIMEOUT" env -i \
		HOME="$HOMEDIR/$user" \
		PATH='/usr/local/bin:/usr/bin:/bin' \
		LC_ALL='C.UTF-8' \
		GIT_TERMINAL_PROMPT=0 \
		GIT_ALLOW_PROTOCOL='https:ssh' \
		GIT_SSH_COMMAND="ssh -i $(git_key_file "$user" "$domain") -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=15" \
		git --git-dir="$(git_repo_dir "$user" "$domain")" "$@" < /dev/null 8>&- 9>&-
}

fetch_git_branch() {
	git_exec fetch --quiet --no-tags "$GIT_REPO" "+refs/heads/$GIT_BRANCH:refs/hestia/branch"
}

# Whether commit $1 is available. It is fetched when it isn't (the repository
# was cloned again after a restore): by its id, which also finds commits that
# are no longer in the branch, or with the branch when the server refuses that.
git_has_commit() {
	git_exec cat-file -e "$1^{commit}" 2> /dev/null && return 0
	{ git_exec fetch --quiet --no-tags "$GIT_REPO" "$1" || fetch_git_branch; } 2> /dev/null
	git_exec cat-file -e "$1^{commit}" 2> /dev/null
}

# Sort the files in the target folder $1: untouched files of the web domain
# skeleton go to GIT_SKEL_FILES. Returns 1 when there are other files.
check_git_target() {
	local dir="$1" file skel others=0
	GIT_SKEL_FILES=()
	while IFS= read -r file; do
		skel="$WEBTPL/skel/$GIT_PATH/$file"
		if [ -f "$skel" ] && sed "s/%domain%/$domain/g" "$skel" | user_exec cmp -s - "$dir/$file"; then
			GIT_SKEL_FILES+=("$dir/$file")
		else
			others=1
		fi
	done < <(user_exec find "$dir" -mindepth 1 ! -type d -printf '%P\n')
	return $others
}

# Deploy commit $1, or the last commit of the branch when empty. $2 is "yes" to
# overwrite the files of a folder that wasn't deployed by Hestia. Prints the
# log and sets GIT_DEPLOYED once the files are at the new commit.
git_deploy_steps() {
	local commit="$1" force="$2" repo dir
	repo=$(git_repo_dir "$user" "$domain")
	dir="$HOMEDIR/$user/web/$domain/$GIT_PATH"
	GIT_DEPLOYED=''

	if ! user_exec test -d "$repo"; then
		# Commits that a force push dropped from the branch are kept for rollbacks
		if ! user_exec mkdir -p "${repo%/*}" || ! git_exec init --quiet --bare \
			|| ! git_exec config gc.pruneExpire never; then
			echo "Error: unable to create $repo"
			return "$E_DISK"
		fi
	fi

	if [ -z "$commit" ]; then
		echo "Fetching branch $GIT_BRANCH of $GIT_REPO"
		if ! fetch_git_branch; then
			echo "Error: unable to fetch branch $GIT_BRANCH"
			return "$E_CONNECT"
		fi
		commit=$(git_exec rev-parse --verify 'refs/hestia/branch^{commit}') || return "$E_NOTEXIST"
	elif ! git_has_commit "$commit"; then
		echo "Error: commit $commit is no longer available in $GIT_REPO"
		return "$E_NOTEXIST"
	fi

	if ! user_exec test -e "$dir"; then
		user_exec_in_writable_dir "$HOMEDIR/$user/web/$domain" mkdir -p "$dir"
	fi
	if ! (cd_user_dir "$user" "web/$domain/$GIT_PATH"); then
		echo "Error: $dir is not a directory or is a symlink"
		return "$E_FORBIDEN"
	fi

	# The index holds the files of the deployed commit, so that checkout removes
	# the ones that are gone in the new commit. Untracked files are kept.
	if [ -z "$GIT_COMMIT" ]; then
		if ! check_git_target "$dir" && [ "$force" != 'yes' ]; then
			echo "Error: $dir is not empty, deploy with FORCE to overwrite its files"
			return "$E_EXISTS"
		fi
		if [ "${#GIT_SKEL_FILES[@]}" -gt 0 ]; then
			user_exec rm -f -- "${GIT_SKEL_FILES[@]}"
		fi
		git_exec read-tree --empty || return "$E_DISK"
	elif git_has_commit "$GIT_COMMIT"; then
		git_exec read-tree "$GIT_COMMIT" || return "$E_DISK"
	else
		echo "Warning: commit $GIT_COMMIT is no longer available, files deleted since then are not removed"
		git_exec read-tree --empty || return "$E_DISK"
	fi

	echo "Deploying $(git_exec log -1 --format='%h %s' "$commit") to $dir"
	if ! git_exec --work-tree="$dir" checkout --quiet --force --detach "$commit"; then
		echo "Error: unable to update the files in $dir"
		return "$E_DISK"
	fi
	GIT_DEPLOYED="$commit"
	update_git_values "$domain" '$GIT_COMMIT' "$commit"

	if [ -n "$GIT_ACTION" ]; then
		echo "Running: $GIT_ACTION"
		run_git_action "$dir" || {
			echo "Error: the command failed, the files stay at the new commit"
			return "$E_INVALID"
		}
	fi
	echo "Done"
}

# Run the post-deployment command in $1 as the domain owner: same limits and
# sandbox as a web domain application and a hard timeout
run_git_action() {
	local home="$HOMEDIR/$user"
	systemd-run --quiet --wait --pipe --collect \
		--uid="$user" --gid="$user" \
		--slice="$(app_slice_name "$user")" \
		--unit="$(git_unit_name "$user" "$domain")" \
		--property=WorkingDirectory="$1" \
		--property=RuntimeMaxSec="$GIT_ACTION_TIMEOUT" \
		"${APP_SANDBOX[@]/#/--property=}" \
		--setenv=HOME="$home" \
		--setenv=USER="$user" \
		--setenv=PATH="$home/.composer:$home/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
		/bin/bash -c "$GIT_ACTION" < /dev/null
}

add_git_history() {
	local type="$1" result="$2" file="$USER_DATA/git/$domain.history" subject=''
	if [ -n "$GIT_DEPLOYED" ]; then
		# Written by anyone who can commit: one line of valid UTF-8
		subject=$(git_exec log -1 --format=%s "$GIT_DEPLOYED" | LC_ALL=C tr -d '\000-\037\177' \
			| head -c 200 | iconv -c -f UTF-8 -t UTF-8)
	fi
	echo "COMMIT='$GIT_DEPLOYED' SUBJECT='$(app_conf_encode "$subject")' TYPE='$type'\
 RESULT='$result' TIME='$(date +%T)' DATE='$(date +%F)'" >> "$file"
	tail -n "$GIT_HISTORY_LIMIT" "$file" > "$file.tmp" && mv -f "$file.tmp" "$file"
	chmod 660 "$file"
}

# Deploy $user/$domain and record the result. $1 is deploy or rollback, $2 the
# commit to roll back to and $3 the FORCE argument.
run_git_deploy() {
	local type="$1" commit="$2" force="$3" result log="$USER_DATA/git/$domain.log"
	umask 022

	# One deployment at a time and one waiting: it fetches the last commit, so
	# further ones have nothing to add
	exec 8> "$USER_DATA/git/$domain.wait" 9> "$USER_DATA/git/$domain.lock"
	if ! flock -n 8; then
		[ "$type" = 'deploy' ] || check_result "$E_INUSE" "another deployment of $domain is waiting"
		echo "A deployment of $domain is already waiting"
		return 0
	fi
	flock -w $((GIT_TIMEOUT + GIT_ACTION_TIMEOUT)) 9
	check_result $? "another deployment of $domain is running" "$E_INUSE"
	exec 8>&-

	# The settings may have changed while waiting
	is_git_valid "$domain"
	is_object_unsuspended 'web' 'DOMAIN' "$domain"
	get_git_values "$domain"
	if [ "$GIT_MODE" = 'off' ]; then
		check_result "$E_DISABLED" "git deployment of $domain is turned off"
	fi

	# Not a pipe: GIT_DEPLOYED is needed afterwards
	git_deploy_steps "$commit" "$force" > >(tail -c "$GIT_LOG_SIZE" > "$log") 2>&1
	result=$?
	wait $!
	chmod 660 "$log"
	cat "$log"

	if [ "$result" -eq 0 ]; then
		add_git_history "$type" 'success'
		$BIN/v-log-action "$user" "Info" "Web" "Git $type finished (Domain: $domain, Commit: ${GIT_DEPLOYED:0:10})."
	else
		add_git_history "$type" 'failed'
		$BIN/v-log-action "$user" "Error" "Web" "Git $type failed (Domain: $domain)."
	fi
	check_result "$result" "git $type of $domain failed"
}

# Print the commit to roll back to: $1 (may be abbreviated) when it is in the
# history, or without $1 the last successful deployment of another commit
# before the current one. Rollbacks don't count, or a second rollback would
# return to the commit that was just left.
get_git_rollback_commit() {
	local line passed='no' file="$USER_DATA/git/$domain.history"
	[ -f "$file" ] || return 0
	while IFS= read -r line; do
		parse_object_kv_list "$line"
		[ -z "$COMMIT" ] && continue
		if [ -n "$1" ]; then
			[[ "$COMMIT" == "$1"* ]] || continue
		elif [ "$COMMIT" = "$GIT_COMMIT" ]; then
			passed='yes'
			continue
		elif [ "$passed" = 'no' ] || [ "$RESULT" != 'success' ]; then
			continue
		fi
		echo "$COMMIT"
		return 0
	done < <(if [ -n "$1" ]; then tac "$file"; else tac "$file" | grep "TYPE='deploy'"; fi)
}

#----------------------------------------------------------#
#                    Listing                               #
#----------------------------------------------------------#

print_git_history_json() {
	local line separator=''
	[ -f "$1" ] || return 0
	while IFS= read -r line; do
		parse_object_kv_list "$line"
		printf '%s\n            {"COMMIT": "%s", "SUBJECT": "%s", "TYPE": "%s", "RESULT": "%s", "TIME": "%s", "DATE": "%s"}' \
			"$separator" "$COMMIT" "$(app_json_escape "${SUBJECT//%quote%/\'}")" "$TYPE" "$RESULT" "$TIME" "$DATE"
		separator=','
	done < <(tac "$1")
}

print_git_history_shell() {
	local line
	[ -f "$1" ] || return 0
	echo -e '\nHISTORY:'
	while IFS= read -r line; do
		parse_object_kv_list "$line"
		printf '%s %s  %-10s %-8s %-7s %s\n' "$DATE" "$TIME" "${COMMIT:0:10}" "$TYPE" "$RESULT" "${SUBJECT//%quote%/\'}"
	done < <(tac "$1")
}

# Print the Git deployments of $user in the given format. With a domain only
# that one, and in json and shell also its secret, deploy key and history.
print_git_rows() {
	local format="$1" filter="$2" line last separator='' history
	[ "$format" = 'json' ] && echo '{'
	[ "$format" = 'csv' ] && echo 'DOMAIN,REPO,BRANCH,PATH,MODE,ACTION,COMMIT,RESULT,TIME,DATE'
	while IFS= read -r line; do
		[ -z "$line" ] && continue
		RESULT=''
		history="$USER_DATA/git/$(cut -f 2 -d \' <<< "$line").history"
		last=$(tail -n 1 "$history" 2> /dev/null)
		[ -n "$last" ] && parse_object_kv_list "$last"
		# After the history, which has the keys TIME and DATE too
		parse_object_kv_list "$line"
		GIT_ACTION="${GIT_ACTION//%quote%/\'}"
		case "$format" in
			json)
				echo -n "$separator"'    "'$DOMAIN'": {
        "REPO": "'$GIT_REPO'",
        "BRANCH": "'$GIT_BRANCH'",
        "PATH": "'$GIT_PATH'",
        "MODE": "'$GIT_MODE'",
        "ACTION": "'"$(app_json_escape "$GIT_ACTION")"'",
        "COMMIT": "'$GIT_COMMIT'",
        "RESULT": "'$RESULT'",'
				if [ -n "$filter" ]; then
					echo -n '
        "SECRET": "'$GIT_SECRET'",
        "KEY": "'"$(app_json_escape "$(print_git_public_key "$user" "$DOMAIN")")"'",
        "HISTORY": ['"$(print_git_history_json "$history")"'],'
				fi
				echo -n '
        "TIME": "'$TIME'",
        "DATE": "'$DATE'"
    }'
				separator=$',\n'
				;;
			plain)
				printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$DOMAIN" "$GIT_REPO" "$GIT_BRANCH" \
					"$GIT_PATH" "$GIT_MODE" "$GIT_ACTION" "$GIT_COMMIT" "$RESULT" "$TIME" "$DATE"
				;;
			csv)
				echo "$DOMAIN,$GIT_REPO,$GIT_BRANCH,$GIT_PATH,$GIT_MODE,\"${GIT_ACTION//\"/\"\"}\",$GIT_COMMIT,$RESULT,$TIME,$DATE"
				;;
			shell)
				if [ -z "$filter" ]; then
					echo "$DOMAIN^$GIT_REPO^$GIT_BRANCH^$GIT_MODE^${GIT_COMMIT:0:10}^$RESULT"
				else
					echo "DOMAIN:         $DOMAIN"
					echo "REPO:           $GIT_REPO"
					echo "BRANCH:         $GIT_BRANCH"
					echo "PATH:           $GIT_PATH"
					echo "MODE:           $GIT_MODE"
					echo "ACTION:         $GIT_ACTION"
					echo "COMMIT:         $GIT_COMMIT"
					echo "WEBHOOK SECRET: $GIT_SECRET"
					echo "DEPLOY KEY:     $(print_git_public_key "$user" "$DOMAIN")"
					echo "TIME:           $TIME"
					echo "DATE:           $DATE"
					print_git_history_shell "$history"
				fi
				;;
		esac
	done < <(
		if [ -n "$filter" ]; then
			app_conf_line "$USER_DATA/git.conf" "$filter"
		elif [ -f "$USER_DATA/git.conf" ]; then
			cat "$USER_DATA/git.conf"
		fi
	) | if [ "$format" = 'shell' ] && [ -z "$filter" ]; then
		(
			echo 'DOMAIN^REPO^BRANCH^MODE^COMMIT^RESULT'
			echo '------^----^------^----^------^------'
			cat
		) | column -t -s '^'
	else
		cat
	fi
	[ "$format" = 'json' ] && echo -e '\n}'
	return 0
}

#----------------------------------------------------------#
#                    Backup & restore                      #
#----------------------------------------------------------#

# Copy the Git settings, history and deploy key of $user/$domain into $3 (the
# "hestia" folder of the domain in a backup). The repository can be fetched
# again.
backup_git_conf() {
	local user="$1" domain="$2" dst="$3" data="$HESTIA/data/users/$1"
	git_exists "$user" "$domain" || return 0
	# v-backup-user-config stages below the user home: never write through a
	# file or symlink that is already there
	rm -f -- "$dst/git.conf" "$dst/git.history" "$dst/git.key"
	app_conf_line "$data/git.conf" "$domain" > "$dst/git.conf"
	if [ -f "$data/git/$domain.history" ]; then
		cp "$data/git/$domain.history" "$dst/git.history"
	fi
	read_git_key_file "$(git_key_file "$user" "$domain")" > "$dst/git.key"
	chmod 600 "$dst/git.conf" "$dst/git.history" "$dst/git.key" 2> /dev/null
	return 0
}

# Restore the deploy key from file $1 as the user, its public part is derived
# from it. Returns 1 when it isn't a usable key.
restore_git_key() {
	local key
	key=$(git_key_file "$user" "$domain")
	[ -f "$1" ] && [ ! -L "$1" ] || return 1
	user_exec mkdir -p -m 700 -- "${key%/*}" \
		&& user_exec rm -f -- "$key" "$key.pub" \
		&& (umask 077 && user_exec tee -- "$key" < "$1" > /dev/null) \
		&& user_exec ssh-keygen -y -P '' -f "$key" 2> /dev/null \
		| user_exec tee -- "$key.pub" | grep -q '^ssh-ed25519 '
}

# Register the Git deployment of $user/$domain from the "hestia" folder $3 of a
# backup. Backup content is not trusted (restic backups pass through the user
# home), so every value is validated again. Nothing here may end the restore of
# the domain (check_result exits). Call it after the domain data was restored.
restore_git_conf() {
	local user="$1" domain="$2" src="$3" tmpconf valid='no' history
	local GIT_REPO='' GIT_BRANCH='' GIT_PATH='' GIT_MODE='' GIT_SECRET='' GIT_ACTION='' GIT_COMMIT=''

	if [ -f "$src/git.conf" ] && [ ! -L "$src/git.conf" ]; then
		tmpconf=$(mktemp)
		app_conf_line "$src/git.conf" "$domain" > "$tmpconf"
		if [ -s "$tmpconf" ] && parse_untrusted_conf_file "$tmpconf" \
			GIT_REPO GIT_BRANCH GIT_PATH GIT_MODE GIT_SECRET GIT_ACTION GIT_COMMIT; then
			valid='yes'
		fi
		rm -f "$tmpconf"
	fi
	GIT_ACTION="${GIT_ACTION//%quote%/\'}"
	[[ "$GIT_COMMIT" =~ ^[0-9a-f]{40,64}$ ]] || GIT_COMMIT=''

	if git_exists "$user" "$domain"; then
		# Like web.conf, the settings of a domain that still exists are kept. The
		# files are the ones of the backup, so the next deployment has to start
		# from the commit in the backup.
		if [ "$GIT_PATH" != "$(get_object_value 'git' 'DOMAIN' "$domain" '$GIT_PATH')" ]; then
			GIT_COMMIT=''
		fi
		if (update_git_values "$domain" '$GIT_COMMIT' "$GIT_COMMIT"); then
			echo "$(date "+%F %T") git deployment of $domain kept, its files are at commit ${GIT_COMMIT:-unknown}"
		fi
		return 0
	fi
	[ -f "$src/git.conf" ] || return 0

	if [ "$valid" = 'no' ] \
		|| ! (is_git_repo_valid "$GIT_REPO") > /dev/null \
		|| ! (is_git_branch_valid "$GIT_BRANCH") > /dev/null 2>&1 \
		|| ! (is_git_path_valid "$GIT_PATH") > /dev/null \
		|| ! (is_git_mode_valid "$GIT_MODE") > /dev/null \
		|| ! (is_app_command_valid "$GIT_ACTION" 'action') > /dev/null; then
		echo "$(date "+%F %T") skipping git deployment of $domain: invalid settings in backup"
		return 0
	fi
	[[ "$GIT_SECRET" =~ ^[0-9a-f]{64}$ ]] || GIT_SECRET=$(openssl rand -hex 32)

	create_git_data_dir
	if ! (with_git_conf_lock add_git_conf); then
		echo "$(date "+%F %T") skipping git deployment of $domain: git configuration is locked"
		return 0
	fi
	if ! restore_git_key "$src/git.key"; then
		echo "$(date "+%F %T") deploy key of $domain could not be restored, add the new one to the repository"
		(create_git_key "$domain")
	fi

	# Only complete lines in the format of add_git_history
	history="$USER_DATA/git/$domain.history"
	if [ -f "$src/git.history" ] && [ ! -L "$src/git.history" ]; then
		LC_ALL=C tr -d '\000-\011\013-\037\177' < "$src/git.history" | iconv -c -f UTF-8 -t UTF-8 \
			| grep -E "^COMMIT='([0-9a-f]{40,64})?' SUBJECT='[^']*' TYPE='(deploy|rollback)' RESULT='(success|failed)' TIME='[0-9:]{8}' DATE='[0-9-]{10}'$" \
			| tail -n "$GIT_HISTORY_LIMIT" > "$history"
		chmod 660 "$history"
	fi
	echo "$(date "+%F %T") git deployment of $domain restored ($GIT_REPO, branch $GIT_BRANCH, $GIT_MODE)"
}
