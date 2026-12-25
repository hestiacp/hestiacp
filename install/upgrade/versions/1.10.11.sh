#!/bin/bash

# Hestia Control Panel upgrade script for target version 1.10.11

#######################################################################################
#######                      Place additional commands below.                   #######
#######################################################################################
####### upgrade_config_set_value only accepts true or false.                    #######
#######                                                                         #######
####### Pass through information to the end user in case of a issue or problem  #######
#######                                                                         #######
####### Use add_upgrade_message "My message here" to include a message          #######
####### in the upgrade notification email. Example:                             #######
#######                                                                         #######
####### add_upgrade_message "My message here"                                   #######
#######                                                                         #######
####### You can use \n within the string to create new lines.                   #######
#######################################################################################

# Stock php-fpm templates (default.tpl, socket.tpl, no-php.tpl, PHP-*_*.tpl) now use listen.owner = www-data
upgrade_config_set_value 'UPGRADE_UPDATE_WEB_TEMPLATES' 'true'
upgrade_config_set_value 'UPGRADE_UPDATE_DNS_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_FILEMANAGER_CONFIG' 'false'
# nginx webmail proxy templates (default, default_snappymail) now run PHP directly instead of proxying to Apache2
upgrade_config_set_value 'UPGRADE_UPDATE_MAIL_TEMPLATES' 'true'
# Rebuild domains so existing Apache2 vhosts get the fcgi:// catch-all ProxyPassMatch worker,
# nginx proxy vhosts include phpMyAdmin/phpPgAdmin and webmail vhosts use the new templates
upgrade_config_set_value 'UPGRADE_REBUILD_USERS' 'true'

# Restore vsftpd jails removed when users were switched to a login shell.
if [ "$FTP_SYSTEM" = 'vsftpd' ] && grep -qxF 'local_root=/srv/jail/%u' /etc/vsftpd.conf; then
	echo "[ * ] Restoring FTP jails for users with a login shell..."
	if ! hestia_users=$("$BIN/v-list-users" list); then
		echo "Error: could not list Hestia users for FTP jail recovery" >&2
		exit 1
	fi
	while IFS= read -r user; do
		[ -n "$user" ] || continue
		user_shell=$(getent passwd "$user" | cut -d: -f7)
		if [ -n "$user_shell" ] && [[ ! "$user_shell" =~ (rssh|nologin)$ ]]; then
			if ! "$BIN/v-add-user-sftp-jail" "$user" no; then
				echo "Error: could not restore the FTP jail for $user" >&2
				exit 1
			fi
		fi
	done <<< "$hestia_users"
fi

# Spread out Hestia automatic updates: only touch the job when it is active
# and still on the old fixed default time (41 4), so custom times are kept.
hestiaweb_cron="/var/spool/cron/crontabs/hestiaweb"
if [ -f "$hestiaweb_cron" ] && grep -qE '^41 4 \* \* \* sudo /usr/local/hestia/bin/v-update-sys-hestia-all' "$hestiaweb_cron"; then
	echo "[ * ] Spreading out Hestia automatic update schedule..."
	min=$(generate_password '012345' '2')
	hour=$(generate_password '123456' '1')
	sed -i -E "s|^41 4 (\* \* \* sudo /usr/local/hestia/bin/v-update-sys-hestia-all)|$min $hour \1|" "$hestiaweb_cron"
fi

# Repair grants affected by the 1.10.10 migration on MySQL with partial_revokes.
if [ -f "$HESTIA/conf/mysql.conf" ]; then
	echo "[ * ] Repairing MySQL database grants"
	if ! (
		source "$HESTIA/func/db.sh"
		mysql_migrate_legacy_db_grants
	); then
		echo "[ ! ] Some MySQL database grants could not be repaired; see the upgrade log"
		add_upgrade_message "Some MySQL database grants could not be repaired. Check the upgrade log for affected databases and connection errors."
	fi
fi

# Override sury ProtectHome=read-only so Apache can write to /home
if [ "$WEB_SYSTEM" = "apache2" ] && ! grep -qs "^ProtectHome=no" /etc/systemd/system/apache2.service.d/hestia.conf; then
	echo "[ * ] Adding ProtectHome=no override to Apache2 service..."
	mkdir -p /etc/systemd/system/apache2.service.d
	echo -e "[Service]\nProtectHome=no" > /etc/systemd/system/apache2.service.d/hestia.conf
	systemctl daemon-reload > /dev/null 2>&1
	systemctl restart apache2 > /dev/null 2>&1
fi

# Allow the ftp client (tnftp AppArmor profile) to read/write backup archives
if ! (
	source "$HESTIA/func/backup.sh"
	add_tnftp_apparmor_rules "$BACKUP"
); then
	add_upgrade_message "The AppArmor rules for ftp backups could not be added or loaded. Check the upgrade log and the files /etc/apparmor.d/tnftp and /etc/apparmor.d/local/tnftp."
fi

