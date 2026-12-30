#!/usr/bin/env bats

# Web domain applications (v-*-web-domain-app). Runs on nginx + Apache and
# on nginx-only installs. Uses the "custom" and "python" runtimes so that no
# Node.js download is needed.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
	. /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'

function setup() {
	user=appbats-5285
	domain=app-5285.hestiacp.com
	domain2=app2-5285.hestiacp.com
	unit="hestia-app-${user}_${domain}.service"
	source $HESTIA/func/main.sh
	source $HESTIA/conf/hestia.conf
	source $HESTIA/func/ip.sh
	ip=$(v-list-sys-ips plain | head -n1 | cut -f1)
	appdir=$HOMEDIR/$user/web/$domain/app
}

# Request the domain through nginx
function request() {
	curl -s -m 10 --resolve "$1:80:$ip" "http://$1/"
}

# Wait until unit $1 runs with another PID than $2
function wait_for_restart() {
	for _ in $(seq 1 50); do
		[ "$(systemctl show -p MainPID --value $1)" != "$2" ] && return 0
		sleep 0.2
	done
	return 1
}

function wait_for_app() {
	for _ in $(seq 1 50); do
		[ -n "$(request "$1")" ] && return 0
		sleep 0.2
	done
	return 1
}

@test "APP: Setup user and web domains" {
	run v-add-user $user "$(generate_password)" $user@hestiacp.com default
	assert_success
	run v-add-web-domain $user $domain
	assert_success
	run v-add-web-domain $user $domain2
	assert_success
}

@test "APP: Add custom app" {
	run v-add-web-domain-app $user $domain custom system 'exec python3 -m http.server "$PORT" --bind "$HOST"'
	assert_success
	refute_output
	assert_dir_exist "$appdir"
	assert_file_exist "/etc/systemd/system/$unit"
}

@test "APP: Add app (duplicate)" {
	run v-add-web-domain-app $user $domain custom system 'true'
	assert_failure $E_EXISTS
}

@test "APP: Reject invalid runtime, folder and command" {
	run v-add-web-domain-app $user $domain2 ruby system 'ruby app.rb'
	assert_failure $E_INVALID
	run v-add-web-domain-app $user $domain2 custom system 'true' '../../etc'
	assert_failure $E_INVALID
	run v-add-web-domain-app $user $domain2 custom system 'true' 'public_html'
	assert_failure $E_INVALID
	run v-add-web-domain-app $user $domain2 custom system $'true\nExecStartPre=/bin/false'
	assert_failure $E_INVALID
	run v-add-web-domain-app $user $domain2 python system ''
	assert_failure $E_ARGS
}

@test "APP: Symlinked app folder is refused" {
	# The owner must not be able to point root at another directory
	mode=$(stat -c %a /etc)
	ln -s /etc "$HOMEDIR/$user/web/$domain2/linked"
	chown -h $user:$user "$HOMEDIR/$user/web/$domain2/linked"
	run v-add-web-domain-app $user $domain2 custom system 'true' linked
	assert_failure $E_FORBIDEN
	run stat -c %a /etc
	assert_output "$mode"
	run v-list-web-domain-app $user $domain2
	assert_failure $E_NOTEXIST
	rm -f "$HOMEDIR/$user/web/$domain2/linked"
}

@test "APP: App template can't be selected without an app" {
	if [ -n "$PROXY_SYSTEM" ]; then
		run v-change-web-domain-proxy-tpl $user $domain2 app
	else
		run v-change-web-domain-tpl $user $domain2 app
	fi
	assert_failure $E_INVALID
}

@test "APP: Start app and serve the domain through nginx" {
	echo "hestia-app-proof" | runuser -u $user -- tee $appdir/index.html > /dev/null
	run v-start-web-domain-app $user $domain
	assert_success
	refute_output
	run systemctl is-active $unit
	assert_output 'active'
	wait_for_app $domain
	run request $domain
	assert_output 'hestia-app-proof'

	# Proxied through an upstream with keepalive
	assert_file_contains "$HOMEDIR/$user/conf/web/$domain/nginx.conf" "upstream hestia_app_$domain {"
	assert_file_contains "$HOMEDIR/$user/conf/web/$domain/nginx.conf" "keepalive 32;"
	assert_file_contains "$HOMEDIR/$user/conf/web/$domain/nginx.conf" "proxy_pass         http://hestia_app_$domain;"
}

