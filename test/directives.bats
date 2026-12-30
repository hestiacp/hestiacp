#!/usr/bin/env bats

# Additional nginx and Apache directives of web domains (v-*-web-domain-directives).
# Runs on nginx + Apache and on nginx-only installs.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
	. /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'

function setup() {
	user=dirbats-5285
	domain=directives-5285.hestiacp.com
	domain2=directives2-5285.hestiacp.com
	source $HESTIA/func/main.sh
	source $HESTIA/conf/hestia.conf
	source $HESTIA/func/ip.sh
	ip=$(v-list-sys-ips plain | head -n1 | cut -f1)
	conf=$HOMEDIR/$user/conf/web/$domain
	link=/etc/nginx/conf.d/domains/$domain.http_directives.conf
	http=/tmp/directives-5285.http
	server=/tmp/directives-5285.server
	apache=/tmp/directives-5285.apache
	rm -f $http $server $apache
}

function teardown() {
	rm -f $http $server $apache
}

# Status code and redirect of path $2 of domain $1
function request() {
	curl -s -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' --resolve "$1:80:$ip" "http://$1$2"
}

# The reload is not instant: wait until path $2 of domain $1 answers $3
function assert_request() {
	for _ in $(seq 1 50); do
		[[ "$(request "$1" "$2")" == $3 ]] && return 0
		sleep 0.1
	done
	fail "$1$2 answers '$(request "$1" "$2")' instead of '$3'"
}

# Everything that a rejected change has to leave alone
function state() {
	# Without the disk usage, zfs updates it later
	ls -lR --time-style=+ "$conf/directives" "$conf" /etc/nginx/conf.d/domains | grep -v '^total'
	cat "$conf/directives/"*
}

@test "DIRECTIVES: Setup user and web domains" {
	run v-add-user $user "$(generate_password)" $user@hestiacp.com default
	assert_success
	run v-add-web-domain $user $domain
	assert_success
	run v-add-web-domain $user $domain2
	assert_success
}

@test "DIRECTIVES: No directives" {
	run v-list-web-domain-directives $user $domain json
	assert_success
	assert_equal "$(jq -r ".\"$domain\" | .NGINX_HTTP + .NGINX_SERVER + .APACHE + .ERROR" <<< "$output")" ""
	run v-change-web-domain-directives $user $domain '' '' ''
	assert_success
	assert_not_exist $conf/directives
}

@test "DIRECTIVES: Server level only" {
	printf 'location = /probe {\r\n\treturn 418;\r\n}' > $server
	run v-change-web-domain-directives $user $domain '' $server ''
	assert_success
	refute_output
	assert_request $domain /probe '418 '
	assert_not_exist $link
	assert_link_exist $conf/nginx.conf_directives
	# Hidden from the user of the site
	assert_equal "$(stat -c '%U:%G:%a' $conf/directives)" 'root:root:700'
	run runuser -u $user -- cat $conf/directives/nginx_server
	assert_failure
}

@test "DIRECTIVES: Both levels with a map file made by hand" {
	echo '/old-page /new-page;' > $conf/redirects_301.map
	cat > $http <<- END
		map \$uri \$redirect_5285 {
			~^/mobile/product/[0-9]+-(.*)\$ /p/\$1.html;
			include $conf/redirects_301.map;
		}
	END
	echo 'if ($redirect_5285) { rewrite ^ $redirect_5285 permanent; }' > $server
	run v-change-web-domain-directives $user $domain $http $server ''
	assert_success
	assert_request $domain /old-page "301 http://$domain/new-page"
	assert_request $domain /mobile/product/12-shoe "301 http://$domain/p/shoe.html"
	assert_request $domain /probe '404 '
	run v-list-web-domain-directives $user $domain json
	assert_success
	assert_equal "$(jq -r ".\"$domain\".NGINX_HTTP" <<< "$output")" "$(cat $http)"
}

@test "DIRECTIVES: Another domain can not take over the configuration" {
	run v-add-web-domain $user $domain.http
	assert_success
	assert_link_exist $link
	run nginx -t
	assert_success
	assert_request $domain /old-page "301 http://$domain/new-page"
	run v-delete-web-domain $user $domain.http
	assert_success
	assert_link_exist $link
}