# Start checking every X-Spam-Status header for the spam folder
# A message can bring its own "X-Spam-Status: No" before the "Yes" that Exim
# adds, and $h_X-Spam-Status: joins them with newlines, so match "Yes" at the
# start of any line instead of only the first one.
fix_exim_spam_status_multiline() {
	local _xss_conf="/etc/exim4/exim4.conf.template"
	local _xss_filter="/etc/exim4/system.filter"
	local _xss_new

	# Spam subject tag: only the unchanged default line
	if [ -f "$_xss_filter" ] && grep -qxF 'if $h_X-Spam-Status: matches ^[Yy]es' "$_xss_filter"; then
		echo "[ * ] Checking every X-Spam-Status header in the Exim system filter"
		sed -i 's/^if \$h_X-Spam-Status: matches \^\[Yy\]es$/if $h_X-Spam-Status: matches "(?m)^[Yy]es"/' "$_xss_filter"
	fi

	# Spam folder router (localuser_spam). Already applied or changed: stay silent
	if [ ! -f "$_xss_conf" ] || ! grep -qF '{$h_X-Spam-Status:}{\N^Yes\N}{yes}{no}' "$_xss_conf"; then
		return 0
	fi

	echo "[ * ] Checking every X-Spam-Status header for the Exim spam folder"
	_xss_new=$(mktemp) || return 1
	sed 's/{\$h_X-Spam-Status:}{\\N^Yes\\N}{yes}{no}/{$h_X-Spam-Status:}{\\N(?m)^Yes\\N}{yes}{no}/' "$_xss_conf" > "$_xss_new"

	# Check the new configuration before using it
	if ! exim4 -C "$_xss_new" -bV > /dev/null 2>&1; then
		rm -f "$_xss_new"
		echo "[ ! ] Exim does not accept the new spam folder check, nothing was changed"
		return 1
	fi

	# Keeps a copy in exim4.conf.template.vst.back and puts it back if Exim
	# fails to restart
	if ! $BIN/v-change-sys-service-config "$_xss_new" exim4 yes > /dev/null 2>&1; then
		rm -f "$_xss_new"
		echo "[ ! ] Exim failed to restart with the new spam folder check, the previous configuration was restored"
		$BIN/v-restart-service exim4 > /dev/null 2>&1
		return 1
	fi
	rm -f "$_xss_new"
	return 0
}

if ! fix_exim_spam_status_multiline; then
	add_upgrade_message "The spam folder check in /etc/exim4/exim4.conf.template could not be updated to read every X-Spam-Status header. Mail keeps working as before. Check the upgrade log for details."
fi
unset -f fix_exim_spam_status_multiline 2> /dev/null || true

# End checking every X-Spam-Status header for the spam folder

# Start allowing local submissions in Exim HELO checks
fix_exim_helo_local_submissions() {
	local _xhl_conf="${1:-/etc/exim4/exim4.conf.template}"
	local _xhl_old _xhl_add _xhl_new _xhl_pat _xhl_newpat _xhl_rep _xhl_bak

	if [ ! -f "$_xhl_conf" ]; then
		return 1
	fi

	# Already fixed: nothing to apply, so stay silent
	if grep -Eq '^\s*accept\s+hosts\s*=\s*:\s*\+relay_from_hosts\s*$' "$_xhl_conf"; then
		return 0
	fi

	echo "[ + ] Allowing local submissions in Exim HELO checks"

	# ---------- ANCHOR TEXT (rule 1, already in place) ----------
	# It is NOT rewritten: it is only used to locate where to insert.
	# Only the tokens and their order matter; whitespace (spaces, tabs,
	# newlines, blank lines) is matched flexibly.
	_xhl_old=$(
		cat << 'EOF'
acl_check_mail:

  # 1. HELO is mandatory (applies to authenticated clients too)
  deny    condition = ${if eq{$sender_helo_name}{}}
          message   = HELO required before MAIL
EOF
	)

	# ---------- TEXT TO INSERT right after rule 1 ----------
	_xhl_add=$(
		cat << 'EOF'
  # 1b. Local submissions (sendmail -bs) and trusted relay hosts
  #     skip the HELO/DNS checks below
  accept  hosts     = : +relay_from_hosts
EOF
	)

	# Expected result, only used to verify the insertion
	_xhl_new="${_xhl_old}

${_xhl_add}"

	# ---------- Build a whitespace-tolerant ERE from a block of text ----------
	_xhl_build_pattern() {
		local _xhl_body
		_xhl_body=$(printf '%s\n' "$1" \
			| tr -s '[:space:]' '\n' \
			| sed 's/[][\\.*^$(){}|+?\/]/\\&/g' \
			| awk 'NF { printf "%s%s", (n++ ? "[[:space:]]+" : ""), $0 }')
		printf '(^|\\n)%s([[:space:]]|$)' "$_xhl_body"
	}

	# ---------- Apply the config and restart Exim ----------
	# Returns 0 only if everything (generate config, validate, restart) works.
	_xhl_apply_and_restart_exim() {
		if ! update-exim4.conf &> /dev/null; then
			echo "[ ! ] Exim configuration update failed"
			return 1
		fi
		if ! exim4 -bV &> /dev/null; then
			echo "[ ! ] Exim configuration validation failed"
			return 1
		fi
		if ! systemctl restart exim4 &> /dev/null; then
			echo "[ ! ] Exim restart failed"
			return 1
		fi
		sleep 2
		if ! systemctl is-active --quiet exim4 &> /dev/null; then
			echo "[ ! ] Exim is not active after restart"
			return 1
		fi
		return 0
	}

	_xhl_pat=$(_xhl_build_pattern "$_xhl_old")
	_xhl_newpat=$(_xhl_build_pattern "$_xhl_new")

	# Replacement: "&" keeps the matched rule 1 exactly as it is, then the
	# new block is appended. Escape \, & and / and turn newlines into \n
	_xhl_rep=$(printf '%s' "$_xhl_add" | sed -z 's/[\\&\/]/\\&/g; s/\n/\\n/g')
	_xhl_rep="&\\n${_xhl_rep}\\n"

	# ---------- Check that the original block exists ----------
	if ! sed -zE "/$_xhl_pat/!q1" "$_xhl_conf" > /dev/null 2>&1; then
		echo "[ ! ] Exim rule 1 anchor block does NOT match in $_xhl_conf"
		echo "[ ! ] Nothing was modified."
		return 1
	fi

	# ---------- Backup with date and acl_check_mail ----------
	_xhl_bak="${_xhl_conf}.$(date +%Y%m%d-%H%M%S).acl_check_mail.bak"
	if ! cp -p -- "$_xhl_conf" "$_xhl_bak"; then
		echo "[ ! ] Could not create backup. Nothing was modified."
		return 1
	fi
	echo "[ + ] Backup created: $_xhl_bak"

	# ---------- Insertion (first match only) ----------
	if ! sed -zE -i "s/$_xhl_pat/$_xhl_rep/" "$_xhl_conf"; then
		echo "[ ! ] Exim insertion failed, restoring backup"
		cp -p -- "$_xhl_bak" "$_xhl_conf" && echo "[ + ] Exim backup restored"
		return 1
	fi

	# ---------- Verify the new block was applied ----------
	if sed -zE "/$_xhl_newpat/!q1" "$_xhl_conf" > /dev/null 2>&1; then
		echo "[ + ] Exim insertion done successfully"
	else
		echo "[ ! ] Exim verification failed, restoring backup"
		cp -p -- "$_xhl_bak" "$_xhl_conf" && echo "[ + ] Exim backup restored"
		return 1
	fi

	# ---------- Regenerate config and restart Exim ----------
	echo "[ + ] Regenerating configuration and restarting Exim"
	if _xhl_apply_and_restart_exim; then
		echo "[ + ] Exim restarted successfully with the new configuration"
		return 0
	fi

	# ---------- Failure: restore backup and retry ----------
	echo "[ ! ] Could not restart Exim with the new configuration"
	echo "[ + ] Restoring backup"
	if cp -p -- "$_xhl_bak" "$_xhl_conf"; then
		echo "[ + ] Exim backup restored: $_xhl_bak"
	else
		echo "[ ! ] Could not restore backup: $_xhl_bak"
		return 1
	fi

	echo "[ + ] Retrying Exim restart with the original configuration"
	if _xhl_apply_and_restart_exim; then
		echo "[ + ] Exim restarted successfully with the original configuration"
	else
		echo "[ ! ] Exim still fails to restart with the original configuration"
		echo "[ ! ] Check: journalctl -u exim4 / /var/log/exim4/mainlog"
	fi
	return 1
}

