#!/usr/bin/env bats

# Git deployment of web domains (v-*-web-domain-git). The repository is served
# over SSH by a system user on this server, so that the deploy key is used.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
	. /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'

function setup() {
	user=gitbats-5285
	domain=git-5285.hestiacp.com
	domain2=git2-5285.hestiacp.com
	renamed=git3-5285.hestiacp.com
	source $HESTIA/func/main.sh
	source $HESTIA/conf/hestia.conf
	gituser=gitbatssrv
	origin=/home/$gituser/site.git
	work=/home/$gituser/work
	repo="ssh://$gituser@127.0.0.1:$(v-list-sys-sshd-port plain | head -n1)$origin"
	docroot=$HOMEDIR/$user/web/$domain/public_html
	mirror=$HOMEDIR/$user/.local/share/hestia-git/$domain.git
	key=$HOMEDIR/$user/.ssh/hestia-git-$domain
	data=$HESTIA/data/users/$user
}

function as_git() {
	runuser -u $gituser -- env HOME=/home/$gituser git -C "$work" -c user.name=Bats -c user.email=bats@hestiacp.com "$@"
}

# Commit everything in the work tree with message $1 and push it
function push() {
	chown -R $gituser: "$work"
	as_git add -A
	as_git commit -q --allow-empty -m "$1"
	as_git push -q --force origin HEAD:main
}

function head_commit() {
	as_git rev-parse HEAD
}

function git_value() {
	v-list-web-domain-git $user $domain json | jq -r ".[\"$domain\"].$1"
}

@test "GIT: Setup user, web domains and repository" {
	run v-add-user $user "$(generate_password)" $user@hestiacp.com default
	assert_success
	run v-add-web-domain $user $domain
	assert_success
	run v-add-web-domain $user $domain2
	assert_success

	useradd -m -s /bin/bash $gituser
	chmod 755 /home/$gituser
	runuser -u $gituser -- git init -q --bare -b main $origin
	runuser -u $gituser -- git init -q -b main $work
	as_git remote add origin $origin
	mkdir -p $work/old/dir
	echo one > $work/index.php
	echo gone > $work/old/dir/file.txt
	push "First commit"
}

@test "GIT: Reject invalid settings" {
	for bad in 'http://example.com/a.git' 'file:///etc' '/etc' 'ext::sh -c id' \
		'-oProxyCommand=id:x' 'ssh://-oProxyCommand=id/x' 'git@host:-x' "git@host:a'b" 'git@host:a b'; do
		run v-add-web-domain-git $user $domain "$bad"
		assert_failure $E_INVALID
	done
	run v-add-web-domain-git $user $domain 'https://user:s3cret@example.com/a.git'
	assert_failure $E_INVALID
	refute_output --partial 's3cret'
	for bad in '../x' 'a b' '-x' 'a..b' 'x.lock' '$(id)'; do
		run v-add-web-domain-git $user $domain "$repo" "$bad"
		assert_failure $E_INVALID
	done
	for bad in '/etc' '../other' 'public_html/../..' 'logs' 'stats/x'; do
		run v-add-web-domain-git $user $domain "$repo" main "$bad"
		assert_failure $E_INVALID
	done
	for bad in '.*' 'on' '-e auto'; do
		run v-add-web-domain-git $user $domain "$repo" main public_html "$bad"
		assert_failure $E_INVALID
	done
	run v-add-web-domain-git $user $domain "$repo" main public_html auto $'id\nid'
	assert_failure $E_INVALID
	assert_file_not_exist $data/git.conf
}

@test "GIT: Add deployment" {
	run v-add-web-domain-git $user $domain "$repo"
	assert_success
	refute_output
	assert_file_exist $key
	assert_equal "$(stat -c '%U %a' $key)" "$user 600"
	run git_value KEY
	assert_output --partial 'ssh-ed25519 '
	assert_equal "$(git_value MODE)" manual
	assert_equal "$(git_value SECRET | wc -c)" 65
	run v-add-web-domain-git $user $domain "$repo"
	assert_failure $E_EXISTS
}

@test "GIT: Deployment fails without access to the repository" {
	run v-deploy-web-domain-git $user $domain
	assert_failure $E_CONNECT
	assert_equal "$(git_value RESULT)" failed
	# The skeleton is only replaced once there is something to deploy
	assert_file_exist $docroot/index.html
}