@test "DIRECTIVES: Rejected changes leave everything as it was" {
	state > $BATS_TEST_TMPDIR/before
	# HTTP level, server level valid
	echo 'map $uri $broken {' > $http
	echo 'location = /probe { return 418; }' > $server
	run v-change-web-domain-directives $user $domain $http $server ''
	assert_failure $E_INVALID
	assert_output --partial "$domain.http_directives.conf"
	# Server level, HTTP level valid
	echo 'map $uri $valid_5285 { default 0; }' > $http
	echo 'not_a_directive on;' > $server
	run v-change-web-domain-directives $user $domain $http $server ''
	assert_failure $E_INVALID
	assert_output --partial 'unknown directive "not_a_directive"'
	# Missing file
	echo "map \$uri \$valid_5285 { include $conf/missing.map; }" > $http
	run v-change-web-domain-directives $user $domain $http '' ''
	assert_failure $E_INVALID
	assert_output --partial 'missing.map'
	# map is not allowed at server level
	run v-change-web-domain-directives $user $domain '' $http ''
	assert_failure $E_INVALID
	assert_output --partial 'directive is not allowed here'

	state > $BATS_TEST_TMPDIR/after
	run diff $BATS_TEST_TMPDIR/before $BATS_TEST_TMPDIR/after
	assert_success
	run nginx -t
	assert_success
	assert_request $domain /old-page "301 http://$domain/new-page"
}

@test "DIRECTIVES: Variables that are already defined" {
	echo 'map $uri $Redirect_5285 { default 0; }' > $http
	run v-change-web-domain-directives $user $domain2 $http '' ''
	assert_failure $E_INVALID
	assert_output --partial "variable \$redirect_5285 is already defined in $link"
	echo 'map $uri $no_cache { default 0; }' > $http
	run v-change-web-domain-directives $user $domain2 $http '' ''
	assert_failure $E_INVALID
	assert_output --partial 'variable $no_cache is already defined in /etc/nginx/nginx.conf'
	assert_not_exist /etc/nginx/conf.d/domains/$domain2.http_directives.conf
	assert_not_exist $HOMEDIR/$user/conf/web/$domain2/directives
}

@test "DIRECTIVES: Zone with another key" {
	echo 'limit_req_zone $binary_remote_addr zone=bats5285:1m rate=50r/s;' > $http
	run v-change-web-domain-directives $user $domain2 $http '' ''
	assert_success
	echo 'limit_req_zone $uri zone=bats5285:1m rate=50r/s;' > $http
	run v-change-web-domain-directives $user $domain2 $http '' ''
	assert_failure $E_INVALID
	assert_output --partial 'zone bats5285 is in use'
	echo 'limit_req_zone $uri zone=bats5285b:1m rate=50r/s;' > $http
	run v-change-web-domain-directives $user $domain2 $http '' ''
	assert_success
}

@test "DIRECTIVES: Input files" {
	echo '# test' > $server
	chown $user $server
	run v-change-web-domain-directives $user $domain '' $server ''
	assert_failure $E_FORBIDEN
	rm -f $server
	ln -s /etc/shadow $server
	run v-change-web-domain-directives $user $domain '' $server ''
	assert_failure $E_INVALID
	run v-change-web-domain-directives $user $domain '' /etc/hostname ''
	assert_failure $E_INVALID
	run v-change-web-domain-directives $user $domain '' /tmp/directives-5285.missing ''
	assert_failure $E_INVALID
	assert_request $domain /old-page "301 http://$domain/new-page"
}

@test "DIRECTIVES: Changes at the same time" {
	local i status pids=()
	for i in 1 2 3 4 5 6; do
		# Every other one is wrong and has to roll back
		echo "location = /probe { return 41$i; }" > $server.$i
		[ $((i % 2)) -eq 0 ] && echo 'wrong' >> $server.$i
		v-change-web-domain-directives $user $domain2 '' $server.$i '' 3>&- > /dev/null &
		pids+=($!)
	done
	for i in 1 2 3 4 5 6; do
		status=0
		wait "${pids[$((i - 1))]}" || status=$?
		assert_equal $status $((i % 2 ? 0 : E_INVALID))
	done
	rm -f $server.*
	run nginx -t
	assert_success
	run grep -c wrong $HOMEDIR/$user/conf/web/$domain2/directives/nginx_server
	assert_output 0
	assert_request $domain2 /probe '41[135] '
	# No temporary folders left
	assert_equal "$(ls -d $HOMEDIR/$user/conf/web/$domain2/directives*)" "$HOMEDIR/$user/conf/web/$domain2/directives"
}

@test "DIRECTIVES: Domain that changes while waiting for the lock" {
	local pid status=0 web_conf=$HESTIA/data/users/$user/web.conf
	echo 'location = /probe { return 410; }' > $server
	exec 8> $HESTIA/data/queue/directives.lock
	flock 8
	v-change-web-domain-directives $user $domain2 '' $server '' 3>&- 8>&- > /dev/null &
	pid=$!
	sleep 2
	sed -i "/DOMAIN='$domain2'/s/SUSPENDED='no'/SUSPENDED='yes'/" $web_conf
	exec 8>&-
	wait $pid || status=$?
	sed -i "/DOMAIN='$domain2'/s/SUSPENDED='yes'/SUSPENDED='no'/" $web_conf
	assert_equal $status $E_SUSPENDED
}

