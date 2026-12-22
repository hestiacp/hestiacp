#!/usr/bin/env bats
#
# One-off test for the 1.11.0 Exim migration of forwarded mail to the SMTP relay.
# Delete this file (and its entry in .github/workflows/pr-docker-bats.yml)
# once upgrading directly from pre-1.11.0 releases is no longer supported.

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'

setup() {
    HESTIA="${HESTIA:-/usr/local/hestia}"
    workdir=$(mktemp -d)
    conf="${workdir}/exim4.conf.template"
    bindir="${workdir}/bin"

    mkdir -p "${bindir}"
    # exim4 and v-restart-service always succeed, v-change-sys-service-config only copies
    for cmd in exim4 v-restart-service; do
        printf '#!/bin/sh\nexit 0\n' > "${bindir}/${cmd}"
    done
    printf '#!/bin/sh\ncp "$1" "%s"\n' "${conf}" > "${bindir}/v-change-sys-service-config"
    chmod +x "${bindir}"/*

    sed -n '/^fix_exim_forward_smtp_relay() {/,/^}$/p' \
        "${HESTIA}/install/upgrade/versions/1.11.0.sh" > "${workdir}/func.sh"
}

teardown() {
    rm -rf "${workdir}"
}

run_migration() {
    run env PATH="${bindir}:${PATH}" BIN="${bindir}" \
        bash -c "source '${workdir}/func.sh'; fix_exim_forward_smtp_relay '${conf}'"
}

# Recreate the pre-1.11.0 configuration from a current template
legacy_config() {
    awk '
        /^RELAY_SENDER_DOMAIN = / {
            print "RELAY_SENDER_DOMAIN = ${if eq{$sender_address_domain}{}{${extract{2}{@}{$authenticated_id}}}{$sender_address_domain}}"
            next
        }
        /^[a-z_]+:$/ { section = $1 }
        /^# bounces have no envelope sender/ { next }
        section ~ /^smtp_relay_forwarded_(null_)?smtp:$/ { next }
        section ~ /^send_via_(unauthenticated_)?smtp_relay:$/ {
            if (/^  # forwarded mail/ || /^                      ? ?\{/) next
            if (/^  transport = /) $0 = "  transport = " (section == "send_via_smtp_relay:" ? "smtp_relay_smtp" : "remote_smtp")
        }
        /^  redirect_router = / { $0 = "  redirect_router = dnslookup" }
        { print }
    ' "$1" > "${conf}"
}

@test "Upgrade: Exim sends forwarded mail through the SMTP relay" {
    local template
    for template in exim4.conf.template exim4.conf.4.94.template exim4.conf.4.95.template; do
        template="${HESTIA}/install/deb/exim/${template}"
        legacy_config "${template}"
        run grep -c "redirect_router = dnslookup" "${conf}"
        assert_output "2"
        run grep -q "smtp_relay_forwarded_smtp" "${conf}"
        assert_failure

        run_migration
        assert_success
        run diff "${template}" "${conf}"
        assert_success

        # A second run must not change the file
        run_migration
        assert_success
        refute_output
        run diff "${template}" "${conf}"
        assert_success
    done
}

@test "Upgrade: Exim forwarded mail migration accepts the redirect_router workaround" {
    local template="${HESTIA}/install/deb/exim/exim4.conf.4.95.template"
    legacy_config "${template}"
    sed -i 's/redirect_router = dnslookup/redirect_router = send_via_unauthenticated_smtp_relay/' "${conf}"

    run_migration
    assert_success
    run diff "${template}" "${conf}"
    assert_success
}

@test "Upgrade: Exim forwarded mail migration leaves customized configurations alone" {
    legacy_config "${HESTIA}/install/deb/exim/exim4.conf.4.95.template"
    sed -i '0,/redirect_router = dnslookup/s//redirect_router = my_own_relay/' "${conf}"
    cp "${conf}" "${workdir}/before"

    run_migration
    assert_success
    assert_output --partial "customized"
    run diff "${workdir}/before" "${conf}"
    assert_success
}

@test "Upgrade: Exim forwarded mail migration changes nothing when Exim rejects it" {
    legacy_config "${HESTIA}/install/deb/exim/exim4.conf.4.95.template"
    cp "${conf}" "${workdir}/before"
    printf '#!/bin/sh\nexit 1\n' > "${bindir}/exim4"

    run_migration
    assert_failure
    run diff "${workdir}/before" "${conf}"
    assert_success
}

@test "Upgrade: Exim forwarded mail migration reports when the configuration can not be installed" {
    legacy_config "${HESTIA}/install/deb/exim/exim4.conf.4.95.template"
    cp "${conf}" "${workdir}/before"
    printf '#!/bin/sh\nexit 1\n' > "${bindir}/v-change-sys-service-config"

    run_migration
    assert_failure
    assert_output --partial "could not be installed"
    run diff "${workdir}/before" "${conf}"
    assert_success
}