@test "GIT: First deployment replaces the untouched skeleton" {
	mkdir -p -m 700 /home/$gituser/.ssh
	git_value KEY > /home/$gituser/.ssh/authorized_keys
	chown -R $gituser: /home/$gituser/.ssh
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_contains $docroot/index.php one
	assert_file_not_exist $docroot/index.html
	assert_file_not_exist $docroot/robots.txt
	assert_not_exist $docroot/.git
	assert_equal "$(stat -c '%U %a' $docroot/index.php)" "$user 644"
	assert_equal "$(git_value COMMIT)" "$(head_commit)"
	assert_equal "$(git_value 'HISTORY[0].SUBJECT')" 'First commit'
	assert_equal "$(stat -c %U $mirror)" $user
	assert_equal "$(runuser -u $user -- git --git-dir=$mirror rev-parse --is-bare-repository)" true
}

@test "GIT: Deleted files are removed, untracked files are kept" {
	echo upload > $docroot/upload.txt
	chown $user: $docroot/upload.txt
	rm -r $work/old
	echo two > $work/index.php
	push "Second 'quoted' \"commit\" \\ \$(id)"
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_contains $docroot/index.php two
	assert_not_exist $docroot/old
	assert_file_exist $docroot/upload.txt
	assert_equal "$(git_value 'HISTORY[0].SUBJECT')" "Second 'quoted' \"commit\" \\ \$(id)"
}

@test "GIT: Roll back" {
	second=$(head_commit)
	echo three > $work/index.php
	push "Third commit"
	run v-deploy-web-domain-git $user $domain
	assert_success

	run v-rollback-web-domain-git $user $domain
	assert_success
	assert_file_contains $docroot/index.php two
	assert_equal "$(git_value COMMIT)" $second

	# The next one goes further back instead of to the third commit
	run v-rollback-web-domain-git $user $domain
	assert_success
	assert_file_contains $docroot/index.php one
	assert_file_exist $docroot/old/dir/file.txt
	run v-rollback-web-domain-git $user $domain
	assert_failure $E_NOTEXIST

	run v-rollback-web-domain-git $user $domain ${second:0:8}
	assert_success
	assert_file_contains $docroot/index.php two
	assert_not_exist $docroot/old
	run v-rollback-web-domain-git $user $domain deadbeef
	assert_failure $E_NOTEXIST
	run v-rollback-web-domain-git $user $domain '; id'
	assert_failure $E_INVALID
}

@test "GIT: Deploy and roll back after a force push" {
	third=$(head_commit)
	run v-deploy-web-domain-git $user $domain
	assert_success
	as_git checkout -q --orphan rewritten
	echo rewritten > $work/index.php
	push "Rewritten"
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_contains $docroot/index.php rewritten
	run v-rollback-web-domain-git $user $domain $third
	assert_success
	assert_file_contains $docroot/index.php three
}

@test "GIT: Deploy again when the local repository is lost" {
	rm -rf $mirror
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_contains $docroot/index.php rewritten
}

@test "GIT: Action runs as the user in the deployment folder" {
	run v-change-web-domain-git $user $domain '' '' '' '' "id -un > who.txt; pwd >> who.txt; echo 'it'\"'\"'s done'"
	assert_success
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_output --partial "it's done"
	assert_equal "$(cat $docroot/who.txt)" "$user"$'\n'"$docroot"
	run v-list-web-domain-git-log $user $domain
	assert_output --partial "it's done"
}

@test "GIT: Failed action is recorded" {
	run v-change-web-domain-git $user $domain '' '' '' '' 'echo broken; exit 3'
	assert_success
	run v-deploy-web-domain-git $user $domain
	assert_failure $E_INVALID
	assert_output --partial broken
	assert_equal "$(git_value RESULT)" failed
	run v-change-web-domain-git $user $domain '' '' '' '' none
	assert_success
	assert_equal "$(git_value ACTION)" ''
}

@test "GIT: Only one deployment runs and one waits" {
	v-change-web-domain-git $user $domain '' '' '' '' 'echo run >> runs.txt; sleep 4'
	for _ in 1 2 3 4; do
		v-deploy-web-domain-git $user $domain > /dev/null 2>&1 3>&- &
		sleep 0.5
	done
	run v-change-web-domain-git $user $domain '' other
	assert_failure $E_INUSE
	wait
	assert_equal "$(wc -l < $docroot/runs.txt)" 2
	v-change-web-domain-git $user $domain '' '' '' '' none
}

