#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - Web Domain Directives Function Library             #
#                                                                           #
#===========================================================================#

# Additional directives that an admin adds to a web domain. The content is kept
# in $HOMEDIR/$user/conf/web/$domain/directives, one file per level:
#   nginx_http    outside of server {}, loaded once per domain
#   nginx_server  inside server {}, for HTTP and HTTPS
#   apache        inside <VirtualHost>, for HTTP and HTTPS
# It is only used through symlinks that the web servers already include,
# so it works with every template. Without the symlinks it is kept but inactive,
# the file "error" then holds the reason.
#
# The functions use $user and $domain.

DIRECTIVES_FIELDS='nginx_http nginx_server apache'

directives_path() {
	echo "$HOMEDIR/$user/conf/web/$domain/directives"
}

# The fields of the web servers that serve the domain ($PROXY of the domain has
# to be loaded). Without the proxy a domain does not go through nginx.
directives_fields() {
	if [ "$WEB_SYSTEM" = 'nginx' ] || { [ "$PROXY_SYSTEM" = 'nginx' ] && [ -n "$PROXY" ]; }; then
		echo 'nginx_http nginx_server'
	fi
	if [ "$WEB_SYSTEM" = 'apache2' ]; then
		echo 'apache'
	fi
}

# Only one change at a time: the test covers the configuration of all domains.
# Fails after a minute, commands that did not depend on directives before go on
# without the lock. Start long running commands with 9>&-, they would keep it.
directives_lock() {
	mkdir -p "$HESTIA/data/queue"
	exec 9> "$HESTIA/data/queue/directives.lock"
	flock -w 60 9
}

# Copy the content of file $1 to $2, an empty $1 stands for no content.
# Everybody can write to /tmp and the path may point to another file at any time:
# open it once, check the open file and only read from that (see
# v-change-web-domain-app-env).
read_directives_file() {
	local src="$1" dst="$2" fd fd_path
	if [ -n "$src" ]; then
		if ! [[ "$src" =~ ^/tmp/[^/]+$ ]] || [ -L "$src" ] || [ ! -f "$src" ]; then
			check_result "$E_INVALID" "$src must be a regular file in /tmp"
		fi
		if ! { exec {fd}< "$src"; } 2> /dev/null; then
			check_result "$E_NOTEXIST" "unable to open $src"
		fi
		fd_path="/proc/$$/fd/$fd"
		if [ "$(readlink "$fd_path")" != "$src" ] \
			|| ! [[ "$(stat -L -c '%U:%h:%F' "$fd_path")" =~ ^(root|hestiaweb):1:regular ]]; then
			check_result "$E_FORBIDEN" "$src must be a regular file of root or hestiaweb"
		fi
		sed 's/\r$//' <&"$fd" > "$dst"
		check_result $? "unable to write $dst" "$E_DISK"
		exec {fd}<&-
	fi
	# Only white space is no content either
	if ! grep -qs '[^[:space:]]' "$dst"; then
		: > "$dst"
	fi
}

# Create the symlink $2 of field $1, or remove it if the field is not active. A
# suspended domain only shows its suspended page, but nginx_http stays: another
# domain must not take over the names it defines.
link_directives_field() {
	local dir
	dir=$(directives_path)
	if [ -s "$dir/$1" ] && [ ! -e "$dir/error" ] \
		&& { [ "$1" = 'nginx_http' ] || [ "$SUSPENDED" != 'yes' ]; }; then
		ln -sf "$dir/$1" "$2"
	else
		rm -f "$2"
	fi
}

# Create the symlinks of the fields with content and remove the others. A broken
# symlink would keep nginx from reloading: call it before a file is removed.
link_web_directives() {
	local conf="$HOMEDIR/$user/conf/web/$domain"
	if [ "$WEB_SYSTEM" = 'nginx' ] || [ "$PROXY_SYSTEM" = 'nginx' ]; then
		# No domain can have a "_" in its name and take over the symlink
		link_directives_field nginx_http "/etc/nginx/conf.d/domains/$domain.http_directives.conf"
		link_directives_field nginx_server "$conf/nginx.conf_directives"
		link_directives_field nginx_server "$conf/nginx.ssl.conf_directives"
	fi
	if [ "$WEB_SYSTEM" = 'apache2' ]; then
		link_directives_field apache "$conf/$WEB_SYSTEM.conf_directives"
		link_directives_field apache "$conf/$WEB_SYSTEM.ssl.conf_directives"
	fi
}