@test "APP: App runs as the domain owner" {
	pid=$(systemctl show -p MainPID --value $unit)
	run stat -c %U /proc/$pid
	assert_output "$user"
}

@test "APP: App shares the limits of its owner" {
	uid=$(id -u $user)
	run systemctl show -p ControlGroup --value $unit
	assert_output --partial "/user-$uid.slice/user-$uid-hestiaapps.slice/$unit"
}

@test "APP: Port is not used for outgoing connections" {
	port=$(grep "^DOMAIN='$domain' " $HESTIA/data/users/$user/app.conf | grep -o " PORT='[0-9]*'" | tr -dc '0-9')
	[ "$port" -ge 30000 ]
	[ "$port" -lt 32768 ]
}

@test "APP: Port range has to stay outside the local port range" {
	read -r local_min local_max < /proc/sys/net/ipv4/ip_local_port_range
	run env APP_PORT_MIN=$((local_min - 10)) APP_PORT_MAX=$((local_min + 10)) \
		v-add-web-domain-app $user $domain2 custom system 'true'
	assert_failure $E_INVALID
	assert_output --partial 'ip_local_port_range'
	run env APP_PORT_MIN=31000 APP_PORT_MAX=30000 \
		v-add-web-domain-app $user $domain2 custom system 'true'
	assert_failure $E_INVALID
	run env APP_PORT_MIN=80 APP_PORT_MAX=1100 \
		v-add-web-domain-app $user $domain2 custom system 'true'
	assert_failure $E_INVALID
	run v-list-web-domain-apps $user plain
	refute_output --partial "$domain2"
}

@test "APP: Another user can't take over the port" {
	port=$(grep "^DOMAIN='$domain' " $HESTIA/data/users/$user/app.conf | grep -o " PORT='[0-9]*'" | tr -dc '0-9')
	run nft list table inet hestia_apps
	assert_success
	run systemctl is-enabled hestia-app-ports.service
	assert_output 'enabled'

	run v-stop-web-domain-app $user $domain
	assert_success
	mkdir -p $BATS_TEST_TMPDIR/www
	echo "taken-over" > $BATS_TEST_TMPDIR/www/index.html
	# $1: user that listens on the port, prints what a visitor of the app gets
	answer() {
		cp -r $BATS_TEST_TMPDIR/www /tmp/app-5285-www
		chmod -R a+rX /tmp/app-5285-www
		runuser -u $1 -- python3 -m http.server $port --bind 127.0.0.1 --directory /tmp/app-5285-www > /dev/null 2>&1 3>&- &
		for _ in $(seq 1 50); do
			ss -Htln "sport = :$port" | grep -q . && break
			sleep 0.1
		done
		ss -Htln "sport = :$port" | grep -q . && echo "listening"
		curl -s -m 2 "http://127.0.0.1:$port/" || true
		pkill -f "http.server $port --bind 127.0.0.1 --directory /tmp/app-5285-www" || true
		wait
		rm -rf /tmp/app-5285-www
	}
	run answer nobody
	assert_output 'listening'
	# The owner can, so it is the rule that stops the other user
	run answer $user
	assert_output $'listening\ntaken-over'

	run v-start-web-domain-app $user $domain
	assert_success
	wait_for_app $domain
	run request $domain
	assert_output 'hestia-app-proof'
}

@test "APP: Port can't be reached from another host" {
	port=$(grep "^DOMAIN='$domain' " $HESTIA/data/users/$user/app.conf | grep -o " PORT='[0-9]*'" | tr -dc '0-9')
	run v-change-web-domain-app $user $domain custom system 'exec python3 -m http.server "$PORT" --bind 0.0.0.0'
	assert_success
	wait_for_app $domain

	# A network namespace is the other host. The firewall accepts the port, so
	# that only the rules of the apps can stop the connection.
	ip netns add app5285
	ip link add app5285h type veth peer name app5285n netns app5285
	ip addr add 192.0.2.1/30 dev app5285h
	ip link set app5285h up
	ip netns exec app5285 ip addr add 192.0.2.2/30 dev app5285n
	ip netns exec app5285 ip link set app5285n up
	iptables -I INPUT -i app5285h -j ACCEPT
	run ip netns exec app5285 curl -s -m 2 "http://192.0.2.1:$port/"
	blocked=$status
	nft delete table inet hestia_apps
	run ip netns exec app5285 curl -s -m 2 "http://192.0.2.1:$port/"
	open=$output
	systemctl restart hestia-app-ports.service
	iptables -D INPUT -i app5285h -j ACCEPT
	ip link del app5285h
	ip netns del app5285

	[ "$blocked" -ne 0 ]
	assert_equal "$open" 'hestia-app-proof'
	run nft list table inet hestia_apps
	assert_success
	run request $domain
	assert_output 'hestia-app-proof'
	run v-change-web-domain-app $user $domain custom system 'exec python3 -m http.server "$PORT" --bind "$HOST"'
	assert_success
	wait_for_app $domain
}