@test "GIT: A folder with other files needs FORCE" {
	mkdir $HOMEDIR/$user/web/$domain/private/site
	echo mine > $HOMEDIR/$user/web/$domain/private/site/index.php
	chown -R $user: $HOMEDIR/$user/web/$domain/private/site
	run v-change-web-domain-git $user $domain '' '' private/site
	assert_success
	run v-deploy-web-domain-git $user $domain
	assert_failure $E_EXISTS
	assert_file_contains $HOMEDIR/$user/web/$domain/private/site/index.php mine
	run v-deploy-web-domain-git $user $domain yes
	assert_success
	assert_file_contains $HOMEDIR/$user/web/$domain/private/site/index.php rewritten
}

@test "GIT: A missing folder is created, a symlink is refused" {
	mode=$(stat -c %a $HOMEDIR/$user/web/$domain)
	run v-change-web-domain-git $user $domain '' '' app/current
	assert_success
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_exist $HOMEDIR/$user/web/$domain/app/current/index.php
	assert_equal "$(stat -c %a $HOMEDIR/$user/web/$domain)" "$mode"

	runuser -u $user -- ln -s $HOMEDIR/$user/web/$domain2/public_html $HOMEDIR/$user/web/$domain/private/link
	run v-change-web-domain-git $user $domain '' '' private/link
	assert_success
	run v-deploy-web-domain-git $user $domain yes
	assert_failure $E_FORBIDEN
	assert_file_exist $HOMEDIR/$user/web/$domain2/public_html/index.html
	v-change-web-domain-git $user $domain '' '' public_html
}

@test "GIT: Turned off or suspended" {
	v-change-web-domain-git $user $domain '' '' '' off
	run v-deploy-web-domain-git $user $domain yes
	assert_failure $E_DISABLED
	v-change-web-domain-git $user $domain '' '' '' auto
	v-suspend-web-domain $user $domain
	run v-deploy-web-domain-git $user $domain yes
	assert_failure $E_SUSPENDED
	v-unsuspend-web-domain $user $domain
}

# Send body $1 to the webhook of $domain, more arguments go to curl. Prints the
# HTTP status and the answer.
function webhook() {
	local body="$1"
	shift
	curl -sk -m 20 -w '\n%{http_code}' --data-binary "$body" "$@" \
		-H "Content-Type: ${hooktype:-application/json}" \
		"${hookurl:-https://127.0.0.1:$BACKEND_PORT/webhook/git/?domain=${hookdomain:-$domain}}"
}

# The same with the signature and event of GitHub, for event $1
function github() {
	local event="$1" body="$2" signature
	shift 2
	signature=$(printf '%s' "$body" | openssl dgst -sha256 -hmac "$(git_value SECRET)" -r | cut -d ' ' -f 1)
	webhook "$body" -H "X-GitHub-Event: $event" -H "X-Hub-Signature-256: sha256=$signature" "$@"
}

# Wait until the deployed commit is the last one of the repository
function wait_for_deploy() {
	for _ in $(seq 1 60); do
		[ "$(git_value COMMIT)" = "$(head_commit)" ] && return 0
		sleep 0.5
	done
	return 1
}

@test "GIT: Webhook refuses requests without a valid signature" {
	body='{"ref": "refs/heads/main"}'
	commit=$(git_value COMMIT)
	count=$(git_value 'HISTORY | length')
	fake=$(printf '0%.0s' {1..64})
	run webhook "$body" -H 'X-GitHub-Event: push'
	assert_line 401
	refused="$output"
	run webhook "$body" -H 'X-GitHub-Event: push' -H "X-Hub-Signature-256: sha256=$fake"
	assert_output "$refused"
	run webhook "$body" -H 'X-Gitlab-Event: Push Hook' -H 'X-Gitlab-Token: wrong'
	assert_output "$refused"
	run webhook "$body" -H 'X-Gitlab-Event: Push Hook' -H 'X-Gitlab-Token;'
	assert_output "$refused"
	# A valid signature of another body
	signature=$(printf '%s' "$body" | openssl dgst -sha256 -hmac "$(git_value SECRET)" -r | cut -d ' ' -f 1)
	run webhook "$body " -H 'X-GitHub-Event: push' -H "X-Hub-Signature-256: sha256=$signature"
	assert_output "$refused"
	# Domains without a deployment have no secret: an HMAC without key is no way in
	empty=$(printf '%s' "$body" | openssl dgst -sha256 -mac HMAC -macopt hexkey: -r 2> /dev/null | cut -d ' ' -f 1)
	for hookdomain in $domain2 unknown-5285.hestiacp.com '$(id)' "x'%3Bid" ''; do
		run webhook "$body" -H 'X-GitHub-Event: push' -H "X-Hub-Signature-256: sha256=${empty:-$fake}"
		assert_output "$refused"
	done
	hookdomain=''
	run curl -sk -o /dev/null -w '%{http_code}' "https://127.0.0.1:$BACKEND_PORT/webhook/git/?domain=$domain"
	assert_output 405
	assert_equal "$(git_value COMMIT)" "$commit"
	assert_equal "$(git_value 'HISTORY | length')" "$count"
}