# Remove the folder if no field has content
remove_empty_directives() {
	local dir
	dir=$(directives_path)
	if [ -z "$(find "$dir" -type f -size +0 ! -name error)" ]; then
		rm -rf "$dir"
	fi
}

# Other domains may use what the nginx_http field of a domain defines (a zone, a
# variable) and nginx does not start without it. Test the configuration without
# $domain, in a copy: the one in use is not changed.
is_nginx_http_in_use() (
	domains=/etc/nginx/conf.d/domains
	# Without a valid configuration there is nothing to compare with
	[ -L "$domains/$domain.http_directives.conf" ] && nginx -t > /dev/null 2>&1 || exit 1
	# Next to nginx.conf, relative includes depend on its folder
	copy=$(mktemp -d /etc/nginx/directives.XXXXXX) || exit 1
	trap 'rm -rf "$copy" "$copy.conf"' EXIT
	cp -P "$domains"/*.conf "$copy/"
	rm -f "$copy/$domain.conf" "$copy/$domain.ssl.conf" "$copy/$domain.http_directives.conf"
	sed "s|conf\.d/domains/|${copy##*/}/|" /etc/nginx/nginx.conf > "$copy.conf"
	! nginx -t -c "$copy.conf" > /dev/null 2>&1
)

# Delete all fields except the ones in $1. The configuration of the domain that
# used them has to be gone.
delete_web_directives() (
	dir=$(directives_path)
	[ -d "$dir" ] || exit 0
	directives_lock
	for field in $DIRECTIVES_FIELDS; do
		# Empty instead of removed, a symlink still points to it
		[[ " ${1//$'\n'/ } " == *" $field "* ]] || : > "$dir/$field"
	done
	link_web_directives
	remove_empty_directives
	deactivate_dependent_directives
)

