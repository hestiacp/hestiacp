#!/usr/bin/env bats
#
# One-off test for the 1.10.12 fix of the links of mail domains with a non-ASCII name.
# Delete this file (and its entry in .github/workflows/pr-docker-bats.yml)
# once upgrading directly from pre-1.10.12 releases is no longer supported.

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'

setup() {
    HESTIA="${HESTIA:-/usr/local/hestia}"
    workdir=$(mktemp -d)
}

teardown() {
    rm -rf "${workdir}"
}

@test "Upgrade: Links of mail domains with a non-ASCII name are fixed" {
    sed -n '/^if \[ -d "\/etc\/$MAIL_SYSTEM\/domains" \]/,/^fi$/p' \
        "${HESTIA}/install/upgrade/versions/1.10.12.sh" | sed "s|/etc/|${workdir}/etc/|g" > "${workdir}/links.sh"
    run grep -c . "${workdir}/links.sh"
    refute_output "0"

    # No Exim: nothing to do
    run env HESTIA="${workdir}" HOMEDIR="${workdir}/home" MAIL_SYSTEM=exim4 bash "${workdir}/links.sh"
    assert_success
    refute_output

    local conf_mail="${workdir}/home/suspended/conf/mail"
    local links="${workdir}/etc/exim4/domains"
    mkdir -p "${workdir}"/data/users/{suspended,empty} "${links}" \
        "${conf_mail}"/{offline.test,online.test,óffline.test,ónline.test,cústom.test}
    cat > "${workdir}/data/users/suspended/mail.conf" <<'EOF'
DOMAIN='offline.test' SSL='no' SUSPENDED='yes' TIME='10:00:00'
DOMAIN='online.test' SSL='no' SUSPENDED='no' TIME='10:00:00'
DOMAIN='óffline.test' SSL='no' SUSPENDED='yes' TIME='10:00:00'
DOMAIN='ónline.test' SSL='no' SUSPENDED='no' TIME='10:00:00'
DOMAIN='cústom.test' SSL='no' SUSPENDED='yes' TIME='10:00:00'
DOMAIN='míssing.test' SSL='no' SUSPENDED='no' TIME='10:00:00'
EOF
    # ASCII names and links that are not from Hestia stay as they are
    ln -s "${conf_mail}/offline.test" "${conf_mail}/online.test" "${links}/"
    ln -s /srv/custom "${links}/$(idn2 cústom.test)"
    ln -s /srv/custom "${links}/óther.test"
    # Online while suspended, only the wrong link, and a deleted domain
    ln -s "${conf_mail}/óffline.test" "${links}/$(idn2 óffline.test)"
    ln -s "${conf_mail}/ónline.test" "${conf_mail}/déleted.test" "${links}/"

    # A second run must not change anything
    for i in 1 2; do
        run env HESTIA="${workdir}" HOMEDIR="${workdir}/home" MAIL_SYSTEM=exim4 bash "${workdir}/links.sh"
        assert_success
        refute_output
        run bash -c 'find "$1" -type l -printf "%f %l\n" | LC_ALL=C sort' _ "${workdir}"
        assert_output "$(printf '%s\n' \
            "offline.test ${conf_mail}/offline.test" \
            "online.test ${conf_mail}/online.test" \
            "$(idn2 cústom.test) /srv/custom" \
            "$(idn2 ónline.test) ${conf_mail}/ónline.test" \
            "óther.test /srv/custom" | LC_ALL=C sort)"
    done
}