@test "APP: List apps" {
	run v-list-web-domain-apps $user json
	assert_success
	assert_output --partial '"STATE": "active"'
	run v-list-web-domain-app $user $domain plain
	assert_success
	assert_output --partial "$domain"
	run v-list-web-domain-apps $user
	assert_success
}

@test "APP: Change environment" {
	printf '# comment\nexport GREETING="hello $HOME"\nEMPTY=\n' > /tmp/app-5285.env
	run v-change-web-domain-app-env $user $domain /tmp/app-5285.env
	assert_success
	refute_output
	run v-list-web-domain-app-env $user $domain plain
	assert_success
	assert_output "$(printf 'GREETING=hello $HOME\nEMPTY=')"
	rm -f /tmp/app-5285.env
}

@test "APP: Reject reserved and invalid environment" {
	echo 'PORT=1' > /tmp/app-5285.env
	run v-change-web-domain-app-env $user $domain /tmp/app-5285.env
	assert_failure $E_INVALID
	echo 'HOST=0.0.0.0' > /tmp/app-5285.env
	run v-change-web-domain-app-env $user $domain /tmp/app-5285.env
	assert_failure $E_INVALID
	echo 'NOT VALID=1' > /tmp/app-5285.env
	run v-change-web-domain-app-env $user $domain /tmp/app-5285.env
	assert_failure $E_INVALID
	run v-change-web-domain-app-env $user $domain /etc/hostname
	assert_failure $E_INVALID
	rm -f /tmp/app-5285.env
}

@test "APP: Environment file has to be a file of root or the panel" {
	secret=/tmp/app-5285-secret
	link=/tmp/app-5285.env
	echo 'TOP-SECRET without equals sign' > $secret
	chmod 600 $secret

	# Owned by the user
	runuser -u $user -- bash -c "echo A=1 > $link"
	run v-change-web-domain-app-env $user $domain $link
	assert_failure $E_FORBIDEN
	rm -f $link
	# Symlink and hard link to a file of root
	ln -s $secret $link
	run v-change-web-domain-app-env $user $domain $link
	assert_failure $E_INVALID
	rm -f $link
	ln $secret $link
	run v-change-web-domain-app-env $user $domain $link
	assert_failure $E_FORBIDEN
	rm -f $link

	# Errors don't show the content, and no copy is left behind
	run v-change-web-domain-app-env $user $domain $secret
	assert_failure $E_INVALID
	assert_output --partial 'line 1'
	refute_output --partial 'SECRET'
	rm -f $secret
	run bash -c "ls $HESTIA/data/users/$user/app"
	assert_output "$domain.env"
	run v-list-web-domain-app-env $user $domain plain
	assert_output --partial 'GREETING=hello $HOME'
}

@test "APP: Proxy template can't be replaced while the app exists" {
	if [ -n "$PROXY_SYSTEM" ]; then
		run v-change-web-domain-proxy-tpl $user $domain default
	else
		run v-change-web-domain-tpl $user $domain default
	fi
	assert_failure $E_INUSE
}

@test "APP: Rename is refused while the app exists" {
	run v-change-web-domain-name $user $domain renamed-5285.hestiacp.com
	assert_failure $E_INUSE
}

@test "APP: Change of owner is refused while the app exists" {
	run v-change-domain-owner $domain admin
	assert_failure $E_INUSE
	run systemctl is-active $unit
	assert_output 'active'
	run grep -c "^DOMAIN='$domain' " $HESTIA/data/users/$user/web.conf
	assert_output '1'
}