@test "GIT: Webhook deploys pushes to the branch" {
	run v-change-web-domain-git $user $domain '' '' '' auto
	assert_success
	v-deploy-web-domain-git $user $domain yes
	count=$(git_value 'HISTORY | length')

	# Valid requests that don't deploy
	run github ping '{"zen": "x"}'
	assert_line 200
	run github push '{"ref": "refs/heads/other"}'
	assert_line --partial 'not the branch'
	run github push '{"ref": "refs/tags/main"}'
	assert_line --partial 'not the branch'
	run github workflow_dispatch '{"ref": "refs/heads/main"}'
	assert_line --partial 'not a push'
	run github push '{"ref": "refs/heads/main", "after": "0000000000000000000000000000000000000000"}'
	assert_line --partial 'was deleted'
	run github push '{"ref": ["refs/heads/main"]}'
	assert_line 400
	run github push 'no json'
	assert_line 400
	v-change-web-domain-git $user $domain '' '' '' manual
	run github push '{"ref": "refs/heads/main"}'
	assert_line --partial 'automatic deployment is off'
	v-change-web-domain-git $user $domain '' '' '' auto
	v-suspend-web-domain $user $domain
	run github push '{"ref": "refs/heads/main"}'
	assert_line 202
	sleep 2
	v-unsuspend-web-domain $user $domain
	assert_equal "$(git_value 'HISTORY | length')" "$count"

	# GitHub with JSON and with a form, GitLab
	push "Webhook JSON"
	run github push '{"ref": "refs/heads/main"}'
	assert_line 202
	run wait_for_deploy
	assert_success
	push "Webhook form"
	hooktype=application/x-www-form-urlencoded
	run github push 'payload=%7B%22ref%22%3A%22refs%2Fheads%2Fmain%22%7D'
	assert_line 202
	run wait_for_deploy
	assert_success
	hooktype=''
	push "Webhook GitLab"
	run webhook '{"ref": "refs/heads/main"}' -H 'X-Gitlab-Event: Push Hook' -H "X-Gitlab-Token: $(git_value SECRET)"
	assert_line 202
	run wait_for_deploy
	assert_success
	assert_equal "$(git_value 'HISTORY[0].RESULT')" success
}

@test "GIT: Webhook at the address of the domain" {
	conf=$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_git
	body='{"ref": "refs/heads/main"}'
	hookurl="https://$domain/.well-known/git"
	source $HESTIA/func/ip.sh
	# Behind NAT web.conf has the public address
	resolve="$domain:443:$(get_real_ip "$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')")"
	assert_file_contains $conf "127.0.0.1:$BACKEND_PORT/"

	ssl=$(v-generate-ssl-cert $domain info@$domain US CA City Hestia IT | tail -n1 | awk '{print $2}')
	run v-add-web-domain-ssl $user $domain $ssl
	assert_success
	run webhook "$body" --resolve "$resolve" -H 'X-Gitlab-Event: Push Hook' -H 'X-Gitlab-Token: wrong'
	assert_line 401
	push "Webhook of the domain"
	run github push "$body" --resolve "$resolve"
	assert_line 202
	run wait_for_deploy
	assert_success

	# The request can't choose the domain, a password or a redirect don't matter
	hookurl="$hookurl?&domain=$domain2"
	run v-add-web-domain-httpauth $user $domain bats 1234
	assert_success
	for target in www.$domain https://example.com; do
		run v-add-web-domain-redirect $user $domain $target 301 yes
		assert_success
		sleep 2
		run github ping '{}' --resolve "$resolve"
		assert_line 200
		run curl -sk -o /dev/null -w '%{http_code}' --resolve "$resolve" "https://$domain/.well-known/git/x"
		assert_output 301
		v-delete-web-domain-redirect $user $domain
	done
	v-delete-web-domain-httpauth $user $domain bats

	run v-change-web-domain-git $user $domain '' '' '' manual
	assert_success
	assert_file_not_exist $conf
	run github ping '{}' --resolve "$resolve"
	assert_line 404
	v-change-web-domain-git $user $domain '' '' '' auto
	assert_file_exist $conf
	v-delete-web-domain-ssl $user $domain
}

