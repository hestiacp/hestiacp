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
# Start long running commands with 9>&-, they would keep the lock.
directives_lock() {
	mkdir -p "$HESTIA/data/queue"
	exec 9> "$HESTIA/data/queue/directives.lock"
	flock -w 60 9 || check_result "$E_INUSE" "another change of web domain directives is in progress"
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

# Create the symlink $2 of field $1, or remove it if the field is not active
link_directives_field() {
	local dir
	dir=$(directives_path)
	if [ -s "$dir/$1" ] && [ ! -e "$dir/error" ]; then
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

# Delete the fields of web servers that do not serve the domain anymore. The
# panel does not show them, so nothing may be left there.
delete_unused_directives() {
	local dir field used
	dir=$(directives_path)
	[ -d "$dir" ] || return 0
	used=" $(directives_fields | xargs) "
	for field in $DIRECTIVES_FIELDS; do
		# Empty instead of removed, a symlink still points to it
		[[ "$used" == *" $field "* ]] || : > "$dir/$field"
	done
	link_web_directives
	remove_empty_directives
}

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