@test "APP: Two adds at the same time" {
	conf=$HESTIA/data/users/$user/app.conf
	add() {
		local rc=0
		v-add-web-domain-app $user $1 custom system 'true' > /dev/null || rc=$?
		echo $rc >> $BATS_TEST_TMPDIR/$2
	}
	# The same domain: added once
	for _ in 1 2 3 4; do add $domain2 same & done
	wait
	run bash -c "sort $BATS_TEST_TMPDIR/same | uniq -c | tr -s ' '"
	assert_output "$(printf ' 1 0\n 3 %s' $E_EXISTS)"
	run grep -c "^DOMAIN='$domain2' " $conf
	assert_output '1'
	run v-delete-web-domain-app $user $domain2
	assert_success

	# Different domains: the package limit holds and no app gets lost
	for name in a b c; do
		run v-add-web-domain $user $name.$domain2
		assert_success
	done
	user_conf=$HESTIA/data/users/$user/user.conf
	limit=$(grep "^WEB_APPS=" $user_conf)
	sed -i "s/^WEB_APPS=.*/WEB_APPS='3'/" $user_conf
	for name in a b c; do add $name.$domain2 limit & done
	wait
	sed -i "s/^WEB_APPS=.*/$limit/" $user_conf
	run bash -c "sort $BATS_TEST_TMPDIR/limit | uniq -c | tr -s ' '"
	assert_output "$(printf ' 2 0\n 1 %s' $E_LIMIT)"
	run grep -c "^DOMAIN=" $conf
	assert_output '3'
	run bash -c "grep -o \" PORT='[0-9]*'\" $conf | sort -u | wc -l"
	assert_output '3'
	run grep -c "TPL_TYPE=''" $conf
	assert_output '0'
	for name in a b c; do
		run v-delete-web-domain $user $name.$domain2
		assert_success
	done
	run grep -c "^DOMAIN=" $conf
	assert_output '1'
}

@test "APP: Crashed app is restarted" {
	pid=$(systemctl show -p MainPID --value $unit)
	kill -9 $pid
	sleep 5
	run systemctl is-active $unit
	assert_output 'active'
	wait_for_app $domain
}

@test "APP: App that keeps crashing is stopped after 5 tries" {
	crash_unit="hestia-app-${user}_${domain2}.service"
	run v-add-web-domain-app $user $domain2 custom system 'echo try >> tries.txt; exit 1'
	assert_success
	run v-start-web-domain-app $user $domain2
	assert_failure $E_RESTART
	for _ in $(seq 1 60); do
		[ "$(systemctl is-active $crash_unit)" = 'failed' ] && break
		sleep 0.5
	done
	run systemctl is-active $crash_unit
	assert_output 'failed'
	run grep -c try $HOMEDIR/$user/web/$domain2/app/tries.txt
	assert_output '5'

	# Starting it again gives it new tries
	run v-start-web-domain-app $user $domain2
	assert_failure $E_RESTART
	run systemctl is-active $crash_unit
	refute_output 'failed'
	run v-delete-web-domain-app $user $domain2
	assert_success
	rm -f $HOMEDIR/$user/web/$domain2/app/tries.txt
}

@test "APP: Owner restarts the app by touching .restart" {
	# The first touch creates the file, the second one changes it
	for _ in 1 2; do
		pid=$(systemctl show -p MainPID --value $unit)
		runuser -u $user -- touch $appdir/.restart
		wait_for_restart $unit $pid
		wait_for_app $domain
	done
	run systemctl is-active $unit
	assert_output 'active'
	wait_for_app $domain

	# Other files in the app folder do not restart the app
	pid=$(systemctl show -p MainPID --value $unit)
	runuser -u $user -- touch $appdir/cache.txt
	sleep 2
	run systemctl show -p MainPID --value $unit
	assert_output "$pid"
}

@test "APP: Suspend and unsuspend web domain" {
	run v-suspend-web-domain $user $domain
	assert_success
	run systemctl is-active $unit
	assert_output 'inactive'
	run v-unsuspend-web-domain $user $domain
	assert_success
	run systemctl is-active $unit
	assert_output 'active'
	wait_for_app $domain
	run request $domain
	assert_output 'hestia-app-proof'
}

@test "APP: Rebuild keeps the app running" {
	pid=$(systemctl show -p MainPID --value $unit)
	run v-rebuild-web-domains $user
	assert_success
	run systemctl show -p MainPID --value $unit
	assert_output "$pid"
}

@test "APP: Domain is matched literally" {
	# A dot must not match any character: a.b is not a-b
	source $HESTIA/func/app.sh
	conf=$BATS_TEST_TMPDIR/app.conf
	printf "DOMAIN='%s' PORT='%s' \n" a-b.example 30001 a.b.example 30002 > $conf
	run app_conf_line $conf a.b.example
	assert_output "DOMAIN='a.b.example' PORT='30002' "
	app_conf_delete $conf a.b.example
	run cat $conf
	assert_output "DOMAIN='a-b.example' PORT='30001' "
	run app_conf_line $conf a.b.example
	assert_failure
}