@test "GIT: List formats" {
	run v-add-web-domain-git $user $domain2 https://github.com/hestiacp/hestiacp.git release public_html off 'echo "a,b" \ x'
	assert_success
	run bash -c "v-list-web-domains-git $user json | jq -r '.[\"$domain2\"].ACTION'"
	assert_success
	assert_output 'echo "a,b" \ x'
	run bash -c "v-list-web-domains-git $user json | jq -r '.[] | has(\"SECRET\")' | sort -u"
	assert_output false
	for format in shell plain csv; do
		run v-list-web-domains-git $user $format
		assert_success
		assert_output --partial $domain
		assert_output --partial $domain2
		run v-list-web-domain-git $user $domain $format
		assert_success
		assert_output --partial "$repo"
	done
	run v-list-web-domains-git $ROOT_USER json
	assert_success
	assert_equal "$(echo "$output" | jq -c .)" '{}'
}

@test "GIT: Rename web domain" {
	run v-deploy-web-domain-git $user $domain yes
	assert_success
	oldkey=$(cat $key)
	run v-change-web-domain-name $user $domain $renamed
	assert_success
	run v-list-web-domain-git $user $domain
	assert_failure $E_NOTEXIST
	assert_not_exist $mirror
	assert_not_exist $key
	assert_not_exist $data/git/$domain.history
	assert_not_exist $data/git/$domain.lock
	assert_not_exist $HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_git
	assert_file_contains $HOMEDIR/$user/conf/web/$renamed/nginx.ssl.conf_git "domain=$renamed"
	assert_dir_exist $HOMEDIR/$user/.local/share/hestia-git/$renamed.git
	assert_equal "$(cat $HOMEDIR/$user/.ssh/hestia-git-$renamed)" "$oldkey"

	echo renamed > $work/index.php
	push "After rename"
	run v-deploy-web-domain-git $user $renamed
	assert_success
	assert_file_contains $HOMEDIR/$user/web/$renamed/public_html/index.php renamed
	run v-rollback-web-domain-git $user $renamed
	assert_success
	assert_file_contains $HOMEDIR/$user/web/$renamed/public_html/index.php rewritten

	run v-change-web-domain-name $user $renamed $domain
	assert_success
	run v-deploy-web-domain-git $user $domain
	assert_success
	# The other domain keeps its settings
	run v-list-web-domain-git $user $domain2
	assert_success
}

@test "GIT: No rename during a deployment" {
	v-change-web-domain-git $user $domain '' '' '' '' 'sleep 5'
	v-deploy-web-domain-git $user $domain > /dev/null 2>&1 3>&- &
	sleep 2
	run v-change-web-domain-name $user $domain $renamed
	assert_failure $E_INUSE
	assert_dir_exist $docroot
	wait
	v-change-web-domain-git $user $domain '' '' '' '' "echo 'deployed' > /dev/null"
}

@test "GIT: Owner of a domain with git can't be changed" {
	run v-change-domain-owner $domain $ROOT_USER
	assert_failure $E_INUSE
	assert_dir_exist $docroot
}

@test "GIT: Backup and restore keep the deployment" {
	run v-deploy-web-domain-git $user $domain
	assert_success
	v-list-web-domain-git $user $domain json > $BATS_FILE_TMPDIR/before.json
	rm -f $BACKUP/$user.*.tar
	run v-backup-user $user
	assert_success
	backup=$(ls -t $BACKUP/$user.*.tar | head -n1)
	run bash -c "tar tf $backup | grep -c 'web/$domain/hestia/git[.]'"
	assert_output 3

	run v-delete-user $user
	assert_success
	run v-restore-user $user "$(basename $backup)"
	assert_success
	assert_output --partial "git deployment of $domain restored"
	assert_equal "$(stat -c '%U %a' $key)" "$user 600"
	for value in REPO BRANCH PATH MODE SECRET ACTION COMMIT KEY HISTORY; do
		assert_equal "$(git_value $value)" "$(jq -r ".[\"$domain\"].$value" $BATS_FILE_TMPDIR/before.json)"
	done

	# Without the repository everything is fetched again, also for a rollback
	rm -rf $mirror
	run v-rollback-web-domain-git $user $domain
	assert_success
	rm $work/index.php
	echo new > $work/new.php
	push "After restore"
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_exist $docroot/new.php
	assert_file_not_exist $docroot/index.php
}