fix_exim_helo_local_submissions || echo "[ ! ] Exim local submissions fix was not applied"
unset -f fix_exim_helo_local_submissions _xhl_build_pattern _xhl_apply_and_restart_exim 2> /dev/null || true

# End allowing local submissions in Exim HELO checks

# Start RFC 3834 checks for mailbox autoreplies
# Existing setups keep their old exim4.conf.template: add the same lines as
# the install templates to the autoreplay router and the userautoreply transport.
fix_exim_autoreply_rfc3834() {
	local _xar_conf="${1:-/etc/exim4/exim4.conf.template}"
	local _xar_cond _xar_once_plain _xar_once_lookup _xar_new

	if [ ! -f "$_xar_conf" ]; then
		return 0
	fi

	# Already applied: nothing to do, so stay silent
	if grep -q 'def:h_List-Id:' "$_xar_conf"; then
		return 0
	fi

	echo "[ * ] Adding RFC 3834 checks to Exim autoreplies"

	_xar_cond=$(
		cat << 'EOF'
  # RFC 3834: do not auto-reply to bounces, automatic or bulk mail, mailing lists or spam
  condition = ${if or{ \
      {eq{$sender_address}{}} \
      {match{$sender_address_local_part}{\N(?i)^(mailer-daemon|postmaster|no-?reply|do-?not-?reply|bounces?)([-+.].*)?$\N}} \
      {and{{def:h_Auto-Submitted:}{!match{$h_Auto-Submitted:}{\N(?i)^\s*no\s*$\N}}}} \
      {match{$h_Precedence:}{\N(?i)\b(bulk|list|junk)\b\N}} \
      {def:h_List-Id:} \
      {def:h_List-Unsubscribe:} \
      {match{$h_X-Spam-Status:}{\N(?m)^Yes\N}} \
    }{no}{yes}}
EOF
	)
	# Templates for Exim 4.94 and later look up the domain and the account,
	# so the file name is untainted
	_xar_once_plain='/var/spool/exim4/autoreply.${local_part}@$domain'
	_xar_once_lookup='/var/spool/exim4/autoreply.${extract{1}{:}{${lookup{$local_part}lsearch{/etc/exim4/domains/${lookup{$domain}dsearch{/etc/exim4/domains/}}/accounts}}}}@${lookup{$domain}dsearch{/etc/exim4/domains/}}'

	_xar_new=$(mktemp) || return 1

	# Insert after the "condition = ${if exists{" line of autoreplay and after
	# the "to =" line of userautoreply. Fail unless each is found exactly once.
	if ! XAR_COND="$_xar_cond" XAR_ONCE_PLAIN="$_xar_once_plain" XAR_ONCE_LOOKUP="$_xar_once_lookup" awk '
		/^[^[:space:]#][^[:space:]]*:[[:space:]]*$/ { block = $1 }
		{ print }
		block == "autoreplay:" && $1 == "condition" && index($0, "${if exists{") {
			print ENVIRON["XAR_COND"]
			cond++
		}
		block == "userautoreply:" && $1 == "file" { lookup = index($0, "dsearch") }
		block == "userautoreply:" && $1 == "to" {
			print "  # At most one auto-reply per sender and per day for each mailbox"
			print "  once = " (lookup ? ENVIRON["XAR_ONCE_LOOKUP"] : ENVIRON["XAR_ONCE_PLAIN"])
			print "  once_repeat = 1d"
			once++
		}
		END { exit !(cond == 1 && once == 1) }
	' "$_xar_conf" > "$_xar_new"; then
		rm -f "$_xar_new"
		echo "[ ! ] Exim autoreply router or transport not found as expected, nothing was changed"
		return 1
	fi

	# Check the new configuration before using it
	if ! exim4 -C "$_xar_new" -bV > /dev/null 2>&1; then
		rm -f "$_xar_new"
		echo "[ ! ] Exim does not accept the new autoreply configuration, nothing was changed"
		return 1
	fi

	# Keeps a copy in exim4.conf.template.vst.back and puts it back if Exim
	# fails to restart
	if ! $BIN/v-change-sys-service-config "$_xar_new" exim4 yes > /dev/null 2>&1; then
		rm -f "$_xar_new"
		echo "[ ! ] Exim failed to restart with the autoreply checks, the previous configuration was restored"
		$BIN/v-restart-service exim4 > /dev/null 2>&1
		return 1
	fi
	rm -f "$_xar_new"
	return 0
}

if ! fix_exim_autoreply_rfc3834; then
	add_upgrade_message "The RFC 3834 checks for mail autoreplies could not be added to /etc/exim4/exim4.conf.template. Autoreplies keep working as before. Check the upgrade log for details."
fi
unset -f fix_exim_autoreply_rfc3834 2> /dev/null || true

# End RFC 3834 checks for mailbox autoreplies

# Restrict permissions of existing Restic configuration files (#5965)
if [[ -f "$HESTIA/conf/restic.conf" ]] && [[ ! -L "$HESTIA/conf/restic.conf" ]]; then
	chmod 660 -- "$HESTIA/conf/restic.conf"
fi
for restic_conf in "$HESTIA"/data/users/*/restic.conf; do
	if [[ -f "$restic_conf" ]] && [[ ! -L "$restic_conf" ]]; then
		chmod 600 -- "$restic_conf"
	fi
done
unset restic_conf

# Compose HTML messages by default in Roundcube, unless an admin already set htmleditor
if [[ -f /etc/roundcube/config.inc.php ]] && [[ ! -L /etc/roundcube/config.inc.php ]]; then
	if ! grep -qE "^[[:space:]]*\\\$config\[[\"']htmleditor[\"']\]" /etc/roundcube/config.inc.php; then
		echo "[ * ] Setting Roundcube to compose HTML messages by default..."
		if grep -qE '^[[:space:]]*\?>[[:space:]]*$' /etc/roundcube/config.inc.php; then
			# Insert before the closing PHP tag
			sed -i '/^[[:space:]]*?>[[:space:]]*$/i \
// Compose HTML messages by default, except when replying to plain text messages\
$config["htmleditor"] = 4;' /etc/roundcube/config.inc.php
		else
			printf '\n// Compose HTML messages by default, except when replying to plain text messages\n$config["htmleditor"] = 4;\n' >> /etc/roundcube/config.inc.php
		fi
	fi
fi

# Start warning about the legacy API authentication for the DNS cluster
# Syncing the DNS cluster with a user/password or a key generated with
# v-generate-api-key will be dropped in 1.11. Warn when this server is part
# of a DNS cluster: a master (dns-cluster.conf is present) or a slave (a user
# has DNS zones with SLAVE='yes').
check_dns_cluster_legacy_api() {
	local _dcl_admin="${ROOT_USER:-admin}"
	local _dcl_msg _dcl_cluster="no"

	# Master: dns-cluster.conf is present
	if [ -s "$HESTIA/conf/dns-cluster.conf" ]; then
		_dcl_cluster="yes"
	fi
	# Slave: a user has DNS zones with SLAVE='yes'
	if grep -qsF "SLAVE='yes'" "$HESTIA"/data/users/*/dns.conf; then
		_dcl_cluster="yes"
	fi

	if [ "$_dcl_cluster" != "yes" ]; then
		return 0
	fi

	echo "[ ! ] Syncing the DNS cluster via the API with a user/password or API key will be dropped in the next 1.11 release Make sure to use the new API system with fine-grained access control (access keys) instead."
	_dcl_msg="Syncing the DNS cluster via the API with a user and password, or with a key generated with v-generate-api-key, will be dropped in the next 1.11 release. Make sure to use the new API system with fine-grained access control (access keys) instead."

	add_upgrade_message "Warning: $_dcl_msg"
	$BIN/v-add-user-notification "$_dcl_admin" "Warning: DNS cluster sync" "<p>$_dcl_msg</p><p><a href=\"https://hestiacp.com/docs/server-administration/dns.html\" target=\"_blank\">More info</a></p>" > /dev/null 2>&1
}