@test "APP: Internationalized domain" {
	idn=bücher-5285.example
	run v-add-web-domain $user $idn
	assert_success
	run v-add-web-domain-app $user $idn custom system 'exec python3 -m http.server "$PORT" --bind "$HOST"'
	assert_success
	refute_output
	echo "idn-proof" | runuser -u $user -- tee $HOMEDIR/$user/web/$idn/app/index.html > /dev/null
	run v-start-web-domain-app $user $idn
	assert_success
	refute_output
	run systemctl is-active hestia-app-${user}_xn--bcher-5285-9db.example.service
	assert_output 'active'
	wait_for_app xn--bcher-5285-9db.example
	run request xn--bcher-5285-9db.example
	assert_output 'idn-proof'

	pid=$(systemctl show -p MainPID --value hestia-app-${user}_xn--bcher-5285-9db.example.service)
	runuser -u $user -- touch $HOMEDIR/$user/web/$idn/app/.restart
	wait_for_restart hestia-app-${user}_xn--bcher-5285-9db.example.service $pid

	run v-delete-web-domain $user $idn
	assert_success
	run bash -c "ls /etc/systemd/system/ | grep 5285-9db"
	assert_output ''
}

@test "APP: Package limit" {
	user_conf=$HESTIA/data/users/$user/user.conf
	limit=$(grep "^WEB_APPS=" $user_conf)
	for value in 0 1; do
		sed -i "s/^WEB_APPS=.*/WEB_APPS='$value'/" $user_conf
		run v-add-web-domain-app $user $domain2 custom system 'true'
		assert_failure $E_LIMIT
	done
	# Existing apps keep running
	run systemctl is-active $unit
	assert_output 'active'
	# No key in user.conf: not allowed
	sed -i "/^WEB_APPS=/d" $user_conf
	run v-add-web-domain-app $user $domain2 custom system 'true'
	assert_failure $E_LIMIT
	sed -i "/^WEB_ALIASES=/a $limit" $user_conf

	# A package has to cover the existing apps
	sed "s/^WEB_APPS=.*/WEB_APPS='0'/" $HESTIA/data/packages/default.pkg > /tmp/noapps-5285
	run v-add-user-package /tmp/noapps-5285 noapps5285
	assert_success
	rm -f /tmp/noapps-5285
	run v-change-user-package $user noapps5285
	assert_failure $E_LIMIT
	run v-delete-user-package noapps5285
	assert_success
}

@test "APP: Disable and enable apps on the server" {
	run v-delete-sys-web-apps
	assert_success
	refute_output
	run systemctl is-active $unit
	assert_output 'inactive'
	run v-start-web-domain-app $user $domain
	assert_failure $E_DISABLED
	run v-add-web-domain-app $user $domain2 custom system 'true'
	assert_failure $E_DISABLED
	run v-rebuild-web-domains $user
	assert_success
	run systemctl is-active $unit
	assert_output 'inactive'
	echo 'GREETING=off' > /tmp/app-5285.env
	run v-change-web-domain-app-env $user $domain /tmp/app-5285.env
	assert_success
	rm -f /tmp/app-5285.env
	run systemctl is-active $unit
	assert_output 'inactive'
	run systemctl is-enabled $unit
	assert_output 'disabled'

	run v-add-sys-web-apps
	assert_success
	refute_output
	run systemctl is-active $unit
	assert_output 'active'
	wait_for_app $domain
}