@test "GIT: Restore of an existing domain keeps the settings" {
	backup=$(ls -t $BACKUP/$user.*.tar | head -n1)
	commit=$(jq -r ".[\"$domain\"].COMMIT" $BATS_FILE_TMPDIR/before.json)
	v-change-web-domain-git $user $domain '' '' '' manual
	run v-restore-user $user "$(basename $backup)" $domain no no no no no
	assert_success
	assert_equal "$(git_value MODE)" manual
	assert_equal "$(git_value COMMIT)" "$commit"
	assert_file_exist $docroot/index.php
	# Files of the backup that are gone in the repository are removed again
	run v-deploy-web-domain-git $user $domain
	assert_success
	assert_file_not_exist $docroot/index.php
	rm -f "$backup"
}

@test "GIT: Untrusted settings can't change a restore" {
	src=$BATS_TEST_TMPDIR/hestia
	mkdir $src
	line=$(grep "^DOMAIN='$domain2' " $data/git.conf)
	v-delete-web-domain-git $user $domain2
	restore() {
		bash -c "source /etc/hestiacp/hestia.conf; source $HESTIA/func/main.sh; source_conf $HESTIA/conf/hestia.conf
			source $HESTIA/func/git.sh; user=$user; USER_DATA=$data
			restore_git_conf $user $domain2 $src; echo survived"
	}
	for bad in "s|GIT_REPO='[^']*'|GIT_REPO='ext::sh -c id'|" "s|GIT_BRANCH='[^']*'|GIT_BRANCH='-x'|" \
		"s|GIT_PATH='[^']*'|GIT_PATH='../../x'|" "s|GIT_MODE='[^']*'|GIT_MODE='.*'|" \
		"s|GIT_MODE='[^']*'|GIT_MODE='\$(touch $src/pwned)'|" "s|GIT_REPO='[^']*'|GIT_REPO=|"; do
		sed "$bad" <<< "$line" > $src/git.conf
		run restore
		assert_output --partial 'invalid settings in backup'
		assert_output --partial 'survived'
	done
	assert_not_exist $src/pwned
	run v-list-web-domain-git $user $domain2
	assert_failure $E_NOTEXIST

	# A link instead of a key and foreign lines in the history
	echo "$line" > $src/git.conf
	ln -s /etc/shadow $src/git.key
	c=$(printf 'a%.0s' {1..40})
	{
		echo "COMMIT='$c' SUBJECT='ok' TYPE='deploy' RESULT='success' TIME='10:00:00' DATE='2026-01-01'"
		echo "COMMIT='\$(id)' SUBJECT='bad' TYPE='deploy' RESULT='success' TIME='10:00:00' DATE='2026-01-01'"
		echo "COMMIT='$c' SUBJECT='bad' TYPE='deploy' RESULT='success' TIME='10:00:00' DATE='2026-01-01' USER='x'"
	} > $src/git.history
	run restore
	assert_output --partial 'add the new one to the repository'
	assert_output --partial "git deployment of $domain2 restored"
	run bash -c "v-list-web-domain-git $user $domain2 json | jq -r '.[].HISTORY[].SUBJECT, .[].KEY'"
	assert_line ok
	refute_line bad
	assert_line --partial 'ssh-ed25519 '
}

@test "GIT: Delete web domain" {
	key2=$HOMEDIR/$user/.ssh/hestia-git-$domain2
	assert_file_exist $key2
	run v-delete-web-domain $user $domain2
	assert_success
	assert_not_exist $key2
	assert_not_exist $data/git/$domain2.history
	run grep -c "DOMAIN='$domain2'" $data/git.conf
	assert_output 0
}

@test "GIT: Delete deployment" {
	run v-delete-web-domain-git $user $domain
	assert_success
	refute_output
	assert_not_exist $mirror
	assert_not_exist $key
	assert_not_exist $key.pub
	assert_not_exist $data/git/$domain.history
	assert_not_exist $data/git/$domain.log
	assert_not_exist $HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_git
	assert_file_exist $docroot/new.php
	run v-list-web-domain-git $user $domain
	assert_failure $E_NOTEXIST
}

@test "GIT: Cleanup" {
	run v-delete-user $user
	assert_success
	userdel -r $gituser
}
