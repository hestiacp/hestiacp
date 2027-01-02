#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - Rebuild Function Library                           #
#                                                                           #
#===========================================================================#

# User account rebuild
rebuild_user_conf() {

	sanitize_config_file "user"

	# Get user variables
	source_conf "$USER_DATA/user.conf"

	# Creating user data files
	chmod 770 $USER_DATA
	chmod 660 $USER_DATA/user.conf
	touch $USER_DATA/backup.conf
	chmod 660 $USER_DATA/backup.conf
	touch $USER_DATA/history.log
	chmod 660 $USER_DATA/history.log
	touch $USER_DATA/stats.log
	chmod 660 $USER_DATA/stats.log

	# Update FNAME LNAME to NAME
	if [ -z "$NAME" ]; then
		NAME="$FNAME $LNAME"
		if [ -z $FNAME ]; then NAME=""; fi

		sed -i "s/FNAME='$FNAME'/NAME='$NAME'/g" $USER_DATA/user.conf
		sed -i "/LNAME='$LNAME'/d" $USER_DATA/user.conf
	fi
	if [ -z "${TWOFA+x}" ]; then
		sed -i "/RKEY/a TWOFA=''" $USER_DATA/user.conf
	fi
	if [ -z "${QRCODE+x}" ]; then
		sed -i "/TWOFA/a QRCODE=''" $USER_DATA/user.conf
	fi
	if [ -z "${PHPCLI+x}" ]; then
		sed -i "/QRCODE/a PHPCLI=''" $USER_DATA/user.conf
	fi
	if [ -z "${ROLE+x}" ]; then
		sed -i "/PHPCLI/a ROLE='user'" $USER_DATA/user.conf
	fi
	if [ -z "${THEME+x}" ]; then
		sed -i "/LANGUAGE/a THEME=''" $USER_DATA/user.conf
	fi
	if [ -z "${PREF_UI_SORT+x}" ]; then
		sed -i "/NOTIFICATIONS/a PREF_UI_SORT='name'" $USER_DATA/user.conf
	fi
	if [ -z "${LOGIN_DISABLED+x}" ]; then
		sed -i "/PREF_UI_SORT/a LOGIN_DISABLED=''" $USER_DATA/user.conf
	fi
	if [ -z "${LOGIN_USE_IPLIST+x}" ]; then
		sed -i "/LOGIN_DISABLED/a LOGIN_USE_IPLIST=''" $USER_DATA/user.conf
	fi
	if [ -z "${LOGIN_ALLOW_IPS+x}" ]; then
		sed -i "/LOGIN_USE_IPLIST/a LOGIN_ALLOW_IPS=''" $USER_DATA/user.conf
	fi
	if [ -z "${RATE_LIMIT+x}" ]; then
		sed -i "/MAIL_ACCOUNTS/a RATE_LIMIT='200'" $USER_DATA/user.conf
	fi
	if [ -z "${U_BACKUPS_INCREMENTAL+x}" ]; then
		sed -i "/^U_BACKUPS=/a U_BACKUPS_INCREMENTAL='0'" "$USER_DATA/user.conf"
	fi
	# Run template trigger
	if [ -x "$HESTIA/data/packages/$PACKAGE.sh" ]; then
		$HESTIA/data/packages/$PACKAGE.sh "$user" "$CONTACT" "$NAME"
	fi

	# Rebuild user
	shell=$(grep -w "$SHELL" /etc/shells | head -n1)
	id "$user" &> /dev/null || /usr/sbin/useradd "$user" -s "$shell" -c "$CONTACT" \
		-m -d "$HOMEDIR/$user" > /dev/null 2>&1

	# Add a general group for normal users created by Hestia
	if [ -z "$(grep "^hestia-users:" /etc/group)" ]; then
		groupadd --system "hestia-users"
	fi

	# Add membership to hestia-users group to non-admin users
	if [ "$user" = "$ROOT_USER" ]; then
		setfacl -m "g:$ROOT_USER:r-x" "$HOMEDIR/$user"
	else
		usermod -a -G "hestia-users" "$user"
		setfacl -m "u:$user:r-x" "$HOMEDIR/$user"
	fi
	setfacl -m "g:hestia-users:---" "$HOMEDIR/$user"

	# Update user shell
	/usr/bin/chsh -s "$shell" "$user" &> /dev/null

	# Update password
	chmod u+w /etc/shadow
	sed -i "s|^$user:[^:]*:|$user:$MD5:|" /etc/shadow
	chmod u-w /etc/shadow

	# Building directory tree
	if [ -e "$HOMEDIR/$user/conf" ]; then
		chattr -i $HOMEDIR/$user/conf > /dev/null 2>&1
	fi

	# Create default writeable folders
	mkdir -p \
		$HOMEDIR/$user/conf \
		$HOMEDIR/$user/.config \
		$HOMEDIR/$user/.cache \
		$HOMEDIR/$user/.local \
		$HOMEDIR/$user/.composer \
		$HOMEDIR/$user/.vscode-server \
		$HOMEDIR/$user/.ssh \
		$HOMEDIR/$user/.npm \
		$HOMEDIR/$user/.wp-cli
	chmod a+x $HOMEDIR/$user
	chmod a+x $HOMEDIR/$user/conf
	chown --no-dereference $user:$user \
		$HOMEDIR/$user \
		$HOMEDIR/$user/.config \
		$HOMEDIR/$user/.cache \
		$HOMEDIR/$user/.local \
		$HOMEDIR/$user/.composer \
		$HOMEDIR/$user/.vscode-server \
		$HOMEDIR/$user/.ssh \
		$HOMEDIR/$user/.npm \
		$HOMEDIR/$user/.wp-cli
	chown root:root $HOMEDIR/$user/conf

	$BIN/v-add-user-sftp-jail "$user"

	# Update disk pipe
	sed -i "/ $user$/d" $HESTIA/data/queue/disk.pipe
	echo "$BIN/v-update-user-disk $user" >> $HESTIA/data/queue/disk.pipe

	# WEB
	if [ -n "$WEB_SYSTEM" ] && [ "$WEB_SYSTEM" != 'no' ]; then
		mkdir -p $USER_DATA/ssl
		chmod 770 $USER_DATA/ssl
		touch $USER_DATA/web.conf
		chmod 660 $USER_DATA/web.conf
		if ! grep -qw "$user" "$HESTIA/data/queue/traffic.pipe"; then
			echo "$BIN/v-update-web-domains-traff $user" \
				>> "$HESTIA/data/queue/traffic.pipe"
		fi
		echo "$BIN/v-update-web-domains-disk $user" \
			>> $HESTIA/data/queue/disk.pipe

		if [[ -L "$HOMEDIR/$user/web" ]]; then
			rm $HOMEDIR/$user/web
		fi
		mkdir -p $HOMEDIR/$user/conf/web/$domain
		mkdir -p $HOMEDIR/$user/web
		mkdir -p $HOMEDIR/$user/tmp
		chmod 751 $HOMEDIR/$user/conf/web
		# Change owner and mode of the verified directories themselves, a path
		# based chmod would follow a symlink swapped in by the user. web has
		# to be owned by root, so the user can't replace the domain directories.
		(cd_user_dir "$user" "web" && chown "root:$user" . && chmod 751 .)
		(cd_user_dir "$user" "tmp" && chown "$user:$user" . && chmod 700 .)
		if [ "$create_user" = "yes" ]; then
			$BIN/v-rebuild-web-domains $user $restart
		fi
	fi

	# DNS
	if [ -n "$DNS_SYSTEM" ] && [ "$DNS_SYSTEM" != 'no' ]; then
		mkdir -p $USER_DATA/dns
		chmod 770 $USER_DATA/dns
		touch $USER_DATA/dns.conf
		chmod 660 $USER_DATA/dns.conf

		mkdir -p $HOMEDIR/$user/conf/dns
		chmod 771 $HOMEDIR/$user/conf/dns
		if [ "$DNS_SYSTEM" = 'named' ]; then
			dns_group='named'
		else
			dns_group='bind'
		fi
		chown $dns_group:$dns_group $HOMEDIR/$user/conf/dns
		if [ "$create_user" = "yes" ]; then
			$BIN/v-rebuild-dns-domains $user $restart
		fi
	fi

	if [ -n "$MAIL_SYSTEM" ] && [ "$MAIL_SYSTEM" != 'no' ]; then
		mkdir -p $USER_DATA/mail
		chmod 770 $USER_DATA/mail
		touch $USER_DATA/mail.conf
		chmod 660 $USER_DATA/mail.conf
		echo "$BIN/v-update-mail-domains-disk $user" \
			>> $HESTIA/data/queue/disk.pipe

		if [[ -L "$HOMEDIR/$user/mail" ]]; then
			rm $HOMEDIR/$user/mail
		fi
		mkdir -p $HOMEDIR/$user/conf/mail/$domain
		mkdir -p $HOMEDIR/$user/mail
		# Same as for web: verified directory, owned by root
		(cd_user_dir "$user" "mail" && chown root . && chmod 751 .)
		chmod 751 $HOMEDIR/$user/conf/mail
		if [ "$create_user" = "yes" ]; then
			$BIN/v-rebuild-mail-domains $user
		fi
	fi

	if [ -n "$DB_SYSTEM" ] && [ "$DB_SYSTEM" != 'no' ]; then
		touch $USER_DATA/db.conf
		chmod 660 $USER_DATA/db.conf
		echo "$BIN/v-update-databases-disk $user" >> $HESTIA/data/queue/disk.pipe

		if [ "$create_user" = "yes" ]; then
			$BIN/v-rebuild-databases $user
		fi
	fi

	if [ -n "$CRON_SYSTEM" ] && [ "$CRON_SYSTEM" != 'no' ]; then
		touch $USER_DATA/cron.conf
		chmod 660 $USER_DATA/cron.conf

		if [ "$create_user" = "yes" ]; then
			$BIN/v-rebuild-cron-jobs $user $restart
		fi
	fi

	# Set immutable flag
	chattr +i $HOMEDIR/$user/conf > /dev/null 2>&1
}