@test "APP: Untrusted app settings can't change a restore" {
	src=$BATS_TEST_TMPDIR/hestia
	mkdir -p $src
	conf=$HESTIA/data/users/$user/app.conf
	before=$(cat $conf)
	restore() {
		USER_DATA=$HESTIA/data/users/$user
		BIN=$HESTIA/bin
		tmpdir=untouched
		source $HESTIA/func/app.sh
		restore_app_conf $user $domain $src
		echo "BIN=$BIN tmpdir=$tmpdir"
	}

	# Only the keys of an app are read
	echo "$before BIN='/tmp/evil' tmpdir='/etc' HESTIA='/tmp/evil' USER_DATA='/tmp/evil'" > $src/app.conf
	run restore
	assert_success
	assert_output --partial "application of $domain restored"
	assert_output --partial "BIN=$HESTIA/bin tmpdir=untouched"
	run cat $conf
	refute_output --partial 'evil'

	# A malformed line and a busy lock skip the app, not the restore
	before=$(cat $conf)
	echo "DOMAIN='$domain' RUNTIME='custom' CMD='broken" > $src/app.conf
	run restore
	assert_success
	assert_output --partial "skipping application of $domain"
	assert_output --partial 'tmpdir=untouched'
	run cat $conf
	assert_output "$before"

	echo "$before" > $src/app.conf
	exec {lock}> $HESTIA/data/queue/app.lock
	flock $lock
	export APP_LOCK_TIMEOUT=1
	run restore
	flock -u $lock
	assert_success
	assert_output --partial 'app configuration is locked'
	assert_output --partial 'tmpdir=untouched'
	run cat $conf
	assert_output "$before"

	# Reserved keys are dropped, the rest of the environment is kept
	printf 'HOST="0.0.0.0"\nGREETING="hi"\n' > $src/app.env
	run restore
	assert_success
	run v-list-web-domain-app-env $user $domain plain
	assert_output 'GREETING=hi'
	v-rebuild-web-domain $user $domain
	wait_for_app $domain
}

@test "APP: Restore of a backup without an app removes the app" {
	run v-add-web-domain-app $user $domain2 custom system 'exec python3 -m http.server "$PORT" --bind "$HOST"'
	assert_success
	run v-start-web-domain-app $user $domain2
	assert_success
	mkdir -p $BATS_TEST_TMPDIR/empty
	run bash -c "source /etc/hestiacp/hestia.conf; source $HESTIA/func/main.sh; source_conf $HESTIA/conf/hestia.conf
		source $HESTIA/func/app.sh; USER_DATA=$HESTIA/data/users/$user
		restore_app_conf $user $domain2 $BATS_TEST_TMPDIR/empty"
	assert_success
	assert_output --partial 'removed: not in the backup'
	assert_file_not_exist "/etc/systemd/system/hestia-app-${user}_${domain2}.service"
	run v-list-web-domain-app $user $domain2
	assert_failure $E_NOTEXIST
	# The template can be changed again
	if [ -n "$PROXY_SYSTEM" ]; then
		run v-change-web-domain-proxy-tpl $user $domain2 default
	else
		run v-change-web-domain-tpl $user $domain2 default
	fi
	assert_success
}

@test "APP: Delete app of a suspended domain without proxy" {
	if [ -z "$PROXY_SYSTEM" ]; then
		skip "needs Apache behind nginx"
	fi
	run v-delete-web-domain-proxy $user $domain2
	assert_success
	run v-add-web-domain-app $user $domain2 custom system 'true'
	assert_success
	run v-suspend-web-domain $user $domain2
	assert_success
	run v-delete-web-domain-app $user $domain2
	assert_success
	refute_output
	run v-unsuspend-web-domain $user $domain2
	assert_success
	assert_file_not_exist "$HOMEDIR/$user/conf/web/$domain2/nginx.conf"
	run grep -o " PROXY='[^']*'" <(grep "^DOMAIN='$domain2' " $HESTIA/data/users/$user/web.conf)
	assert_output " PROXY=''"
	run v-add-web-domain-proxy $user $domain2
	assert_success
}

@test "APP: Install command has the sandbox of the app" {
	run v-add-web-domain-app $user $domain2 custom system 'true' app 'grep NoNewPrivs /proc/self/status; ls /dev/kmsg; touch suid; chmod u+s suid || echo denied; cat /proc/self/cgroup'
	assert_success
	run v-update-web-domain-app-deps $user $domain2
	assert_success
	assert_output --regexp 'NoNewPrivs:[[:space:]]+1'
	assert_output --partial 'denied'
	assert_output --partial "user-$(id -u $user)-hestiaapps.slice"
	refute_line '/dev/kmsg'
	run v-delete-web-domain-app $user $domain2
	assert_success
	rm -f $HOMEDIR/$user/web/$domain2/app/suid
}

@test "APP: Stop app" {
	run v-stop-web-domain-app $user $domain
	assert_success
	refute_output
	run systemctl is-active $unit
	assert_output 'inactive'
	run systemctl is-enabled $unit
	assert_output 'disabled'

	# The restart trigger does not start a stopped app
	runuser -u $user -- touch $appdir/.restart
	sleep 2
	run systemctl is-active $unit
	assert_output 'inactive'
}