# Other domains may use what the nginx_http field of $domain defined (a zone, a
# variable). Deactivate their directives if nginx does not start without it.
deactivate_dependent_directives() (
	errors=$(nginx -t 2>&1) && exit 0
	# See verify_web_directives
	[[ "$errors" != *'host not found'* ]] || exit 0
	reason="they need directives of $domain, which have been deleted: $errors"
	off=() works=''
	for dir in "$HOMEDIR"/*/conf/web/*/directives; do
		[ -d "$dir" ] && [ ! -e "$dir/error" ] || continue
		name=${dir#"$HOMEDIR"/}
		select_web_domain "${name%%/*}" "$(basename "${dir%/directives}")"
		echo "$reason" > "$dir/error"
		link_web_directives
		off+=("$user $domain")
		nginx -t > /dev/null 2>&1 && works='yes' && break
	done
	# Activate all that work, again if one did: they may need each other. Without
	# a configuration that works the directives are not the reason.
	retry='yes'
	while [ -n "$retry" ]; do
		retry=''
		for i in "${!off[@]}"; do
			# shellcheck disable=SC2086 # user and domain
			select_web_domain ${off[$i]}
			rm -f "$(directives_path)/error"
			link_web_directives
			if [ -z "$works" ] || nginx -t > /dev/null 2>&1; then
				unset "off[$i]"
				retry='yes'
			else
				echo "$reason" > "$(directives_path)/error"
				link_web_directives
			fi
		done
	done
	for name in "${off[@]}"; do
		# shellcheck disable=SC2086 # user and domain
		select_web_domain $name
		deactivate_web_directives "$reason"
	done
)

# Let the functions work with domain $2 of user $1
select_web_domain() {
	user=$1 domain=$2
	USER_DATA="$HESTIA/data/users/$user"
	SUSPENDED=$(get_object_value 'web' 'DOMAIN' "$domain" '$SUSPENDED')
}

# Move the directives to domain $2 of user $1. The nginx_http field stays active,
# other domains may need it. The rebuild of that domain activates the rest.
move_web_directives() (
	dir=$(directives_path)
	[ -d "$dir" ] || exit 0
	directives_lock
	mkdir -p "$HOMEDIR/$1/conf/web/$2"
	rm -rf "$HOMEDIR/$1/conf/web/$2/directives"
	if ! mv -T "$dir" "$HOMEDIR/$1/conf/web/$2/directives"; then
		deactivate_web_directives "unable to move them to $2 of user $1, they are still in $dir"
		exit 1
	fi
	link_web_directives
	user=$1 domain=$2
	link_web_directives
)

# Test the nginx configuration on disk and print the errors. $1 is the previous
# content of the nginx_http field.
test_nginx_directives() {
	local dump errors result
	dump=$(mktemp)
	errors=$(nginx -T 2>&1 > "$dump")
	result=$?
	if [ "$result" -eq 0 ]; then
		errors=$("$HESTIA_PHP" "$HESTIA/func/internal/nginx_directives.php" \
			"$dump" "/etc/nginx/conf.d/domains/$domain.http_directives.conf" "$1" 2>&1)
		result=$?
	fi
	rm -f "$dump"
	[ "$result" -eq 0 ] || echo "$errors"
	return "$result"
}

# Test the configuration of all installed web servers and print the errors. $1 is
# the previous content of the nginx_http field.
test_web_directives() {
	if [ "$WEB_SYSTEM" = 'nginx' ] || [ "$PROXY_SYSTEM" = 'nginx' ]; then
		test_nginx_directives "$1" || return 1
	fi
	if [ "$WEB_SYSTEM" = 'apache2' ]; then
		local errors
		errors=$(apache2ctl configtest 2>&1) || { echo "$errors" && return 1; }
	fi
}

# Keep the directives but do not use them, $1 is the reason
deactivate_web_directives() {
	echo "$1" > "$(directives_path)/error"
	link_web_directives
	echo "Warning: the additional directives of $domain are inactive: $1"
	"$BIN/v-add-user-notification" "$ROOT_USER" "Additional directives of $domain are inactive" \
		"<p>They are kept, but the web server does not use them. The advanced options of the web domain (user $user) show the reason. Review them there, select that you have reviewed them and save.</p>" 9>&-
}

# Test the directives after another setting of the domain has changed. If they
# keep the web servers from working the domain goes on without them. $1 is "new"
# if they were not in use before.
verify_web_directives() (
	dir=$(directives_path)
	[ -d "$dir" ] || exit 0
	directives_lock || exit 0
	[ ! -e "$dir/error" ] || exit 0
	errors=$(test_web_directives) && exit 0
	# A name that can not be resolved may work again in a moment. Until then the
	# web server goes on with the configuration that it has loaded.
	if [ "$1" != 'new' ] && [[ "$errors" == *'host not found'* ]]; then
		echo "Warning: nginx does not accept changes until this is solved: $errors"
		exit 0
	fi
	echo "$errors" > "$dir/error"
	link_web_directives
	if test_web_directives > /dev/null; then
		deactivate_web_directives "$errors"
	else
		# It fails without them too, so they are not the reason
		rm -f "$dir/error"
		link_web_directives
	fi
)

# Restore the directives from folder $1 of a backup, which may come from another
# server or have been changed. nginx_http affects all domains of the server: if
# it is not the one that is in use the admin has to review and save it.
restore_web_directives() (
	[ -d "$1" ] && [ ! -L "$1" ] || exit 0
	if ! directives_lock; then
		echo "Warning: additional directives of $domain not restored, another change is in progress"
		exit 0
	fi
	dir=$(directives_path)
	used=" $(directives_fields | xargs) "
	reason=''
	new=$(mktemp -d)
	trap 'rm -rf "$new"' EXIT
	[ ! -e "$1/error" ] || reason='they were inactive when the backup was made'
	for field in $DIRECTIVES_FIELDS; do
		: > "$new/$field"
		if [ ! -s "$1/$field" ] || [ ! -f "$1/$field" ] || [ -L "$1/$field" ]; then
			continue
		fi
		if [[ "$used" != *" $field "* ]]; then
			echo "Warning: $field directives not restored, $domain is not served by ${field%%_*}"
		elif grep -q 'fastcgi_pass' "$1/$field"; then
			# Do not allow to run php under a different user
			reason="the $field directives of the backup use fastcgi_pass and were not restored"
		else
			cat "$1/$field" > "$new/$field"
		fi
	done
	if [ -s "$new/nginx_http" ] && [ -z "$reason" ] \
		&& { [ -e "$dir/error" ] || ! cmp -s "$new/nginx_http" "$dir/nginx_http"; }; then
		reason='the nginx http level of the backup is not the one in use on this server'
	fi
	if { [ -n "$reason" ] || ! cmp -s "$new/nginx_http" "$dir/nginx_http"; } \
		&& is_nginx_http_in_use; then
		echo "Warning: additional directives of $domain not restored, other web domains use the current ones"
		exit 0
	fi

	mkdir -p -m 700 "$dir"
	for field in $DIRECTIVES_FIELDS; do
		cat "$new/$field" > "$dir/$field"
	done
	if [ -n "$reason" ]; then
		deactivate_web_directives "$reason"
	else
		rm -f "$dir/error"
		link_web_directives
	fi
	remove_empty_directives
	exec 9>&-
	verify_web_directives new
)
