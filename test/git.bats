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

@test "GIT: Delete deployment" {
	run v-delete-web-domain-git $user $domain
	assert_success
	refute_output
	assert_not_exist $mirror
	assert_not_exist $key
	assert_not_exist $key.pub
	assert_not_exist $data/git/$domain.history
	assert_not_exist $data/git/$domain.log
	assert_file_exist $docroot/index.php
	run v-list-web-domain-git $user $domain
	assert_failure $E_NOTEXIST
	# The other domain is not affected
	run v-list-web-domain-git $user $domain2
	assert_success
}

@test "GIT: Cleanup" {
	run v-delete-user $user
	assert_success
	userdel -r $gituser
}