@test "APP: JSON output escapes backslashes and quotes" {
	run v-change-web-domain-app $user $domain custom system 'exec python3 -m http.server "$PORT" --bind "$HOST" # a\b "q"'
	assert_success
	run bash -c "v-list-web-domain-apps $user json | python3 -c 'import json,sys; print(json.load(sys.stdin)[\"$domain\"][\"CMD\"])'"
	assert_success
	assert_output --partial 'a\b "q"'
}

@test "APP: Backup and restore keep the app" {
	printf 'GREETING=from-backup\n' > /tmp/app-5285.env
	run v-change-web-domain-app-env $user $domain /tmp/app-5285.env no
	assert_success
	rm -f /tmp/app-5285.env
	run v-start-web-domain-app $user $domain
	assert_success
	port=$(grep "^DOMAIN='$domain' " $HESTIA/data/users/$user/app.conf | grep -o "PORT='[0-9]*'")

	rm -f /backup/$user.*.tar
	run v-backup-user $user
	assert_success
	backup=$(ls -t /backup/$user.*.tar | head -n1)
	run bash -c "tar tf $backup | grep -c 'web/$domain/hestia/app'"
	assert_output '2'

	run v-delete-user $user
	assert_success
	assert_file_not_exist "/etc/systemd/system/$unit"

	run v-restore-user $user "$(basename $backup)"
	assert_success
	run grep -o "PORT='[0-9]*'" <(grep "^DOMAIN='$domain' " $HESTIA/data/users/$user/app.conf)
	assert_output "$port"
	run v-list-web-domain-app-env $user $domain plain
	assert_output 'GREETING=from-backup'
	run systemctl is-active $unit
	assert_output 'active'
	wait_for_app $domain
	run request $domain
	assert_output 'hestia-app-proof'
	rm -f "$backup"
}

@test "APP: Python app with virtualenv" {
	pydir=$HOMEDIR/$user/web/$domain2/app
	run v-add-web-domain-app $user $domain2 python system '.venv/bin/python -m http.server "$PORT" --bind "$HOST"'
	assert_success
	echo "python-proof" | runuser -u $user -- tee $pydir/index.html > /dev/null
	run v-update-web-domain-app-deps $user $domain2
	assert_success
	assert_file_exist "$pydir/.venv/bin/python"
	run stat -c %U "$pydir/.venv"
	assert_output "$user"
	run v-start-web-domain-app $user $domain2
	assert_success
	wait_for_app $domain2
	run request $domain2
	assert_output 'python-proof'
}

@test "APP: Delete app restores the previous template" {
	run v-delete-web-domain-app $user $domain2
	assert_success
	refute_output
	assert_file_not_exist "/etc/systemd/system/hestia-app-${user}_${domain2}.service"
	if [ -n "$PROXY_SYSTEM" ]; then
		run v-list-web-domain $user $domain2 json
		assert_output --partial '"PROXY": "default"'
	fi
	# App files are kept
	assert_file_exist "$HOMEDIR/$user/web/$domain2/app/index.html"
}

@test "APP: Delete app that has the app template as previous template" {
	# From an older version or a backup
	run v-add-web-domain-app $user $domain2 custom system 'true'
	assert_success
	sed -i "/^DOMAIN='$domain2' /s/PREV_TPL='[^']*'/PREV_TPL='app'/" $HESTIA/data/users/$user/app.conf
	run v-delete-web-domain-app $user $domain2
	assert_success
	refute_output
	if [ -n "$PROXY_SYSTEM" ]; then
		run get_object_value 'web' 'DOMAIN' "$domain2" '$PROXY'
	else
		run get_object_value 'web' 'DOMAIN' "$domain2" '$TPL'
	fi
	assert_output 'default'
	run grep -c "hestia_app_" "$HOMEDIR/$user/conf/web/$domain2/nginx.conf"
	assert_output '0'
}

@test "APP: App template can't be used for a new domain or proxy" {
	conf=$HESTIA/data/users/$user/user.conf
	if [ -n "$PROXY_SYSTEM" ]; then
		run v-delete-web-domain-proxy $user $domain2
		assert_success
		run v-add-web-domain-proxy $user $domain2 app
		assert_failure $E_INVALID
		run v-add-web-domain-proxy $user $domain2 default
		assert_success
		key=PROXY_TEMPLATE
	else
		key=WEB_TEMPLATE
	fi
	old=$(grep "^$key=" $conf)
	sed -i "s/^$key=.*/$key='app'/" $conf
	run v-add-web-domain $user app3-5285.hestiacp.com
	sed -i "s/^$key=.*/$old/" $conf
	assert_failure $E_INVALID
	assert_dir_not_exist $HOMEDIR/$user/web/app3-5285.hestiacp.com
}