check_dns_cluster_legacy_api
unset -f check_dns_cluster_legacy_api 2> /dev/null || true

# Apache normally sits behind nginx, which already blocks hidden files. Keep the
# same protection if the Apache backend is reached directly on ports 8080/8443.
if [ "$WEB_SYSTEM" = "apache2" ]; then
	echo "[ * ] Blocking direct access to dotenv files in Apache"
	mkdir -p /etc/apache2/conf.d
	cp -f $HESTIA_INSTALL_DIR/apache2/hestia-dotenv.conf /etc/apache2/conf.d/
fi

# The comment of an access key could hold line breaks, and a line of it could
# replace the owner and the permissions of the key. Key files are read correctly
# now. Tell the administrator about keys that were created that way.
if [ -d "$HESTIA/data/access-keys" ]; then
	access_keys_found=''
	for access_key_file in "$HESTIA/data/access-keys/"*; do
		[ -f "$access_key_file" ] || continue
		if grep -qvE "^([A-Z_]+='[^']*')?$" "$access_key_file"; then
			access_key_owner=$(grep -m1 "^USER='" "$access_key_file" | cut -f 2 -d \')
			access_keys_found+="${access_key_file##*/} (created by ${access_key_owner:-unknown})"$'\n'
		fi
	done
	if [ -n "$access_keys_found" ]; then
		echo "[ ! ] Found access keys with a comment of several lines:"
		echo "$access_keys_found"
		add_upgrade_message "Security notice\n\nThe upgrade found access keys with a comment of several lines. Before this version a user could use such a comment to make a key belong to another user, with other permissions. These keys belong to the user who created them again. Delete those you don't know, and check the server if you did not create them yourself:\n\n${access_keys_found//$'\n'/\\n}"
	fi
fi

# Mail domain configuration directories ($HOMEDIR/<user>/conf/mail/<domain>) were
# writable by group mail, and dovecot runs the mail processes of every user with
# that group. The web server includes the webmail configuration from these
# directories as root, so only root may add files to them.
if [[ "$MAIL_SYSTEM" =~ exim ]]; then
	echo "[ * ] Removing the write access of group mail to the mail domain configuration directories"
	# shellcheck source=/usr/local/hestia/func/domain.sh
	source $HESTIA/func/domain.sh
	mail_conf_moved=''
	# Owners of the files Hestia creates there. find stops with an error on a
	# user name that doesn't exist.
	mail_conf_owners=(-user root)
	for mail_conf_owner in Debian-exim exim dovecot; do
		if id -u "$mail_conf_owner" > /dev/null 2>&1; then
			mail_conf_owners+=(-o -user "$mail_conf_owner")
		fi
	done
	for mail_conf_user in $("$BIN/v-list-users" list); do
		[ -f "$HESTIA/data/users/$mail_conf_user/mail.conf" ] || continue
		for mail_conf_domain in $(grep -o "^DOMAIN='[^']*'" "$HESTIA/data/users/$mail_conf_user/mail.conf" | cut -f 2 -d \'); do
			[ -d "$HOMEDIR/$mail_conf_user/conf/mail/$mail_conf_domain" ] || continue
			mail_conf_found=$(
				user="$mail_conf_user"
				domain="$mail_conf_domain"
				set_mail_domain_conf_permissions || exit 0
				# The web server loads *.conf* files from this directory. One that
				# belongs to another owner was placed there by a user: move it away
				# before the web server is restarted.
				cd_user_dir "$user" "conf/mail/$domain" || exit 0
				find . -maxdepth 1 ! -type d -name '*.conf*' ! \( "${mail_conf_owners[@]}" \) -print0 \
					| while IFS= read -r -d '' mail_conf_file; do
						mail_conf_dest="$HESTIA_BACKUP/mail-conf/$user/$domain"
						if (umask 077 && mkdir -p "$mail_conf_dest") && mv -f -- "$mail_conf_file" "$mail_conf_dest/"; then
							echo "$HOMEDIR/$user/conf/mail/$domain/${mail_conf_file#./}"
						fi
					done
			)
			if [ -n "$mail_conf_found" ]; then
				mail_conf_moved+="$mail_conf_found"$'\n'
			fi
		done
	done
	if [ -n "$mail_conf_moved" ]; then
		echo "[ ! ] Moved configuration files that Hestia did not create to $HESTIA_BACKUP/mail-conf/:"
		echo "$mail_conf_moved"
		add_upgrade_message "Security notice\n\nThe upgrade found web server configuration files in mail domain configuration directories that Hestia did not create, and moved them to $HESTIA_BACKUP/mail-conf/. Before this version a user could place such a file there to have the web server load it as root. Check these files, and check the server if you did not create them yourself:\n\n${mail_conf_moved//$'\n'/\\n}"
	fi
fi

#----------------------------------------------------------#
#                       PHP-FPM                            #
#----------------------------------------------------------#

if [ "$WEB_BACKEND" = "php-fpm" ]; then
	for php_fpm_dir in /etc/php/*/fpm; do
		[ -d "$php_fpm_dir/pool.d" ] || continue
		php_version=$(basename "$(dirname "$php_fpm_dir")")

		echo "[ * ] Hardening PHP $php_version FPM (OPcache isolation, socket ownership)"

		# Isolate OPcache between pools and restrict the OPcache API
		if [ -d "$php_fpm_dir/conf.d" ]; then
			cp -f "$HESTIA_INSTALL_DIR/php-fpm/99-hestia-opcache-isolation.ini" \
				"$php_fpm_dir/conf.d/99-hestia-opcache-isolation.ini"
		fi

		# Socket must be owned by www-data, not by the (unprivileged) pool user,
		# so the user can not change the socket permissions. Covers www.conf,
		# dummy.conf and every generated domain pool.
		for pool_conf in "$php_fpm_dir"/pool.d/*.conf; do
			[ -f "$pool_conf" ] || continue
			sed -i -E 's/^([[:space:]]*listen\.owner[[:space:]]*=).*/\1 www-data/' "$pool_conf"
		done
	done

	# Custom php-fpm templates are not overwritten by v-update-web-templates
	for fpm_tpl in "$HESTIA/data/templates/web/php-fpm/"*.tpl; do
		[ -f "$fpm_tpl" ] || continue
		if grep -qE '^;?listen\.owner[[:space:]]*=[[:space:]]*%user%' "$fpm_tpl"; then
			sed -i -E 's/^(;?listen\.owner[[:space:]]*=[[:space:]]*)%user%/\1www-data/' "$fpm_tpl"
		fi
	done
	# PHP-FPM services are restarted at the end of the upgrade (UPGRADE_RESTART_SERVICES)
fi

# The www pool and its secrets only exist when php-fpm serves the admin tools.
if [ "$WEB_BACKEND" = "php-fpm" ]; then

	# Restrict the www pool (phpMyAdmin, phpPgAdmin, webmail) with open_basedir and give it
	# private temp and session folders that other users can not write to
	www_conf_updated="no"
	for www_conf in /etc/php/*/fpm/pool.d/www.conf; do
		[ -f "$www_conf" ] || continue
		if [ "$www_conf_updated" = "no" ]; then
			echo "[ * ] Restricting the www PHP-FPM pool (phpMyAdmin, phpPgAdmin, webmail)"
			mkdir -p /var/lib/hestiamail/tmp /var/lib/hestiamail/sessions
			chown -R hestiamail:hestiamail /var/lib/hestiamail
			chmod 700 /var/lib/hestiamail /var/lib/hestiamail/tmp /var/lib/hestiamail/sessions
			www_conf_updated="yes"
		fi
		cp -f "$HESTIA_INSTALL_DIR/php-fpm/www.conf" "$www_conf"
	done

	# Rotate the secrets the www pool (phpMyAdmin, phpPgAdmin, webmail) can read. Other users
	# could get to them through the shared OPcache or by running code in this pool, so they
	# may have leaked already.
	# Restart the www pool first: until then it still runs with OPcache enabled and would
	# put the new secrets in the shared memory as well.
	for www_conf in /etc/php/*/fpm/pool.d/www.conf; do
		[ -f "$www_conf" ] || continue
		php_version=$(basename "$(dirname "$(dirname "$(dirname "$www_conf")")")")
		if ! $BIN/v-restart-web-backend 'yes' "$php_version" > /dev/null 2>&1; then
			echo "[ ! ] PHP $php_version FPM could not be restarted before rotating the phpMyAdmin and webmail secrets"
			add_upgrade_message "PHP $php_version FPM could not be restarted before the phpMyAdmin and webmail secrets were rotated, so the new ones may be exposed to other users on this server.\nFix the error shown by 'php-fpm$php_version -t', restart php$php_version-fpm and rotate the Single Sign-On keys again with 'v-delete-sys-pma-sso' and 'v-add-sys-pma-sso'. Also change the MySQL passwords of the pma, roundcube and snappymail users, in MySQL and in their configuration."
		fi
	done

	if [ -n "$PHPMYADMIN_KEY" ] || [ -f /usr/share/phpmyadmin/hestia-sso.php ]; then
		echo "[ * ] Rotating the phpMyAdmin SSO keys"
		$BIN/v-delete-sys-pma-sso quiet > /dev/null 2>&1
		if ! $BIN/v-add-sys-pma-sso quiet > /dev/null 2>&1; then
			echo "[ ! ] phpMyAdmin SSO could not be reinstalled"
			add_upgrade_message "phpMyAdmin: Single Sign-On could not be reinstalled while rotating its keys and may be disabled.\nOnce phpMyAdmin and the API are available, run 'v-delete-sys-pma-sso' and then 'v-add-sys-pma-sso'."
		fi
	fi

	# Set password $2 for all accounts (user@host) of the local MySQL user $1
	# Runs in a subshell: mysql_connect overwrites globals (USER, HOST, ...) and may exit
	change_app_mysql_password() (
		source "$HESTIA/func/db.sh"
		notify='no'
		mysql_connect 'localhost' > /dev/null
		accounts=''
		while IFS= read -r account_host; do
			[ -n "$account_host" ] || continue
			accounts="$accounts${accounts:+, }'$1'@'$account_host' IDENTIFIED BY '$(mysql_sql_escape "$2")'"
		done < <(mysql_query_raw "SELECT Host FROM mysql.user WHERE User='$1'")
		[ -n "$accounts" ] && mysql_query "ALTER USER $accounts" > /dev/null
	)

	# Replace a secret in config file $1 with a random one of $3 characters. $2 is a regex
	# with three groups: the text before the secret, the secret and the text after it.
	# With $4 the secret is the password of that MySQL user, which is changed as well.
	rotate_config_secret() {
		local file="$1" regex="$2" length="$3" db_user="$4" old_secret new_secret
		# The webmail user owns some of these folders, never follow a symlink as root
		if [ ! -f "$file" ] || [ -L "$file" ]; then
			return 1
		fi
		old_secret=$(sed -nE "s~$regex.*~\2~p" "$file" | tail -n1)
		[ -n "$old_secret" ] || return 1
		new_secret=$(generate_password 'A-Za-z0-9' "$length")
		if [ -n "$db_user" ]; then
			change_app_mysql_password "$db_user" "$new_secret" || return 1
		fi
		# Pass the script as a file, arguments are visible to all users in the process list
		sed -i -E -f <(printf 's~%s~\\1%s\\3~\n' "$regex" "$new_secret") "$file"
		if [[ "$(< "$file")" != *"$new_secret"* ]]; then
			[ -n "$db_user" ] && change_app_mysql_password "$db_user" "$old_secret"
			return 1
		fi
	}

	# Print the SnappyMail database password, or replace it with $SM_DB_PASS when that is set.
	# Fails if SnappyMail does not use the database created by Hestia. Runs as the webmail
	# user, because that user owns the SnappyMail code.
	snappymail_db_password() {
		setpriv --reuid hestiamail --regid www-data --clear-groups php -r '
		$_ENV["SNAPPYMAIL_INCLUDE_AS_API"] = true;
		require_once "/var/lib/snappymail/index.php";
		$config = \RainLoop\Api::Config();
		$dsn = $config->Get("contacts", "pdo_dsn", "");
		if (
			$config->Get("contacts", "pdo_user", "") !== "snappymail" ||
			!preg_match("/host=(127\.0\.0\.1|localhost);.*dbname=snappymail$/", $dsn)
		) {
			exit(1);
		}
		$password = getenv("SM_DB_PASS");
		if (!$password) {
			echo $config->Get("contacts", "pdo_password", "");
			exit(0);
		}
		$config->Set("contacts", "pdo_password", $password);
		exit($config->Save() ? 0 : 1);
	' 2> /dev/null
	}

	rotate_snappymail_secret() {
		local old_secret new_secret
		old_secret=$(snappymail_db_password) && [ -n "$old_secret" ] || return 1
		new_secret=$(generate_password)
		change_app_mysql_password 'snappymail' "$new_secret" || return 1
		SM_DB_PASS="$new_secret" snappymail_db_password > /dev/null
		if [ "$(snappymail_db_password)" != "$new_secret" ]; then
			change_app_mysql_password 'snappymail' "$old_secret"
			return 1
		fi
	}

	rotate_failed=''
	if [ -f /etc/phpmyadmin/config.inc.php ]; then
		echo "[ * ] Rotating the phpMyAdmin secrets"
		rotate_config_secret /etc/phpmyadmin/config.inc.php \
			"^([[:space:]]*\\\$cfg\[['\"]blowfish_secret['\"]\][[:space:]]*=[[:space:]]*['\"])([^'\"]+)(['\"])" 32 \
			|| rotate_failed="$rotate_failed\n- phpMyAdmin: blowfish_secret in /etc/phpmyadmin/config.inc.php"
		if grep -qs "\['controluser'\] = 'pma'" /etc/phpmyadmin/conf.d/01-localhost.php; then
			rotate_config_secret /etc/phpmyadmin/conf.d/01-localhost.php \
				"^([[:space:]]*\\\$cfg\['Servers'\]\[\\\$i\]\['controlpass'\][[:space:]]*=[[:space:]]*')([^']+)(')" 16 'pma' \
				|| rotate_failed="$rotate_failed\n- phpMyAdmin: password of the MySQL user pma, controlpass in /etc/phpmyadmin/conf.d/01-localhost.php"
		fi
	fi
	if [ -f /etc/roundcube/config.inc.php ]; then
		echo "[ * ] Rotating the Roundcube secrets"
		rotate_config_secret /etc/roundcube/config.inc.php \
			"^([[:space:]]*\\\$config\[['\"]db_dsnw['\"]\][[:space:]]*=[[:space:]]*['\"]mysql://roundcube:)([^@'\"]+)(@localhost/roundcube['\"])" 16 'roundcube' \
			|| rotate_failed="$rotate_failed\n- Roundcube: password of the MySQL user roundcube, db_dsnw in /etc/roundcube/config.inc.php"
		rotate_config_secret /etc/roundcube/config.inc.php \
			"^([[:space:]]*\\\$config\[['\"]des_key['\"]\][[:space:]]*=[[:space:]]*['\"])([^'\"]+)(['\"])" 24 \
			|| rotate_failed="$rotate_failed\n- Roundcube: des_key (24 characters) in /etc/roundcube/config.inc.php"
	fi
	# Keep SnappyMail's SALT.php: the passwords that users saved for additional accounts
	# and contact sync can't be decrypted anymore with a new one
	if [ -f /var/lib/snappymail/index.php ]; then
		echo "[ * ] Rotating the SnappyMail database password"
		rotate_snappymail_secret \
			|| rotate_failed="$rotate_failed\n- SnappyMail: password of the MySQL user snappymail, pdo_password in the contacts section of /var/lib/snappymail/data/_data_/_default_/configs/application.ini"
	fi
	if [ -n "$rotate_failed" ]; then
		echo -e "[ ! ] Some secrets could not be rotated:$rotate_failed"
		add_upgrade_message "The following secrets may have been exposed to other users on this server and could not be rotated automatically. Please change them manually:$rotate_failed"
	fi
	unset -f change_app_mysql_password rotate_config_secret snappymail_db_password rotate_snappymail_secret
	unset rotate_failed
fi

#----------------------------------------------------------#
#                       Apache2                            #
#----------------------------------------------------------#

if [ "$WEB_SYSTEM" = "apache2" ] && [ "$WEB_BACKEND" = "php-fpm" ] && [ -d /etc/apache2/conf.d ]; then
	if [ "$PROXY_SYSTEM" = "nginx" ]; then
		# phpMyAdmin, phpPgAdmin and webmail are now served by nginx only. Apache2 no
		# longer has any handler that points to the www pool (/run/php/www.sock).
		echo "[ * ] Moving phpMyAdmin, phpPgAdmin and webmail from Apache2 to nginx"
		rm -f /etc/apache2/conf.d/phpmyadmin.inc /etc/apache2/conf.d/phppgadmin.inc
		if [ -f /etc/apache2/conf.d/hestia-event.conf ]; then
			cp -f "$HESTIA_INSTALL_DIR/apache2/hestia-event.conf" /etc/apache2/conf.d/hestia-event.conf
		fi

		# nginx proxy vhosts now include these files. Always install the current
		# version (it adds "index index.php", which the proxy vhosts do not set)
		if [ -d /usr/share/phpmyadmin ]; then
			cp -f "$HESTIA_INSTALL_DIR/nginx/phpmyadmin.inc" /etc/nginx/conf.d/phpmyadmin.inc
			sed -i "s|%pma_alias%|${DB_PMA_ALIAS:-phpmyadmin}|g" /etc/nginx/conf.d/phpmyadmin.inc
		fi
		if [ -d /usr/share/phppgadmin ]; then
			cp -f "$HESTIA_INSTALL_DIR/nginx/phppgadmin.inc" /etc/nginx/conf.d/phppgadmin.inc
			sed -i "s|%pga_alias%|${DB_PGA_ALIAS:-phppgadmin}|g" /etc/nginx/conf.d/phppgadmin.inc
		fi

		# Custom nginx proxy templates are not overwritten by v-update-web-templates
		custom_proxy_tpls=""
		for proxy_tpl in "$HESTIA/data/templates/web/nginx/"*.tpl "$HESTIA/data/templates/web/nginx/"*.stpl; do
			[ -f "$proxy_tpl" ] || continue
			# Skip stock templates (they are updated by v-update-web-templates)
			[ -f "$HESTIA_INSTALL_DIR/templates/web/nginx/$(basename "$proxy_tpl")" ] && continue
			grep -q "proxy_pass" "$proxy_tpl" || continue
			grep -q "phpmyadmin.inc" "$proxy_tpl" && continue
			custom_proxy_tpls="$custom_proxy_tpls $(basename "$proxy_tpl")"
		done
		if [ -n "$custom_proxy_tpls" ]; then
			add_upgrade_message "nginx: phpMyAdmin and phpPgAdmin are now served by nginx instead of Apache2.\nThe following custom nginx proxy templates do not include them, so /${DB_PMA_ALIAS:-phpmyadmin} and /${DB_PGA_ALIAS:-phppgadmin} will not work on domains using them:\n${custom_proxy_tpls}\nAdd these lines before the last include in each template and rebuild the domains:\ninclude /etc/nginx/conf.d/phpmyadmin.inc*;\ninclude /etc/nginx/conf.d/phppgadmin.inc*;"
		fi
	else
		# Without an nginx proxy, phpMyAdmin, phpPgAdmin and webmail stay on Apache2,
		# served by the shared www pool. Keep the global PHP handler on that pool (the
		# webmail vhosts depend on it) and (re)install the admin tool includes so they
		# keep working. /usr/share/phpmyadmin and /usr/share/phppgadmin are outside every
		# user's docroot, so no tenant .htaccess can reach them; the weaker point is only
		# that Apache2 can reach the www pool at all.
		# Always write the handler: the 1.9.1 upgrade may have installed the new file.
		echo "[ * ] Keeping phpMyAdmin, phpPgAdmin and webmail on Apache2 (no nginx proxy)"
		if [ -f /etc/apache2/conf.d/hestia-event.conf ]; then
			sed -e '/^[[:space:]]*#/d' -e 's|/run/php/hestia-php-disabled.sock|/run/php/www.sock|' \
				"$HESTIA_INSTALL_DIR/apache2/hestia-event.conf" > /etc/apache2/conf.d/hestia-event.conf
		fi
		if [ -d /usr/share/phpmyadmin ]; then
			cp -f "$HESTIA_INSTALL_DIR/pma/apache.conf" /etc/apache2/conf.d/phpmyadmin.inc
			sed -i "s|%pma_alias%|${DB_PMA_ALIAS:-phpmyadmin}|g" /etc/apache2/conf.d/phpmyadmin.inc
		fi
		if [ -d /usr/share/phppgadmin ]; then
			cp -f "$HESTIA_INSTALL_DIR/pga/phppgadmin.conf" /etc/apache2/conf.d/phppgadmin.inc
			sed -i "s|%pga_alias%|${DB_PGA_ALIAS:-phppgadmin}|g" /etc/apache2/conf.d/phppgadmin.inc
		fi
		add_upgrade_message "Apache2: this server does not use nginx as a proxy. phpMyAdmin, phpPgAdmin and webmail keep working, but Apache2 can still reach the PHP-FPM pool they run in, so the isolation is weaker than with nginx in front of Apache2."
	fi

	# Custom Apache2 templates are not overwritten either, so domains using them are
	# not pinned to their own PHP-FPM pool until the admin adds the worker
	custom_apache_tpls=""
	for apache_tpl in "$HESTIA/data/templates/web/apache2/php-fpm/"*.tpl "$HESTIA/data/templates/web/apache2/php-fpm/"*.stpl; do
		[ -f "$apache_tpl" ] || continue
		[ -f "$HESTIA_INSTALL_DIR/templates/web/apache2/php-fpm/$(basename "$apache_tpl")" ] && continue
		grep -qE '^[[:space:]]*ProxyPassMatch[[:space:]].*%backend_lsnr%\|fcgi://\$1' "$apache_tpl" && continue
		custom_apache_tpls="$custom_apache_tpls $(basename "$apache_tpl")"
	done
	if [ -n "$custom_apache_tpls" ]; then
		echo "[ ! ] Custom Apache2 templates without PHP-FPM pool isolation:$custom_apache_tpls"
		add_upgrade_message "Apache2: the following custom web templates do not have the new PHP-FPM pool isolation:\n${custom_apache_tpls}\nUntil they are updated, users with a domain on one of these templates can route PHP requests to another user's PHP-FPM pool.\nCopy the ProxyPassMatch line from $HESTIA/data/templates/web/apache2/php-fpm/default.tpl (and default.stpl) to the same place in each template, below the FilesMatch block, and rebuild the domains with 'v-rebuild-web-domains USER'."
	fi

	# The fcgi:// catch-all ProxyPassMatch worker in the web templates that pins
	# every PHP-FPM request to the domain's own pool needs Apache2 2.4.63 or newer
	# (PR 69233, PR 69235/69260). Older versions silently ignore it.
	apache_version=$(apache2ctl -v 2> /dev/null | sed -n 's|^Server version: Apache/\([0-9.]*\).*|\1|p')
	if [ -z "$apache_version" ]; then
		echo "[ ! ] Unable to determine the Apache2 version"
		add_upgrade_message "Apache2: unable to determine the installed Apache2 version.\nThe PHP-FPM pool isolation in the web templates requires Apache2 2.4.63 or newer. Please check with 'apache2ctl -v' and upgrade Apache2 if needed."
	elif dpkg --compare-versions "$apache_version" lt "2.4.63"; then
		echo "[ ! ] Apache2 $apache_version is older than 2.4.63, PHP-FPM pool isolation is not active"
		add_upgrade_message "Apache2: version $apache_version is installed. The PHP-FPM pool isolation in the web templates requires Apache2 2.4.63 or newer and is ignored by this version.\nUntil Apache2 is upgraded, a user can route PHP requests to another user's PHP-FPM pool via .htaccess.\nPlease upgrade Apache2 (Hestia uses the packages.sury.org/apache2 repository on Debian and ppa:ondrej/apache2 on Ubuntu)."
	fi
fi