# WEB domain rebuild
rebuild_web_domain_conf() {

	# Ensure that global domain folders are available
	if [ ! -d /etc/$WEB_SYSTEM/conf.d/domains ]; then
		mkdir -p /etc/$WEB_SYSTEM/conf.d/domains
	fi
	if [ ! -d /etc/$PROXY_SYSTEM/conf.d/domains ]; then
		mkdir -p /etc/$PROXY_SYSTEM/conf.d/domains
	fi

	syshealth_repair_web_config
	get_domain_values 'web'

	# IPv4 address of the domain (empty for IPv6-only domains)
	local_ip=''
	if [ -n "$IP" ]; then
		is_ip_valid $IP
	fi

	# IPv6 address of the domain (dual-stack or IPv6-only). Addresses that are
	# not available on this server (e.g. after a restore) are skipped.
	local_ipv6=''
	if [ -n "$IP6" ] && [ -f "$HESTIA/data/ips/$IP6" ]; then
		local_ipv6="$IP6"
	fi

	# Fall back to the first available address if none is assigned
	if [ -z "$local_ip" ] && [ -z "$local_ipv6" ]; then
		if [ -n "$(get_user_ips)" ] || [ -z "$(get_user_ip6s)" ]; then
			get_user_ip
		else
			get_user_ipv6
		fi
	fi
	prepare_web_domain_values

	# Skip only this domain if its PHP-FPM pool is missing. The subshell keeps
	# check_result from ending the rebuild of the user's other domains.
	(
		check_web_backend "$WEB_SYSTEM" "$TPL.tpl"
		[ "$SSL" = 'yes' ] && check_web_backend "$WEB_SYSTEM" "$TPL.stpl"
		if [ -n "$PROXY_SYSTEM" ] && [ -n "$PROXY" ]; then
			check_web_backend "$PROXY_SYSTEM" "$PROXY.tpl"
			[ "$SSL" = 'yes' ] && check_web_backend "$PROXY_SYSTEM" "$PROXY.stpl"
		fi
		exit 0
	) || return $?

	# Remove old web configuration files
	if [ -f /etc/$WEB_SYSTEM/conf.d/$domain.conf ]; then
		rm -f /etc/$WEB_SYSTEM/conf.d/$domain*.conf
	fi
	if [ -f /etc/$PROXY_SYSTEM/conf.d/$domain.conf ]; then
		rm -f /etc/$PROXY_SYSTEM/conf.d/$domain*.conf
	fi

	# Verify the root-owned web directory and the domain directory below it, a
	# user who owns $HOMEDIR/$user could swap path components for symlinks.
	# The domain is skipped if its directory can't be verified.
	(cd_user_dir "$user" "web" && chown "root:$user" . && chmod 751 .)
	(
		enter_user_dir "$user" "web" root
		if [ -L "./$domain" ]; then
			check_result "$E_FORBIDEN" "$HOMEDIR/$user/web/$domain is a symlink"
		fi
		if [ ! -d "./$domain" ]; then
			mkdir -- "./$domain"
		fi
		chown --no-dereference "$user:$user" -- "./$domain"
		exit 0
	) || return $?

	# Temporary allow write permissions to owner
	user_exec chmod 751 "$HOMEDIR/$user/web/$domain"

	# Rebuilding domain directories
	if [ -d "$HOMEDIR/$user/web/$domain/document_errors" ]; then
		if [ "$POLICY_SYNC_ERROR_DOCUMENTS" != "no" ]; then
			$BIN/v-delete-fs-directory "$user" "$HOMEDIR/$user/web/$domain/document_errors"
		fi
	fi

	$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/public_html"
	if [ ! -d "$HOMEDIR/$user/web/$domain/document_errors" ]; then
		$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/document_errors"
		# Propagating html skeleton
		user_exec cp -r "$WEBTPL/skel/document_errors/" "$HOMEDIR/$user/web/$domain/"
	fi
	$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/cgi-bin"
	$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/private"
	$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/stats"
	$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/logs"

	# Creating domain logs
	if [ ! -e "/var/log/$WEB_SYSTEM/domains" ]; then
		mkdir -p /var/log/$WEB_SYSTEM/domains
		chmod 771 /var/log/$WEB_SYSTEM/domains
	fi
	touch /var/log/$WEB_SYSTEM/domains/$domain.bytes \
		/var/log/$WEB_SYSTEM/domains/$domain.log \
		/var/log/$WEB_SYSTEM/domains/$domain.error.log

	# Creating symlinks and set ownership relative to the verified directories
	# (skipped if the user replaced a directory with a symlink)
	(
		cd_user_dir "$user" "web/$domain/logs" || exit
		ln -f -s /var/log/$WEB_SYSTEM/domains/$domain.log .
		ln -f -s /var/log/$WEB_SYSTEM/domains/$domain.error.log .
	)
	(
		cd_user_dir "$user" "web/$domain" || exit
		chown --no-dereference "$user:$user" -- . private cgi-bin public_*html
		chown -R --no-dereference "$user:$user" -- document_errors
	)
	chown root:$user /var/log/$WEB_SYSTEM/domains/$domain.*

	# Adding vhost configuration
	conf="$HOMEDIR/$user/conf/web/$domain/$WEB_SYSTEM.conf"
	add_web_config "$WEB_SYSTEM" "$TPL.tpl"

	# Adding SSL vhost configuration
	if [ "$SSL" = 'yes' ]; then
		ssl_file_dir="$HOMEDIR/$user/conf/web/$domain/ssl"
		conf="$HOMEDIR/$user/conf/web/$domain/$WEB_SYSTEM.ssl.conf"
		if [ ! -d "$ssl_file_dir" ]; then
			mkdir -p $ssl_file_dir
		fi
		add_web_config "$WEB_SYSTEM" "$TPL.stpl"
		cp -f $USER_DATA/ssl/$domain.crt \
			$HOMEDIR/$user/conf/web/$domain/ssl/$domain.crt
		cp -f $USER_DATA/ssl/$domain.key \
			$HOMEDIR/$user/conf/web/$domain/ssl/$domain.key
		cp -f $USER_DATA/ssl/$domain.pem \
			$HOMEDIR/$user/conf/web/$domain/ssl/$domain.pem
		if [ -e "$USER_DATA/ssl/$domain.ca" ]; then
			cp -f $USER_DATA/ssl/$domain.ca \
				$HOMEDIR/$user/conf/web/$domain/ssl/$domain.ca
		fi
	fi

	# Refresh HTTPS redirection, HSTS and FastCGI cache if previously enabled.
	# Skip it while the domain or the user is suspended: the v-add-* scripts
	# refuse to run then, so the delete would turn the setting off for good, and
	# it would stay off after the domain is unsuspended. The existing config
	# files are kept.
	if [ "$SUSPENDED" = 'yes' ] || [ "$(get_user_value '$SUSPENDED')" = 'yes' ]; then
		ssl_refresh='no'
	else
		ssl_refresh='yes'
	fi

	if [ "$SSL_FORCE" = 'yes' ] && [ "$ssl_refresh" = 'yes' ]; then
		$BIN/v-delete-web-domain-ssl-force $user $domain no yes
		$BIN/v-add-web-domain-ssl-force $user $domain no yes
	fi

	# Recreate the redirect files if web.conf has a redirect but they are missing
	if [ -n "$REDIRECT" ] && [ "$ssl_refresh" = 'yes' ] \
		&& { [ "$WEB_SYSTEM" = 'nginx' ] || [ "$PROXY_SYSTEM" = 'nginx' ]; } \
		&& [ ! -e "$HOMEDIR/$user/conf/web/$domain/nginx.conf_redirect" ]; then
		$BIN/v-add-web-domain-redirect "$user" "$domain" "$REDIRECT" "${REDIRECT_CODE:-301}" no
	fi

	if [ "$SSL_HSTS" = 'yes' ] && [ "$ssl_refresh" = 'yes' ]; then
		$BIN/v-delete-web-domain-ssl-hsts $user $domain no yes
		$BIN/v-add-web-domain-ssl-hsts $user $domain no yes
	fi
	if [ "$FASTCGI_CACHE" = 'yes' ] && [ "$ssl_refresh" = 'yes' ]; then
		$BIN/v-delete-fastcgi-cache $user $domain
		$BIN/v-add-fastcgi-cache $user $domain "$FASTCGI_DURATION"
	fi

	# Adding proxy configuration
	if [ -n "$PROXY_SYSTEM" ] && [ -n "$PROXY" ]; then
		conf="$HOMEDIR/$user/conf/web/$domain/$PROXY_SYSTEM.conf"
		add_web_config "$PROXY_SYSTEM" "$PROXY.tpl"
		if [ "$SSL" = 'yes' ]; then
			conf="$HOMEDIR/$user/conf/web/$domain/$PROXY_SYSTEM.ssl.conf"
			add_web_config "$PROXY_SYSTEM" "$PROXY.stpl"
		fi
	fi

	# Adding web stats parser
	if [ -n "$STATS" ]; then
		domain_idn=$domain
		format_domain_idn
		cat $WEBTPL/$STATS/$STATS.tpl \
			| sed -e "s|%ip%|$local_ip|g" \
				-e "s|%web_system%|$WEB_SYSTEM|g" \
				-e "s|%domain_idn%|$domain_idn|g" \
				-e "s|%domain%|$domain|g" \
				-e "s|%user%|$user|g" \
				-e "s|%home%|$HOMEDIR|g" \
				-e "s|%alias%|${aliases//,/ }|g" \
				-e "s|%alias_idn%|${aliases_idn//,/ }|g" \
				> $HOMEDIR/$user/conf/web/$domain/$STATS.conf
		if [ "$STATS" == 'awstats' ]; then
			if [ -e "/etc/awstats/$STATS.$domain_idn.conf" ]; then
				rm -f "/etc/awstats/$STATS.$domain_idn.conf"
			fi
			ln -f -s $HOMEDIR/$user/conf/web/$domain/$STATS.conf \
				/etc/awstats/$STATS.$domain_idn.conf
		fi

		webstats="$BIN/v-update-web-domain-stat $user $domain"
		check_webstats=$(grep "$webstats" $HESTIA/data/queue/webstats.pipe)
		if [ -z "$check_webstats" ]; then
			echo "$webstats" >> $HESTIA/data/queue/webstats.pipe
		fi

		if [ -n "$STATS_USER" ]; then
			stats_dir="$HOMEDIR/$user/web/$domain/stats"
			if [ "$WEB_SYSTEM" = 'nginx' ]; then
				echo "auth_basic \"Web Statistics\";" | user_exec tee $stats_dir/auth.conf > /dev/null
				echo "auth_basic_user_file $stats_dir/.htpasswd;" | user_exec tee -a $stats_dir/auth.conf > /dev/null
			else
				echo "AuthUserFile $stats_dir/.htpasswd" | user_exec tee $stats_dir/.htaccess > /dev/null
				echo "AuthName \"Web Statistics\"" | user_exec tee -a $stats_dir/.htaccess > /dev/null
				echo "AuthType Basic" | user_exec tee -a $stats_dir/.htaccess > /dev/null
				echo "Require valid-user" | user_exec tee -a $stats_dir/.htaccess > /dev/null
			fi
			echo "$STATS_USER:$STATS_CRYPT" | user_exec tee $stats_dir/.htpasswd > /dev/null
		fi
	fi

	# Adding ftp users
	if [ -z "$FTP_SHELL" ]; then
		shell=$(which nologin)
		if [ -e "/usr/bin/rssh" ]; then
			shell='/usr/bin/rssh'
		fi
	else
		shell=$FTP_SHELL
	fi
	for ftp_user in ${FTP_USER//:/ }; do
		if [ -z "$(grep ^$ftp_user: /etc/passwd)" ]; then
			position=$(echo $FTP_USER | tr ':' '\n' | grep -n '' \
				| grep ":$ftp_user$" | cut -f 1 -d:)
			ftp_path=$(echo $FTP_PATH | tr ':' '\n' | grep -n '' \
				| grep "^$position:" | cut -f 2 -d :)
			ftp_md5=$(echo $FTP_MD5 | tr ':' '\n' | grep -n '' \
				| grep "^$position:" | cut -f 2 -d :)
			# rebuild S/FTP users
			$BIN/v-delete-web-domain-ftp "$user" "$domain" "$ftp_user"
			# Generate temporary password to add user but update afterwards
			temp_password=$(generate_password)
			$BIN/v-add-web-domain-ftp "$user" "$domain" "${ftp_user##*_}" "$temp_password" "$ftp_path"
			# Updating ftp user password
			chmod u+w /etc/shadow
			sed -i "s|^$ftp_user:[^:]*:|$ftp_user:$ftp_md5:|" /etc/shadow
			chmod u-w /etc/shadow
			#Update web.conf for next rebuild or move
			update_object_value 'web' 'DOMAIN' "$domain" '$FTP_MD5' "$ftp_md5"
		fi
	done

	# Adding http auth protection
	htaccess="$HOMEDIR/$user/conf/web/$domain/htaccess"
	htpasswd="$HOMEDIR/$user/conf/web/$domain/htpasswd"
	docroot="$HOMEDIR/$user/web/$domain/public_html"
	for auth_user in ${AUTH_USER//:/ }; do
		# Parsing auth user variables
		position=$(echo $AUTH_USER | tr ':' '\n' | grep -n '' \
			| grep ":$auth_user$" | cut -f 1 -d:)
		auth_hash=$(echo $AUTH_HASH | tr ':' '\n' | grep -n '' \
			| grep "^$position:" | cut -f 2 -d :)

		# Adding http auth user
		touch $htpasswd
		sed -i "/^$auth_user:/d" $htpasswd
		echo "$auth_user:$auth_hash" >> $htpasswd

		# Adding htaccess password protection
		if [ "$WEB_SYSTEM" = "nginx" ] || [ "$PROXY_SYSTEM" = "nginx" ]; then
			htaccess="$HOMEDIR/$user/conf/web/$domain/nginx.conf_htaccess"
			shtaccess="$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_htaccess"
			if [ ! -f "$htaccess" ]; then
				echo "auth_basic  \"$domain password access\";" > $htaccess
				echo "auth_basic_user_file    $htpasswd;" >> $htaccess
				ln -s $htaccess $shtaccess
				restart_required='yes'
			fi
		else
			htaccess="$HOMEDIR/$user/conf/web/$domain/apache2.conf_htaccess"
			shtaccess="$HOMEDIR/$user/conf/web/$domain/apache2.ssl.conf_htaccess"
			if [ ! -f "$htaccess" ]; then
				echo "<Directory $docroot>" > $htaccess
				echo "    AuthUserFile $htpasswd" >> $htaccess
				echo "    AuthName \"$domain access\"" >> $htaccess
				echo "    AuthType Basic" >> $htaccess
				echo "    Require valid-user" >> $htaccess
				echo "</Directory>" >> $htaccess
				ln -s $htaccess $shtaccess
				restart_required='yes'
			fi
		fi
		chmod 644 $htpasswd $htaccess
		chgrp $user $htpasswd $htaccess
	done

	# domain folder permissions: DOMAINDIR_WRITABLE: default-val:no source:hestia.conf
	DOMAINDIR_MODE=551
	if [ "$DOMAINDIR_WRITABLE" = 'yes' ]; then DOMAINDIR_MODE=751; fi

	# Set folder permissions on the verified directories themselves, a path
	# based chmod would follow a symlink swapped in by the user. Directories
	# the user replaced with a symlink are skipped.
	for web_dir in '' /stats /logs /private /cgi-bin /public_html /public_shtml /document_errors; do
		(cd_user_dir "$user" "web/$domain$web_dir" && chmod 751 .)
	done
	chmod 640 /var/log/$WEB_SYSTEM/domains/$domain.*

	(
		cd_user_dir "$user" "web/$domain" || exit
		chown --no-dereference "$user:www-data" -- public_*html
	)

	# Web domain application service (subshell: app values must not leak)
	if grep -qsF "DOMAIN='$domain' " "$USER_DATA/app.conf"; then
		(
			source "$HESTIA/func/app.sh"
			sync_app_service "$user" "$domain"
		)
	fi
}
# DNS domain rebuild
rebuild_dns_domain_conf() {

	# Get domain values
	get_domain_values 'dns'
	# idn2 fails when the locale is not UTF-8
	domain_idn=$(LC_ALL=C.UTF-8 idn2 --quiet "$domain")

	if [ "$SLAVE" != "yes" ]; then
		# Checking zone file
		if [ ! -e "$USER_DATA/dns/$domain.conf" ]; then
			cat $DNSTPL/$TPL.tpl \
				| sed -e "s/%ip%/$IP/g" \
					-e "s/%domain_idn%/$domain_idn/g" \
					-e "s/%domain%/$domain/g" \
					-e "s/%ns1%/$ns1/g" \
					-e "s/%ns2%/$ns2/g" \
					-e "s/%ns3%/$ns3/g" \
					-e "s/%ns4%/$ns4/g" \
					-e "s/%time%/$TIME/g" \
					-e "s/%date%/$DATE/g" > $USER_DATA/dns/$domain.conf
		fi

		# Sorting records
		sort_dns_records
		if [ "$DNSSEC" = "yes" ]; then
			# Keep the signed zone, it holds the published serial
			rm -f $HOMEDIR/$user/conf/dns/$domain.db.jnl
		else
			#Remove old sign files
			rm -fr $HOMEDIR/$user/conf/dns/$domain.db.*
		fi
		# Updating zone
		update_domain_zone

		# Set permissions
		if [ "$DNS_SYSTEM" = 'named' ]; then
			dns_group='named'
		else
			dns_group='bind'
		fi
		# Set file permissions
		chmod 640 $HOMEDIR/$user/conf/dns/$domain.db
		chown $root:$dns_group $HOMEDIR/$user/conf/dns/$domain.db
	else
		rm -fr $HOMEDIR/$user/conf/dns/$domain.db.*
		chown $dns_group:$dns_group $HOMEDIR/$user/conf/dns/$domain.db
	fi

	# Get dns config path
	if [ -e '/etc/named.conf' ]; then
		dns_conf='/etc/named.conf'
	fi

	if [ -e '/etc/bind/named.conf' ]; then
		dns_conf='/etc/bind/named.conf'
	fi

	# Bind config check
	if [ "$SUSPENDED" = 'yes' ]; then
		rm_string=$(grep -nF "/etc/namedb/$domain.db" $dns_conf | cut -d : -f 1)
		if [ -n "$rm_string" ]; then
			sed -i "$rm_string d" $dns_conf
		fi
		suspended_dns=$((suspended_dns + 1))
	else
		sed -i "/dns\/${domain//./[.]}[.]db/d" $dns_conf
		if [ "$SLAVE" = "yes" ]; then
			named="zone \"$domain_idn\" in {type slave; masters { $MASTER; }; file"
			named="$named \"$HOMEDIR/$user/conf/dns/$domain.db\";};"
			echo "$named" >> $dns_conf
		else
			if [ "$DNSSEC" = "yes" ]; then
				named="zone \"$domain_idn\" in {type master; dnssec-policy default; inline-signing yes; file"
				named="$named \"$HOMEDIR/$user/conf/dns/$domain.db\";};"
				echo "$named" >> $dns_conf
			else
				named="zone \"$domain_idn\" {type master; file"
				named="$named \"$HOMEDIR/$user/conf/dns/$domain.db\";};"
				echo "$named" >> $dns_conf
			fi
		fi
	fi
	user_domains=$((user_domains + 1))
	records=$(wc -l $USER_DATA/dns/$domain.conf | cut -f 1 -d ' ')
	user_records=$((user_records + records))
	update_object_value 'dns' 'DOMAIN' "$domain" '$RECORDS' "$records"

	# Load new config
	/usr/sbin/rndc reconfig > /dev/null 2>&1
	# Reload config
	/usr/sbin/rndc reload $domain > /dev/null 2>&1

	if [ "$DNSSEC" = "yes" ]; then
		# Key consists always out of 5 digits when less is used they are "lost"
		key=$(/usr/sbin/rndc dnssec -status $domain_idn | grep ^key: | cut -f2 -d' ' | numfmt --format='%05.0f' --invalid=ignore)

		if [ ! -d "$USER_DATA/keys/" ]; then
			mkdir -p $USER_DATA/keys/
		fi
		cp /var/cache/bind/K$domain_idn.+013+$key.* $USER_DATA/keys/
		update_object_value 'dns' 'DOMAIN' "$domain" '$KEY' "$key"
	fi
	rndc notify $domain_idn > /dev/null 2>&1
}

# MAIL domain rebuild
rebuild_mail_domain_conf() {
	syshealth_repair_mail_config

	get_domain_values 'mail'
	if [ -z "$DKIM_SELECTOR" ]; then
		update_object_value 'mail' 'DOMAIN' "$domain" '$DKIM_SELECTOR' 'mail'
		DKIM_SELECTOR='mail'
	fi
	if [[ "$domain" = *[![:ascii:]]* ]]; then
		# idn2 fails when the locale is not UTF-8
		domain_idn=$(LC_ALL=C.UTF-8 idn2 --quiet $domain)
	else
		domain_idn=$domain
	fi

	# Inherit web domain local ip address
	unset -v nat ip local_ip domain_ip
	local domain_ip=$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')
	if [ -n "$domain_ip" ]; then
		local local_ip=$(get_real_ip "$domain_ip")
		is_ip_valid "$local_ip" "$user"
	else
		get_user_ip_if_available
	fi

	if [ "$SUSPENDED" = 'yes' ]; then
		SUSPENDED_MAIL=$((SUSPENDED_MAIL + 1))
	fi

	if [ ! -d "$USER_DATA/mail" ]; then
		rm -f $USER_DATA/mail
		mkdir $USER_DATA/mail
	fi

	# Rebuilding exim config structure
	if [[ "$MAIL_SYSTEM" =~ exim ]]; then
		rm -f /etc/$MAIL_SYSTEM/domains/$domain_idn
		mkdir -p $HOMEDIR/$user/conf/mail/$domain
		ln -s $HOMEDIR/$user/conf/mail/$domain \
			/etc/$MAIL_SYSTEM/domains/$domain_idn
		rm -f $HOMEDIR/$user/conf/mail/$domain/accounts
		rm -f $HOMEDIR/$user/conf/mail/$domain/aliases
		rm -f $HOMEDIR/$user/conf/mail/$domain/antispam
		rm -f $HOMEDIR/$user/conf/mail/$domain/reject_spam
		rm -f $HOMEDIR/$user/conf/mail/$domain/antivirus
		rm -f $HOMEDIR/$user/conf/mail/$domain/protection
		rm -f $HOMEDIR/$user/conf/mail/$domain/passwd
		rm -f $HOMEDIR/$user/conf/mail/$domain/fwd_only
		rm -f $HOMEDIR/$user/conf/mail/$domain/ip
		rm -fr $HOMEDIR/$user/conf/mail/$domain/limits
		touch $HOMEDIR/$user/conf/mail/$domain/accounts
		touch $HOMEDIR/$user/conf/mail/$domain/aliases
		touch $HOMEDIR/$user/conf/mail/$domain/passwd
		touch $HOMEDIR/$user/conf/mail/$domain/fwd_only
		touch $HOMEDIR/$user/conf/mail/$domain/limits

		# Setting outgoing ip address
		if [ -n "$local_ip" ] && [ "$U_SMTP_RELAY" != 'true' ]; then
			echo "$local_ip" > $HOMEDIR/$user/conf/mail/$domain/ip
		fi

		# Adding antispam protection
		if [ "$ANTISPAM" = 'yes' ]; then
			touch $HOMEDIR/$user/conf/mail/$domain/antispam
		fi

		# Adding antivirus protection
		if [ "$ANTIVIRUS" = 'yes' ]; then
			touch $HOMEDIR/$user/conf/mail/$domain/antivirus
		fi

		# Adding reject spam protection
		if [ "$REJECT" = 'yes' ]; then
			touch $HOMEDIR/$user/conf/mail/$domain/reject_spam
		fi

		# Adding dkim
		if [ "$DKIM" = 'yes' ]; then
			cp $USER_DATA/mail/$domain.pem \
				$HOMEDIR/$user/conf/mail/$domain/dkim.pem
			dkim_selector=${DKIM_SELECTOR:-mail}
			printf 'selector:%s\n' "$dkim_selector" > "$HOMEDIR/$user/conf/mail/$domain/selector"
		fi

		# Rebuild SMTP Relay configuration
		if [ "$U_SMTP_RELAY" = 'true' ]; then
			$BIN/v-add-mail-domain-smtp-relay $user $domain "$U_SMTP_RELAY_HOST" "$U_SMTP_RELAY_USERNAME" "$U_SMTP_RELAY_PASSWORD" "$U_SMTP_RELAY_PORT"
		fi

		# Removing configuration files if domain is suspended
		if [ "$SUSPENDED" = 'yes' ]; then
			rm -f /etc/$MAIL_SYSTEM/domains/$domain_idn
			rm -f /etc/dovecot/conf.d/domains/$domain_idn.conf
		fi

		# Adding mail directory
		# Operate relative to the verified root-owned mail directory, the user
		# owns $HOMEDIR/$user and could swap "mail" for a symlink at any time
		(
			enter_user_dir "$user" "mail" root
			if [ -L "./$domain_idn" ]; then
				check_result "$E_FORBIDEN" "$HOMEDIR/$user/mail/$domain_idn is a symlink"
			fi
			if [ ! -e "./$domain_idn" ]; then
				mkdir -- "./$domain_idn"
			fi
			chmod 770 -- "./$domain_idn"
			chown -h "$user:mail" -- "./$domain_idn"
		)

		# Webamil client
		if [ "$WEBMAIL" = '' ]; then
			$BIN/v-add-mail-domain-webmail $user $domain 'roundcube' 'no'
		fi

		# Adding catchall email
		dom_aliases=$HOMEDIR/$user/conf/mail/$domain/aliases
		if [ -n "$CATCHALL" ]; then
			echo "*@$domain_idn:$CATCHALL" >> $dom_aliases
		fi
	fi

	# Rebuild domain accounts, also the suspended ones: unsuspending only restores
	# the link of the domain or the password of the account
	accs=0
	dom_disk=0
	# Every account overwrites $SUSPENDED
	local domain_suspended="$SUSPENDED"
	if [ -e "$USER_DATA/mail/$domain.conf" ]; then
		accounts=$(search_objects "mail/$domain" 'SUSPENDED' "*" 'ACCOUNT')
	else
		accounts=''
	fi
	for account in $accounts; do
		((++accs))
		object=$(grep "ACCOUNT='$account'" $USER_DATA/mail/$domain.conf)
		FWD_ONLY='no'
		RATE_LIMIT=''
		parse_object_kv_list "$object"
		# A suspended domain is offline and keeps the passwords
		if [ "$SUSPENDED" = 'yes' ] && [ "$domain_suspended" != 'yes' ]; then
			MD5='SUSPENDED'
		fi

		if [[ "$MAIL_SYSTEM" =~ exim ]]; then
			if [ "$QUOTA" = 'unlimited' ]; then
				QUOTA=0
			fi
			dovecot_version="$(dovecot --version | cut -f -2 -d .)"
			if [[ "$dovecot_version" = "2.4" ]]; then
				str="$account:$MD5:$user:mail::$HOMEDIR/$user/mail/$domain_idn/$account:${QUOTA}:userdb_quota_storage_size=${QUOTA}M"
				echo $str >> $HOMEDIR/$user/conf/mail/$domain/passwd
				userstr="$account:$account:$user:mail:$HOMEDIR/$user/mail/$domain_idn/$account"
				echo $userstr >> $HOMEDIR/$user/conf/mail/$domain/accounts
			else
				str="$account:$MD5:$user:mail::$HOMEDIR/$user:${QUOTA}:userdb_quota_rule=*:storage=${QUOTA}M"
				echo $str >> $HOMEDIR/$user/conf/mail/$domain/passwd
				userstr="$account:$account:$user:mail:$HOMEDIR/$user"
				echo $userstr >> $HOMEDIR/$user/conf/mail/$domain/accounts
			fi
			for malias in ${ALIAS//,/ }; do
				echo "$malias@$domain_idn:$account@$domain_idn" >> $dom_aliases
			done
			if [ -n "$FWD" ]; then
				echo "$account@$domain_idn:$FWD" >> $dom_aliases
			fi
			if [ "$FWD_ONLY" = 'yes' ]; then
				echo "$account" >> $HOMEDIR/$user/conf/mail/$domain/fwd_only
			fi
			user_rate_limit=$(get_object_value 'mail' 'DOMAIN' "$domain" '$RATE_LIMIT')
			if [ -n "$RATE_LIMIT" ]; then
				#user value
				sed -i "/^$account@$domain_idn:/ d" $HOMEDIR/$user/conf/mail/$domain/limits
				echo "$account@$domain_idn:$RATE_LIMIT" >> $HOMEDIR/$user/conf/mail/$domain/limits
			elif [ -n "$user_rate_limit" ]; then
				#revert to account value
				sed -i "/^$account@$domain_idn:/ d" $HOMEDIR/$user/conf/mail/$domain/limits
				echo "$account@$domain_idn:$user_rate_limit" >> $HOMEDIR/$user/conf/mail/$domain/limits
			else
				#revert to system value
				system=$(cat /etc/exim4/limit.conf)
				sed -i "/^$account@$domain_idn:/ d" $HOMEDIR/$user/conf/mail/$domain/limits
				echo "$account@$domain_idn:$system" >> $HOMEDIR/$user/conf/mail/$domain/limits
			fi
		fi
	done

	# Set permissions and ownership
	if [[ "$MAIL_SYSTEM" =~ exim ]]; then
		chmod 660 $USER_DATA/mail/$domain.*
		set_mail_domain_conf_permissions
	fi

	# Add missing SSL configuration flags to existing domains
	# for per-domain SSL migration
	sslcheck=$(grep -F "DOMAIN='$domain'" $USER_DATA/mail.conf | grep SSL)
	if [ -z "$sslcheck" ]; then
		sed -i "s|$domain'|$domain' SSL='no' LETSENCRYPT='no'|g" $USER_DATA/mail.conf
	fi

	# Remove and recreate SSL configuration
	if [ -f "$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.crt" ]; then
		del_mail_ssl_config
		add_mail_ssl_config
		update_object_value 'mail' 'DOMAIN' "$domain" '$SSL' "yes"
	else
		update_object_value 'mail' 'DOMAIN' "$domain" '$SSL' "no"
	fi

	dom_disk=0
	for account in $(search_objects "mail/$domain" 'SUSPENDED' "*" 'ACCOUNT'); do
		home_dir=$HOMEDIR/$user/mail/$domain/$account
		if [ -e "$home_dir" ]; then
			udisk=$(nice -n 19 du -shm $home_dir | cut -f 1)
		else
			udisk=0
		fi
		update_object_value "mail/$domain" 'ACCOUNT' "$account" '$U_DISK' "$udisk"
		dom_disk=$((dom_disk + udisk))
	done

	update_object_value 'mail' 'DOMAIN' "$domain" '$ACCOUNTS' "$accs"
	update_object_value 'mail' 'DOMAIN' "$domain" '$U_DISK' "$dom_disk"

	# Update usage counters
	U_MAIL_ACCOUNTS=$((U_MAIL_ACCOUNTS + accs))
	U_MAIL_DOMAINS=$((U_MAIL_DOMAINS + 1))
	recalc_user_disk_usage
}

# Rebuild MySQL
rebuild_mysql_database() {
	local db_grant
	mysql_connect $HOST
	db_grant=$(mysql_grant_db_name "$DB")
	check_result $? "Unable to determine grant syntax for database $DB"
	mysql_query "CREATE DATABASE \`$DB\` CHARACTER SET $CHARSET" > /dev/null
	if [ "$mysql_fork" = "mysql" ]; then
		# mysql
		mysql_ver_sub=$(echo $mysql_ver | cut -d '.' -f1)
		mysql_ver_sub_sub=$(echo $mysql_ver | cut -d '.' -f2)
		if [ "$mysql_ver_sub" -ge 8 ] || { [ "$mysql_ver_sub" -eq 5 ] && [ "$mysql_ver_sub_sub" -ge 7 ]; }; then
			# mysql >= 5.7
			mysql_query "CREATE USER IF NOT EXISTS \`$DBUSER\`" > /dev/null
			mysql_query "CREATE USER IF NOT EXISTS \`$DBUSER\`@localhost" > /dev/null
			# mysql >= 8, with enabled Print identified with as hex feature
			if [[ "$mysql_ver_sub" -ge 8 && "$MD5" =~ ^0x.* ]]; then
				query="UPDATE mysql.user SET authentication_string=UNHEX('${MD5:2}')"
			else
				query="UPDATE mysql.user SET authentication_string='$MD5'"
			fi
			query="$query WHERE User='$DBUSER'"
		else
			# mysql < 5.7
			query="UPDATE mysql.user SET Password='$MD5' WHERE User='$DBUSER'"
		fi
	else
		# mariadb
		mysql_ver_sub=$(echo $mysql_ver | cut -d '.' -f1)
		mysql_ver_sub_sub=$(echo $mysql_ver | cut -d '.' -f2)
		if [ "$mysql_ver_sub" -eq 5 ]; then
			# mariadb = 5
			mysql_query "CREATE USER \`$DBUSER\`" > /dev/null
			mysql_query "CREATE USER \`$DBUSER\`@localhost" > /dev/null
			query="UPDATE mysql.user SET Password='$MD5' WHERE User='$DBUSER'"
		else
			# mariadb = 10
			mysql_query "CREATE USER IF NOT EXISTS \`$DBUSER\` IDENTIFIED BY PASSWORD '$MD5'" > /dev/null
			mysql_query "CREATE USER IF NOT EXISTS \`$DBUSER\`@localhost IDENTIFIED BY PASSWORD '$MD5'" > /dev/null
			if [ "$mysql_ver_sub_sub" -ge 4 ]; then
				#mariadb >= 10.4
				query="SET PASSWORD FOR '$DBUSER'@'%' = '$MD5';"
				query2="SET PASSWORD FOR '$DBUSER'@'localhost' = '$MD5';"
			else
				#mariadb < 10.4
				query="UPDATE mysql.user SET Password='$MD5' WHERE User='$DBUSER'"
			fi
		fi
	fi
	mysql_revoke_obsolete_db_grants "$DB" "$DBUSER" "$db_grant"
	mysql_query "GRANT ALL ON \`$db_grant\`.* TO \`$DBUSER\`@\`%\`" > /dev/null
	mysql_query "GRANT ALL ON \`$db_grant\`.* TO \`$DBUSER\`@localhost" > /dev/null
	mysql_query "$query" > /dev/null
	if [ ! -z "$query2" ]; then
		mysql_query "$query2" > /dev/null
	fi
	mysql_query "FLUSH PRIVILEGES" > /dev/null
}

# Reassign PostgreSQL object ownership in $DB to $DBUSER (excluding system/extension objects)
fix_pgsql_database_ownership() {
	if [ -z "$DB" ] || [ -z "$DBUSER" ]; then
		return 0
	fi

	psql -h "$HOST" -U "$USER" -p "$PORT" -d "$DB" -v "ON_ERROR_STOP=1" -v "dbuser=$DBUSER" << 'EOF' > /dev/null 2>&1
BEGIN;
SET LOCAL hestia.dbuser = :'dbuser';
DO $$
DECLARE
	target_owner text := current_setting('hestia.dbuser');
	rec record;
BEGIN
	-- Reassign user-created schemas (preserve pg_*, information_schema, extension schemas, and pg_database_owner)
	FOR rec IN
		SELECT n.nspname
		FROM pg_namespace n
		WHERE n.nspname NOT LIKE 'pg\_%' ESCAPE '\'
			AND n.nspname <> 'information_schema'
			AND n.nspowner <> COALESCE(to_regrole('pg_database_owner'), 0)
			AND NOT EXISTS (
				SELECT 1 FROM pg_depend d
				WHERE d.classid = 'pg_namespace'::regclass
					AND d.objid = n.oid
					AND d.deptype = 'e'
			)
	LOOP
		EXECUTE format('ALTER SCHEMA %I OWNER TO %I', rec.nspname, target_owner);
	END LOOP;

	-- Reassign non-extension relations (also transfers SERIAL and IDENTITY sequences)
	FOR rec IN
		SELECT n.nspname, c.relname, c.relkind
		FROM pg_class c
		JOIN pg_namespace n ON n.oid = c.relnamespace
		WHERE n.nspname NOT LIKE 'pg\_%' ESCAPE '\'
			AND n.nspname <> 'information_schema'
			AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
			AND NOT EXISTS (
				SELECT 1 FROM pg_depend d
				WHERE d.classid = 'pg_class'::regclass
					AND d.objid = c.oid
					AND d.deptype = 'e'
			)
	LOOP
		IF rec.relkind IN ('r', 'p') THEN
			EXECUTE format('ALTER TABLE %I.%I OWNER TO %I', rec.nspname, rec.relname, target_owner);
		ELSIF rec.relkind = 'v' THEN
			EXECUTE format('ALTER VIEW %I.%I OWNER TO %I', rec.nspname, rec.relname, target_owner);
		ELSIF rec.relkind = 'm' THEN
			EXECUTE format('ALTER MATERIALIZED VIEW %I.%I OWNER TO %I', rec.nspname, rec.relname, target_owner);
		ELSIF rec.relkind = 'f' THEN
			EXECUTE format('ALTER FOREIGN TABLE %I.%I OWNER TO %I', rec.nspname, rec.relname, target_owner);
		END IF;
	END LOOP;

	-- Reassign standalone non-extension sequences (skip table-owned SERIAL/IDENTITY sequences)
	FOR rec IN
		SELECT n.nspname, c.relname
		FROM pg_class c
		JOIN pg_namespace n ON n.oid = c.relnamespace
		WHERE n.nspname NOT LIKE 'pg\_%' ESCAPE '\'
			AND n.nspname <> 'information_schema'
			AND c.relkind = 'S'
			AND NOT EXISTS (
				SELECT 1 FROM pg_depend d
				WHERE d.classid = 'pg_class'::regclass
					AND d.objid = c.oid
					AND d.deptype IN ('e', 'a', 'i')
			)
	LOOP
		EXECUTE format('ALTER SEQUENCE %I.%I OWNER TO %I', rec.nspname, rec.relname, target_owner);
	END LOOP;

	-- Reassign non-extension user-defined types and domains (exclude internal multirange/table row types)
	FOR rec IN
		SELECT n.nspname, t.typname, t.typtype
		FROM pg_type t
		JOIN pg_namespace n ON n.oid = t.typnamespace
		LEFT JOIN pg_class c ON c.oid = t.typrelid
		WHERE n.nspname NOT LIKE 'pg\_%' ESCAPE '\'
			AND n.nspname <> 'information_schema'
			AND t.typtype IN ('c', 'd', 'e', 'r', 'm')
			AND (t.typrelid = 0 OR c.relkind = 'c')
			AND NOT EXISTS (
				SELECT 1 FROM pg_depend d
				WHERE d.classid = 'pg_type'::regclass
					AND d.objid = t.oid
					AND d.deptype IN ('e', 'i')
			)
	LOOP
		IF rec.typtype = 'd' THEN
			EXECUTE format('ALTER DOMAIN %I.%I OWNER TO %I', rec.nspname, rec.typname, target_owner);
		ELSE
			EXECUTE format('ALTER TYPE %I.%I OWNER TO %I', rec.nspname, rec.typname, target_owner);
		END IF;
	END LOOP;

	-- Reassign non-extension functions, procedures, and aggregates
	FOR rec IN
		SELECT n.nspname, p.proname, p.prokind, pg_get_function_identity_arguments(p.oid) AS args
		FROM pg_proc p
		JOIN pg_namespace n ON n.oid = p.pronamespace
		WHERE n.nspname NOT LIKE 'pg\_%' ESCAPE '\'
			AND n.nspname <> 'information_schema'
			AND p.prokind IN ('f', 'p', 'a')
			AND NOT EXISTS (
				SELECT 1 FROM pg_depend d
				WHERE d.classid = 'pg_proc'::regclass
					AND d.objid = p.oid
					AND d.deptype = 'e'
			)
	LOOP
		IF rec.prokind = 'p' THEN
			EXECUTE format('ALTER PROCEDURE %I.%I(%s) OWNER TO %I', rec.nspname, rec.proname, rec.args, target_owner);
		ELSIF rec.prokind = 'a' THEN
			EXECUTE format('ALTER AGGREGATE %I.%I(%s) OWNER TO %I', rec.nspname, rec.proname, COALESCE(NULLIF(rec.args, ''), '*'), target_owner);
		ELSE
			EXECUTE format('ALTER FUNCTION %I.%I(%s) OWNER TO %I', rec.nspname, rec.proname, rec.args, target_owner);
		END IF;
	END LOOP;
END
$$;
COMMIT;
EOF
}

# Rebuild PostgreSQL
rebuild_pgsql_database() {

	unset PORT
	host_str=$(grep "HOST='$HOST'" $HESTIA/conf/pgsql.conf)
	parse_object_kv_list "$host_str"
	export PGPASSWORD="$PASSWORD"

	if [ -z "$PORT" ]; then PORT=5432; fi
	if [ -z $HOST ] || [ -z $USER ] || [ -z $PASSWORD ] || [ -z $TPL ]; then
		echo "Error: postgresql config parsing failed"
		if [ -n "$SENDMAIL" ]; then
			echo "Can't parse PostgreSQL config" | $SENDMAIL -s "$subj" $email
		fi
		log_event "$E_PARSING" "$ARGUMENTS"
		exit "$E_PARSING"
	fi

	query='SELECT VERSION()'
	psql -h $HOST -U $USER -p $PORT -c "$query" > /dev/null 2>&1
	if [ '0' -ne "$?" ]; then
		echo "Error: Connection failed"
		if [ -n "$SENDMAIL" ]; then
			echo "Database connection to PostgreSQL host $HOST failed" \
				| $SENDMAIL -s "$subj" $email
		fi
		log_event "$E_CONNECT" "$ARGUMENTS"
		exit "$E_CONNECT"
	fi

	psql -h "$HOST" -U "$USER" -p "$PORT" -v "dbuser=$DBUSER" << 'EOF' > /dev/null 2>&1
CREATE ROLE :"dbuser" WITH LOGIN;
EOF

	if [ -n "$MD5" ]; then
		psql -h "$HOST" -U "$USER" -p "$PORT" -v "dbuser=$DBUSER" -v "md5=$MD5" << 'EOF' > /dev/null 2>&1
ALTER ROLE :"dbuser" WITH LOGIN PASSWORD :'md5';
EOF
	else
		psql -h "$HOST" -U "$USER" -p "$PORT" -v "dbuser=$DBUSER" << 'EOF' > /dev/null 2>&1
ALTER ROLE :"dbuser" WITH LOGIN;
EOF
	fi

	if [ "$TPL" = 'template0' ]; then
		psql -h "$HOST" -U "$USER" -p "$PORT" -v "db=$DB" -v "dbuser=$DBUSER" -v "charset=$CHARSET" -v "tpl=$TPL" << 'EOF' > /dev/null 2>&1
CREATE DATABASE :"db" OWNER :"dbuser" ENCODING :'charset' TEMPLATE :"tpl";
EOF
	else
		psql -h "$HOST" -U "$USER" -p "$PORT" -v "db=$DB" -v "dbuser=$DBUSER" -v "tpl=$TPL" << 'EOF' > /dev/null 2>&1
CREATE DATABASE :"db" OWNER :"dbuser" TEMPLATE :"tpl";
EOF
	fi

	psql -h "$HOST" -U "$USER" -p "$PORT" -v "db=$DB" -v "dbuser=$DBUSER" << 'EOF' > /dev/null 2>&1
ALTER DATABASE :"db" OWNER TO :"dbuser";
GRANT ALL PRIVILEGES ON DATABASE :"db" TO :"dbuser";
GRANT CONNECT ON DATABASE template1 TO :"dbuser";
EOF

	fix_pgsql_database_ownership
}

# Import MySQL dump
import_mysql_database() {

	# Validates host config and writes credentials to $mycnf
	mysql_connect "$HOST"
	if [ -f '/usr/bin/mariadb' ]; then
		mariadb --defaults-file="$mycnf" --binary-mode "$DB" < "$1" > /dev/null 2>&1
	else
		mysql --defaults-file="$mycnf" --binary-mode "$DB" < "$1" > /dev/null 2>&1
	fi

}

# Import PostgreSQL dump
import_pgsql_database() {

	unset PORT
	host_str=$(grep "HOST='$HOST'" $HESTIA/conf/pgsql.conf)
	parse_object_kv_list "$host_str"
	export PGPASSWORD="$PASSWORD"

	if [ -z "$PORT" ]; then PORT=5432; fi
	if [ -z $HOST ] || [ -z $USER ] || [ -z $PASSWORD ] || [ -z $TPL ]; then
		echo "Error: postgresql config parsing failed"
		log_event "$E_PARSING" "$ARGUMENTS"
		exit "$E_PARSING"
	fi

	# psql returns 0 on SQL errors. ON_ERROR_STOP can't be used, as our dumps start
	# with DROP statements (pg_dump -c) that always fail on a new database.
	LC_ALL=C psql -X -v VERBOSITY=verbose -v ECHO=errors \
		-h "$HOST" -U "$USER" -p "$PORT" "$DB" < "$1" 2>&1 > /dev/null | check_pgsql_import_errors
	local status=("${PIPESTATUS[@]}")
	if [ "${status[0]}" -ne 0 ] || [ "${status[1]}" -ne 0 ]; then
		return 1
	fi
	fix_pgsql_database_ownership
}

# Read the errors of psql (VERBOSITY=verbose, ECHO=errors) from stdin and fail on
# any SQL error, except for:
# - DROP statements for objects that do not exist
# - SET of a parameter that is unknown to an older server
check_pgsql_import_errors() {
	awk '
		# The severity can be translated by the server, so match on the SQLSTATE
		/^[^ ]+ ?:  [0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z]: / {
			match($0, /:  [0-9A-Z]/)
			state = substr($0, RSTART + 3, 5)
			# Notices and warnings
			if (state ~ /^0[01]/) next
			if (code != "") failed = 1
			code = state
			next
		}
		/^STATEMENT:  / && code != "" {
			sub(/^STATEMENT:  /, "")
			missing = (code ~ /^(42P01|42703|42704|42883|3F000)$/)
			cleanup = ($0 ~ /^DROP / || $0 ~ /^ALTER .* (DROP (CONSTRAINT|DEFAULT)|DETACH PARTITION) ?/)
			if (!(missing && cleanup) && !(code == "42704" && $0 ~ /^SET /)) failed = 1
			code = ""
		}
		END { exit (failed || code != "") }
	'
}