@test "DIRECTIVES: Apache is not used on nginx-only installs" {
	[ "$WEB_SYSTEM" = 'nginx' ] || skip "Apache is installed"
	echo 'Header set X-Test 1' > $apache
	run v-change-web-domain-directives $user $domain '' '' $apache
	assert_failure $E_DISABLED
	assert_output --partial "$domain is not served by apache"
	assert_file_exist $conf/directives/nginx_http
}

@test "DIRECTIVES: Apache with nginx as proxy" {
	[ "$WEB_SYSTEM" = 'apache2' ] || skip "Apache is not installed"
	echo '/apache-old /apache-new' > $conf/redirects.txt
	cat > $apache <<- END
		RewriteEngine On
		RewriteMap redirects "txt:$conf/redirects.txt"
		RewriteCond \${redirects:%{REQUEST_URI}} ^(.+)\$
		RewriteRule ^ %1 [R=301,L]
	END
	echo 'location = /probe { return 418; }' > $server
	run v-change-web-domain-directives $user $domain2 '' $server $apache
	assert_success
	assert_request $domain2 /probe '418 '
	assert_request $domain2 /apache-old "301 http://$domain2*/apache-new"
	run v-list-web-domain-directives $user $domain2 json
	assert_equal "$(jq -r ".\"$domain2\".APACHE" <<< "$output")" "$(cat $apache)"

	# The name of a RewriteMap is local to the domain
	echo '/apache-old /other' > $conf/redirects2.txt
	sed -i 's/redirects.txt/redirects2.txt/' $apache
	run v-list-web-domain-directives $user $domain json
	jq -j ".\"$domain\".NGINX_HTTP" <<< "$output" > $http
	jq -j ".\"$domain\".NGINX_SERVER" <<< "$output" > $server
	run v-change-web-domain-directives $user $domain $http $server $apache
	assert_success
	assert_request $domain /apache-old "301 http://$domain*/other"
	assert_request $domain2 /apache-old "301 http://$domain2*/apache-new"
	assert_request $domain /old-page "301 http://$domain/new-page"
}

@test "DIRECTIVES: An Apache error does not change nginx either" {
	[ "$WEB_SYSTEM" = 'apache2' ] || skip "Apache is not installed"
	state > $BATS_TEST_TMPDIR/before
	echo 'location = /probe { return 410; }' > $server
	echo 'NotADirective on' > $apache
	run v-change-web-domain-directives $user $domain '' $server $apache
	assert_failure $E_INVALID
	assert_output --partial "Invalid command 'NotADirective'"
	state > $BATS_TEST_TMPDIR/after
	run diff $BATS_TEST_TMPDIR/before $BATS_TEST_TMPDIR/after
	assert_success
	run apache2ctl configtest
	assert_success
	assert_request $domain /old-page "301 http://$domain/new-page"
	assert_request $domain /apache-old "301 http://$domain*/other"
}

@test "DIRECTIVES: Domain without proxy" {
	[ "$WEB_SYSTEM" = 'apache2' ] || skip "Apache is not installed"
	run v-delete-web-domain-proxy $user $domain
	assert_success
	# The directives of nginx are gone, the ones of Apache stay
	assert_link_not_exist $link
	run cat $conf/directives/nginx_http $conf/directives/nginx_server
	refute_output
	assert_file_not_empty $conf/directives/apache
	echo 'location = /probe { return 410; }' > $server
	run v-change-web-domain-directives $user $domain '' $server ''
	assert_failure $E_DISABLED
	assert_output --partial "$domain is not served by nginx"
	echo 'Redirect 410 /apache-gone' > $apache
	run v-change-web-domain-directives $user $domain '' '' $apache
	assert_success
	assert_request $domain /apache-gone '410 '
	# Nothing comes back with the proxy
	run v-add-web-domain-proxy $user $domain
	assert_success
	assert_request $domain /old-page '404 '
	assert_request $domain /apache-gone '410 '
}

@test "DIRECTIVES: Remove the directives" {
	run v-change-web-domain-directives $user $domain '' '' ''
	assert_success
	assert_not_exist $conf/directives
	assert_not_exist $link
	run find $conf -name '*_directives'
	refute_output
	assert_request $domain /old-page '404 '
	assert_file_exist $conf/redirects_301.map
}

@test "DIRECTIVES: Delete user" {
	v-change-web-domain-directives $user $domain2 '' '' ''
	run v-delete-user $user
	assert_success
	run nginx -t
	assert_success
}
