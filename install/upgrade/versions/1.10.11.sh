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

upgrade_config_set_value 'UPGRADE_UPDATE_WEB_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_DNS_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_FILEMANAGER_CONFIG' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_MAIL_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_REBUILD_USERS' 'false'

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

# HTTP/3 (QUIC): set "reuseport" once per IP in /etc/nginx/conf.d/<ip>.conf instead of in
# the first domain config on that IP. Before, the option disappeared whenever that domain
# was deleted, suspended or moved to another template, and nginx workers then dropped
# QUIC packets meant for each other, so HTTP/3 page loads stalled.
if { [ "$WEB_SYSTEM" = "nginx" ] || [ "$PROXY_SYSTEM" = "nginx" ]; } \
	&& nginx -V 2>&1 | grep -q 'http_v3_module'; then
	echo "[ * ] Moving HTTP/3 (QUIC) reuseport option to the nginx IP configuration"
	# shellcheck source=/usr/local/hestia/func/domain.sh
	source $HESTIA/func/domain.sh

	quic_bak_dir="$(mktemp -d)"
	quic_changed=()
	quic_keep_hooks='no'
	for ip_conf in "$HESTIA"/data/ips/*; do
		ip="$(basename "$ip_conf")"
		ip_conf="/etc/nginx/conf.d/$ip.conf"
		[ -f "$ip_conf" ] || continue
		quic_first="${#quic_changed[@]}"
		for conf in "$ip_conf" $(grep -lsE "^\s*listen\s+${ip//./\\.}:[0-9]+\s+quic\s+reuseport\b" "$HOMEDIR"/*/conf/web/*/nginx.ssl.conf); do
			cp -p "$conf" "$quic_bak_dir/${#quic_changed[@]}"
			quic_changed+=("$conf")
			if [ "$conf" != "$ip_conf" ]; then
				sed -i -E "s/^(\s*listen\s+${ip//./\\.}:[0-9]+\s+quic)\s+reuseport\b/\1/" "$conf"
			fi
		done
		process_quic_reuseport_ip "$ip_conf"
		# The IP config did not get the option: leave it in the domain config
		if ! grep -qE '^\s*listen\s+\S+\s+quic\s+reuseport\b' "$ip_conf"; then
			for ((i = quic_first; i < ${#quic_changed[@]}; i++)); do
				cp -p "$quic_bak_dir/$i" "${quic_changed[$i]}"
			done
			# Keep the old hooks while no other nginx config sets it for this IP
			# (a custom file in /etc/nginx; domain configs are linked from conf.d/domains)
			if ! grep -rqsE --exclude-dir=domains "^\s*listen\s+${ip//./\\.}:[0-9]+\s+quic\s+reuseport\b" /etc/nginx/; then
				quic_keep_hooks='yes'
			fi
		fi
	done

	if nginx -t > /dev/null 2>&1; then
		# Remove the old per-template hooks that added reuseport to a single domain,
		# once every IP has the option outside the domain configs
		if [ "$quic_keep_hooks" = 'no' ]; then
			for conf in wordpress-http3 wordpress-disable-xmlrpc-http3 wordpress_mu_subdir-http3; do
				conf="$HESTIA/data/templates/web/nginx/php-fpm/$conf.sh"
				if grep -qs 'quic reuseport' "$conf"; then
					rm -f "$conf"
				fi
			done
		else
			echo "[ ! ] Not every IP got the HTTP/3 reuseport option, keeping the old template hooks"
		fi
		# Reload only when a configuration was actually changed
		for i in "${!quic_changed[@]}"; do
			if ! cmp -s "$quic_bak_dir/$i" "${quic_changed[$i]}"; then
				systemctl reload nginx
				break
			fi
		done
	else
		echo "[ ! ] nginx configuration test failed, restoring previous HTTP/3 configuration"
		for i in "${!quic_changed[@]}"; do
			cp -p "$quic_bak_dir/$i" "${quic_changed[$i]}"
		done
		add_upgrade_message "HTTP/3: the QUIC reuseport option could not be moved to /etc/nginx/conf.d/<ip>.conf because the nginx configuration test failed. Your previous configuration was restored. Run 'nginx -t' for details."
	fi
	rm -rf "$quic_bak_dir"
	unset ip ip_conf conf quic_bak_dir quic_changed quic_first quic_keep_hooks i
fi

# HTTP/3 (QUIC) runs over UDP, but the firewall only opened TCP 443. Servers that
# already serve HTTP/3 (for example with the wordpress-http3 templates) had their
# QUIC packets dropped, so browsers showed QUIC errors before falling back to
# HTTP/2. Open UDP 443 when nginx serves HTTP/3 on any domain.
if [ -n "$FIREWALL_SYSTEM" ] && [ "$FIREWALL_SYSTEM" != "no" ] \
	&& nginx -V 2>&1 | grep -q 'http_v3_module' \
	&& grep -lsE '^\s*listen\s+\S+\s+quic\b' "$HOMEDIR"/*/conf/web/*/nginx.ssl.conf* > /dev/null; then
	# shellcheck source=/usr/local/hestia/func/domain.sh
	source $HESTIA/func/domain.sh
	echo "[ * ] Opening UDP port 443 in the firewall for HTTP/3"
	add_web_http3_firewall_rule 443
fi
