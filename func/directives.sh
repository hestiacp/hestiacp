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
# It is only used through symlinks that the nginx configuration already includes,
# so it works with every template. Without the symlinks it is kept but inactive,
# the file "error" then holds the reason.
#
# The functions use $user and $domain.

# shellcheck disable=SC2034 # used by v-change-web-domain-directives
DIRECTIVES_FIELDS='nginx_http nginx_server'

directives_path() {
	echo "$HOMEDIR/$user/conf/web/$domain/directives"
}

# nginx serves the domain, directly or as proxy ($PROXY of the domain is loaded)
directives_use_nginx() {
	[ "$WEB_SYSTEM" = 'nginx' ] || { [ "$PROXY_SYSTEM" = 'nginx' ] && [ -n "$PROXY" ]; }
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

# Create the symlinks of the fields with content and remove the others. A broken
# symlink would keep nginx from reloading: call it before a file is removed.
link_web_directives() {
	local dir field link
	dir=$(directives_path)
	while read -r field link; do
		if [ -s "$dir/$field" ] && [ ! -e "$dir/error" ]; then
			ln -sf "$dir/$field" "$link"
		else
			rm -f "$link"
		fi
	done <<- EOL
		nginx_http /etc/nginx/conf.d/domains/$domain.http.conf
		nginx_server ${dir%/*}/nginx.conf_directives
		nginx_server ${dir%/*}/nginx.ssl.conf_directives
	EOL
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
			"$dump" "/etc/nginx/conf.d/domains/$domain.http.conf" "$1" 2>&1)
		result=$?
	fi
	rm -f "$dump"
	[ "$result" -eq 0 ] || echo "$errors"
	return "$result"
}