@test "APP: Re-added app does not show the previous app's log" {
	sleep 1
	run v-add-web-domain-app $user $domain2 custom system 'true'
	assert_success
	run v-list-web-domain-app-log $user $domain2 500
	assert_success
	refute_output --partial 'GET /'
	run v-delete-web-domain-app $user $domain2
	assert_success
}

@test "APP: Delete web domain removes its app" {
	run v-delete-web-domain $user $domain
	assert_success
	assert_file_not_exist "/etc/systemd/system/$unit"
}

@test "APP: Deleting a suspended user does not start the app" {
	run v-add-user appdel-5285 "$(generate_password)" appdel@hestiacp.com default
	assert_success
	run v-add-web-domain appdel-5285 appdel-5285.hestiacp.com
	assert_success
	run v-add-web-domain-app appdel-5285 appdel-5285.hestiacp.com custom system 'logger -t appdel-5285 started; exec sleep 600'
	assert_success
	run v-start-web-domain-app appdel-5285 appdel-5285.hestiacp.com
	assert_success
	run v-suspend-user appdel-5285
	assert_success
	run systemctl is-active hestia-app-appdel-5285_appdel-5285.hestiacp.com.service
	assert_output 'inactive'
	starts=$(journalctl -t appdel-5285 -o cat | wc -l)
	[ "$starts" -ge 1 ]
	run v-delete-user appdel-5285
	assert_success
	sleep 1
	run bash -c "journalctl -t appdel-5285 -o cat | wc -l"
	assert_output "$starts"
}

@test "APP: Failed Node.js reinstall keeps the installed version" {
	# Version 98 doesn't exist: curl returns local builds instead of nodejs.org
	export NODE_FAKE=$BATS_TEST_TMPDIR/node98
	node_dir=/opt/hestia/nodejs/98
	assert_dir_not_exist $node_dir
	# $1: code of bin/node
	build() {
		local arch=x64 name
		[ "$(uname -m)" = 'aarch64' ] && arch=arm64
		name=node-v98.0.0-linux-$arch
		rm -rf $NODE_FAKE
		mkdir -p $NODE_FAKE/$name/bin
		printf '#!/bin/sh\n%s\n' "$1" > $NODE_FAKE/$name/bin/node
		chmod 755 $NODE_FAKE/$name/bin/node
		tar -cJf $NODE_FAKE/$name.tar.xz -C $NODE_FAKE $name
		(cd $NODE_FAKE && sha256sum $name.tar.xz > SHASUMS256.txt)
	}
	curl() {
		local url out
		while [ $# -gt 0 ]; do
			case "$1" in
				-o) out="$2" && shift ;;
				https://nodejs.org/*) url="$1" ;;
			esac
			shift
		done
		cp "$NODE_FAKE/$(basename "$url")" "$out"
	}
	export -f curl

	build 'echo v98.0.1'
	run v-add-sys-nodejs 98
	assert_success
	run $node_dir/bin/node --version
	assert_output 'v98.0.1'

	# This build doesn't run
	build 'exit 1'
	run v-add-sys-nodejs 98
	assert_failure
	assert_output --partial 'does not run on this system'
	run $node_dir/bin/node --version
	assert_output 'v98.0.1'
	run bash -c "ls -d $node_dir*"
	assert_output "$node_dir"

	build 'echo v98.0.2'
	run v-add-sys-nodejs 98
	assert_success
	run $node_dir/bin/node --version
	assert_output 'v98.0.2'
	run bash -c "ls -d $node_dir*"
	assert_output "$node_dir"

	run v-delete-sys-nodejs 98
	assert_success
	assert_dir_not_exist $node_dir
}

@test "APP: Cleanup" {
	run v-delete-user $user
	assert_success
	run bash -c "ls /etc/systemd/system/hestia-app-${user}_* 2> /dev/null"
	assert_output ''
	# The port rules are removed with the last app
	if ! grep -qs "^DOMAIN=" $HESTIA/data/users/*/app.conf; then
		run nft list table inet hestia_apps
		assert_failure
		assert_file_not_exist /etc/systemd/system/hestia-app-ports.service
	fi
}
