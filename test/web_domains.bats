#!/usr/bin/env bats

# IDN domains, PHP versions, custom docroots and package limits of web domains
#
# This file is self contained: it creates its own user, address and domains and
# removes them again.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
    . /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'
load 'web_helper'

function setup() {
    HESTIA=/usr/local/hestia
    source $HESTIA/func/main.sh
    source $HESTIA/conf/hestia.conf
    source $HESTIA/func/ip.sh

    user=webdom-5285
    domain=webdom-5285.hestiacp.com
    rootdomain=webdomhestiacp.com
}

@test "Setup: Add user and IP" {
    local interface=$(v-list-sys-interfaces plain | head -n 1)

    run v-add-user $user "$(generate_password)" $user@hestiacp.com default "Web Domains"
    assert_success
    refute_output

    run v-add-sys-ip 198.18.0.125 255.255.255.255 $interface $user
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         IDN                              #
#----------------------------------------------------------#

@test "WEB: Add IDN domain UTF idn-tést.eu" {
   run v-add-web-domain $user idn-tést.eu 198.18.0.125
   assert_success
   refute_output
	 assert_file_exist /home/$user/web/idn-tést.eu/public_html/index.html
}

@test "WEB: Add IDN domain ASCII idn-tést.eu" {
   # Expected to fail due to utf exists
   run v-add-web-domain $user "xn--idn-tst-fya.eu" 198.18.0.125
   assert_failure $E_EXISTS
}


@test "WEB: Generate Self signed certificate ASCII idn-tést.eu" {
    run v-generate-ssl-cert "xn--idn-tst-fya.eu" "info@xn--idn-tst-fya.eu" US CA "Orange County" HestiaCP IT "mail.xn--idn-tst-fya.eu"
    assert_success
}


@test "WEB: Delete IDN domain idn-tést.eu" {
   run v-delete-web-domain $user idn-tést.eu
   assert_success
   refute_output
}

@test "WEB: Add IDN domain UTF bløst.рф" {
   run v-add-web-domain $user bløst.рф 198.18.0.125
   assert_success
   refute_output
}

@test "WEB: Generate Self signed certificate ASCII bløst.рф" {
    run v-generate-ssl-cert "xn--blst-hra.xn--p1ai" "info@xn--blst-hra.xn--p1ai" US CA "Orange County" HestiaCP IT "mail.xn--blst-hra.xn--p1ai"
    assert_success
}

@test "WEB: Delete IDN domain bløst.рф" {
 run v-delete-web-domain $user bløst.рф
 assert_success
 refute_output
}

#----------------------------------------------------------#
#                      MULTIPHP                            #
#----------------------------------------------------------#

@test "Multiphp: Default php Backend version" {
    def_phpver=$(multiphp_default_version)
    multi_domain="multiphp.${domain}"

    run v-add-web-domain $user $multi_domain 198.18.0.125
    assert_success
    refute_output

    echo -e "<?php\necho PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "$def_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"

}

@test "Multiphp: Change backend version - PHP v5.6" {
    test_phpver='5.6'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-5_6' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.0" {
    test_phpver='7.0'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_0' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.1" {
    test_phpver='7.1'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_1' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.2" {
    test_phpver='7.2'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_2' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.3" {
    test_phpver='7.3'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_3' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.4" {
    test_phpver='7.4'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_4' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v8.0" {
    test_phpver='8.0'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-8_0' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm $HOMEDIR/$user/web/$multi_domain/public_html/php-test.php
}

@test "Multiphp: Change backend version - PHP v8.1" {
    test_phpver='8.1'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-8_1' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm $HOMEDIR/$user/web/$multi_domain/public_html/php-test.php
}

@test "Multiphp: Change backend version - PHP v8.2" {
	test_phpver='8.2'
	multi_domain="multiphp.${domain}"

	if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
		skip "PHP ${test_phpver} not installed"
	fi

	run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-8_2' 'yes'
	assert_success
	refute_output

	# Changing web backend will create a php-fpm pool config in the corresponding php folder
	assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

	# A single php-fpm pool config file must be present
	num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
	assert_equal "$num_fpm_config_files" '1'

	echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
	validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
	rm $HOMEDIR/$user/web/$multi_domain/public_html/php-test.php
}

@test "Multiphp: Change backend version - default" {
	def_phpver=$(multiphp_default_version)
	multi_domain="multiphp.${domain}"

	run v-change-web-domain-backend-tpl $user $multi_domain 'default' 'yes'
	assert_success
	refute_output

	# Changing web backend to default must create the pool config in the default php folder
	assert_file_exist "/etc/php/${def_phpver}/fpm/pool.d/${multi_domain}.conf"

	# A single php-fpm pool config file must be present
	num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
	assert_equal "$num_fpm_config_files" '1'

	echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
	validate_web_domain $user $multi_domain "hestia-multiphptest:$def_phpver" 'php-test.php'
	rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Cleanup" {
    multi_domain="multiphp.${domain}"

    run v-delete-web-domain $user $multi_domain 'yes'
    assert_success
    refute_output

    # No php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '0'
}

#----------------------------------------------------------#
#                     CUSTOM DOCROOT                       #
#----------------------------------------------------------#

@test "Docroot: Self Subfolder" {
    docroot1_domain="docroot1.${domain}"

    run v-add-web-domain $user $docroot1_domain 198.18.0.125
    assert_success
    refute_output

    run v-add-fs-directory $user "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/"
    assert_success
    refute_output

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/public"
    assert_success
    refute_output

    echo -e '<?php\necho "self-sub-".$_SERVER["HTTP_HOST"];' > "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php"
    validate_web_domain $user $docroot1_domain "self-sub-${docroot1_domain}" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php"
}

@test "Docroot: Self Subfolder with parent PHP root and backend rebuild" {
    docroot1_domain="docroot1.${domain}"

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/public" "yes"
    assert_success
    refute_output

    USER_DATA=$HESTIA/data/users/$user
    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_PHPROOT'
    assert_success
    assert_output "$HOMEDIR/$user/web/$docroot1_domain/public_html"

    # Older versions stored the PHP root with a trailing slash
    update_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_PHPROOT' "$HOMEDIR/$user/web/$docroot1_domain/public_html/"

    run v-rebuild-web-domain $user "$docroot1_domain"
    assert_success
    refute_output

    run grep -h "open_basedir" $(find -L /etc/php/ -name "$docroot1_domain.conf")
    assert_success
    assert_output --partial "/$docroot1_domain/public_html:"

    run v-change-web-domain-backend-tpl $user "$docroot1_domain" "default" "yes"
    assert_success
    refute_output

    run grep -h "open_basedir" $(find -L /etc/php/ -name "$docroot1_domain.conf")
    assert_success
    assert_output --partial "/$docroot1_domain/public_html:"

    echo "parent-ok" > "$HOMEDIR/$user/web/$docroot1_domain/public_html/parent-test.txt"
    echo -e '<?php\necho "self-phproot-".$_SERVER["HTTP_HOST"]."-".trim(file_get_contents(__DIR__."/../parent-test.txt"));' > "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php"
    validate_web_domain $user $docroot1_domain "self-phproot-${docroot1_domain}-parent-ok" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php" "$HOMEDIR/$user/web/$docroot1_domain/public_html/parent-test.txt"
}

@test "Docroot: Other domain subfolder" {
    docroot1_domain="docroot1.${domain}"
    docroot2_domain="docroot2.${domain}"

    run v-add-web-domain $user $docroot2_domain 198.18.0.125
    assert_success
    refute_output

    run v-add-fs-directory $user "$HOMEDIR/$user/web/$docroot2_domain/public_html/public/"
    assert_success
    refute_output

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot2_domain" "/public"
    assert_success
    refute_output

    echo -e '<?php\necho "doc2-sub-".$_SERVER["HTTP_HOST"];' > "$HOMEDIR/$user/web/$docroot2_domain/public_html/public/php-test.php"
    validate_web_domain $user $docroot1_domain "doc2-sub-${docroot1_domain}" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot2_domain/public_html/public/php-test.php"
}

@test "Docroot: Other domain root folder" {
    docroot1_domain="docroot1.${domain}"
    docroot2_domain="docroot2.${domain}"

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot2_domain"
    assert_success
    refute_output

    USER_DATA=$HESTIA/data/users/$user
    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_DOCROOT'
    assert_success
    assert_output "$HOMEDIR/$user/web/$docroot2_domain/public_html"

    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_PHPROOT'
    assert_success
    assert_output "$HOMEDIR/$user/web/$docroot2_domain/public_html"

    echo "private-ok" > "$HOMEDIR/$user/web/$docroot2_domain/private/private-test.txt"
    echo -e '<?php\necho "doc2-root-".$_SERVER["HTTP_HOST"]."-".trim(file_get_contents(__DIR__."/../private/private-test.txt"));' > "$HOMEDIR/$user/web/$docroot2_domain/public_html/php-test.php"
    validate_web_domain $user $docroot1_domain "doc2-root-${docroot1_domain}-private-ok" 'php-test.php'

    run v-change-web-domain-backend-tpl $user "$docroot1_domain" "default" "yes"
    assert_success
    refute_output

    validate_web_domain $user $docroot1_domain "doc2-root-${docroot1_domain}-private-ok" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot2_domain/public_html/php-test.php" "$HOMEDIR/$user/web/$docroot2_domain/private/private-test.txt"
}

@test "Docroot: Reset" {
    docroot1_domain="docroot1.${domain}"

    run v-change-web-domain-docroot $user "$docroot1_domain" "default"
    assert_success
    refute_output

    echo -e '<?php\necho "doc1-root-".$_SERVER["HTTP_HOST"];' > "$HOMEDIR/$user/web/$docroot1_domain/public_html/php-test.php"
    validate_web_domain $user $docroot1_domain "doc1-root-${docroot1_domain}" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot1_domain/public_html/php-test.php"
}

@test "Docroot: Reject a directory name with config-breaking characters" {
    docroot1_domain="docroot1.${domain}"
    local evil='x;}}} log_format hpwn escape=none $http_x_hpwn;#'
    local evildir="$HOMEDIR/$user/web/$docroot1_domain/public_html/$evil"

    mkdir -p "$evildir"
    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/$evil"
    assert_failure
    # The payload must never reach the web server config
    refute grep -rqF 'log_format hpwn' /etc/nginx /usr/local/hestia/data/users/$user
    rm -rf "$evildir"
}

@test "Docroot: Reject a clean symlink that resolves to a config-breaking path" {
    # Reproduces GHSA: the typed name is clean, but readlink -e resolves the
    # symlink to a directory chain whose component names break out of the
    # nginx `root %docroot%;` directive.
    docroot1_domain="docroot1.${domain}"
    local pub="$HOMEDIR/$user/web/$docroot1_domain/public_html"
    local evil='x;}}} log_format hpwn escape=none $http_x_hpwn; server{listen 198.18.0.125:80;server_name hpwn.test;access_log /etc/cron.d/hpwn hpwn;location /{location ~* x{#'

    mkdir -p "$pub/$evil"
    ln -sfn "$pub/$evil" "$pub/lnk"
    chown -h $user:$user "$pub/lnk"

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/lnk"
    assert_failure

    # Neither the stored config nor the generated nginx config may carry it,
    # and no cron drop must have been written
    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_DOCROOT'
    refute_output --partial 'log_format'
    refute grep -rqF 'log_format hpwn' /etc/nginx
    assert_file_not_exist /etc/cron.d/hpwn

    rm -f "$pub/lnk"
    rm -rf "$pub/$evil"
}

@test "Docroot: Cleanup" {
    docroot1_domain="docroot1.${domain}"
    docroot2_domain="docroot2.${domain}"

    run v-delete-web-domain $user $docroot1_domain
    assert_success
    refute_output

    run v-delete-web-domain $user $docroot2_domain
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         PACKAGE                          #
#----------------------------------------------------------#

@test "Package: Add web domain aliases one by one when the alias limit is 1" {
    sed "s/^WEB_ALIASES=.*/WEB_ALIASES='1'/" $HESTIA/data/packages/default.pkg > /tmp/package-onealias
    run v-add-user-package /tmp/package-onealias onealias
    rm /tmp/package-onealias
    assert_success
    refute_output

    run v-change-user-package $user onealias
    assert_success
    refute_output

    run v-add-web-domain $user "onealias-$rootdomain" '' yes none
    assert_success
    refute_output

    run v-add-web-domain-alias $user "onealias-$rootdomain" "a1.onealias-$rootdomain"
    assert_success
    refute_output

    # Existing aliases count towards the limit, not only the new one
    run v-add-web-domain-alias $user "onealias-$rootdomain" "a2.onealias-$rootdomain"
    assert_failure $E_LIMIT
    assert_output --partial "WEB_ALIASES limit is reached"

    run grep "^DOMAIN='onealias-$rootdomain'" $HESTIA/data/users/$user/web.conf
    assert_success
    assert_output --partial " ALIAS='a1.onealias-$rootdomain' "

    run v-delete-web-domain $user "onealias-$rootdomain"
    assert_success
    refute_output

    # The user is moved back to the default package
    run v-delete-user-package onealias
    assert_success
    refute_output
}

@test "Package: Create new Package" {
    cp $HESTIA/data/packages/default.pkg /tmp/package
    run v-add-user-package /tmp/package hestiatest
    assert_success
    refute_output
}

@test "Package: Assign user to new Package" {
    mail_ssl=$(grep "^U_MAIL_SSL=" $HESTIA/data/users/$user/user.conf)
    run v-change-user-package  $user hestiatest
    assert_success
    refute_output
    # The usage counters must survive the package change
    run grep "^U_MAIL_SSL=" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output "$mail_ssl"
}

@test "Package: Create new package (Duplicate)" {
    sed -i "s/BANDWIDTH='unlimited'/BANDWIDTH='100'/g" /tmp/package
    run v-add-user-package /tmp/package hestiatest
    assert_failure $E_EXISTS
}

@test "Package: Update new Package" {
    sed -i "s/BANDWIDTH='unlimited'/BANDWIDTH='100'/g" /tmp/package
    run v-add-user-package /tmp/package hestiatest yes
    assert_success
    refute_output
}

@test "Package: Update package of user" {
    run v-change-user-package  $user hestiatest
    assert_success
    refute_output
    run grep "BANDWIDTH='100'" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output --partial "100"
}

@test "Package: Copy package Not Exists" {
  run v-copy-user-package hestiadoesnotexists hestiatest2
  assert_failure $E_NOTEXIST
}

@test "Package: Copy package" {
  run v-copy-user-package hestiatest hestiatest2
  assert_success
  refute_output
}

@test "Package: Copy package Exists" {
  run v-copy-user-package hestiatest hestiatest2
  assert_failure $E_EXISTS
}

@test "Package: Delete package" {
    run v-delete-user-package hestiatest
    run v-delete-user-package hestiatest2
    rm /tmp/package
    assert_success
    refute_output
    run grep "BANDWIDTH='unlimited'" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output --partial "unlimited"
}

@test "Package: Assign user to package with 0 web aliases" {
    sed "s/^WEB_ALIASES=.*/WEB_ALIASES='0'/" $HESTIA/data/packages/default.pkg > /tmp/package-noalias
    run v-add-user-package /tmp/package-noalias noalias
    rm /tmp/package-noalias
    assert_success
    refute_output

    run v-change-user-package $user noalias
    assert_success
    refute_output

    run grep "^WEB_ALIASES=" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output "WEB_ALIASES='0'"
}

@test "Package: Add web domain without aliases when the alias limit is 0" {
    run v-add-web-domain $user "noalias.$domain"
    assert_success
    refute_output

    run v-delete-web-domain $user "noalias.$domain"
    assert_success
    refute_output
}

@test "Package: Add apex web domain without default alias when the alias limit is 0" {
    run v-add-web-domain $user "noalias-$rootdomain"
    assert_success
    refute_output

    # www.$domain must not be added as it would exceed the limit
    run grep "^DOMAIN='noalias-$rootdomain'" $HESTIA/data/users/$user/web.conf
    assert_success
    assert_output --partial " ALIAS='' "

    run v-delete-web-domain $user "noalias-$rootdomain"
    assert_success
    refute_output
}

@test "Package: Add web domain with an alias when the alias limit is 0" {
    run v-add-web-domain $user "noalias.$domain" '' yes "www.noalias.$domain"
    assert_failure $E_LIMIT
    assert_output --partial "WEB_ALIASES limit is reached"

    # The domain must not be created when the limit check fails
    run v-list-web-domain $user "noalias.$domain"
    assert_failure $E_NOTEXIST
}

@test "Package: Delete package with 0 web aliases" {
    run v-delete-user-package noalias
    assert_success
    refute_output

    # The user is moved back to the default package
    run grep "^PACKAGE=" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output "PACKAGE='default'"
}

#----------------------------------------------------------#
#                         CLEANUP                          #
#----------------------------------------------------------#

@test "Cleanup: Delete user and IP" {
    run v-delete-user $user
    assert_success
    refute_output

    run v-delete-sys-ip 198.18.0.125
    assert_success
    refute_output
}
