# Customisation

::: warning
We currently only support changing the layout via CSS. You can customise HTML files and templates, but they **will** be overwritten during updates, so make sure to [set up hooks](#running-commands-before-and-after-updates) to restore your changes after an update.
:::

## Adding a new theme

Create a new theme in `/usr/local/hestia/web/css/themes/custom/my_theme.css`

```css
.page-login,
.page-reset {
	height: auto;
	padding-top: 10%;
	background: rgb(231, 102, 194) !important;
	background: radial-gradient(circle, rgba(231, 102, 197, 1), rgba(174, 43, 177, 1)) !important;
}
```

## Customising a default theme

Changes to default themes are always overwritten during updates. Custom CSS files can be uploaded to `/usr/local/hestia/web/css/custom` in `.css` or `.min.css` format.

Please note that `default.css` base theme is always loaded. Other default and custom themes override the rules in this file.

## Customising the _Domain not found_ page

The _Domain not found_ page is located in `/var/www/html/index.html`. You can edit it using the following command:

```bash
nano /var/www/html/index.html
```

## Customising the default domain skeleton structure

The default structure that will be added to a domain when it gets created is located in `/usr/local/hestia/data/templates/web/skel/public_html`.

## Customising e-mails

E-mail templates live in `/usr/local/hestia/data/templates/email/` and are kept during updates. A file in a language folder (for example `email/fr/reset_password.html`) is used for users with that language; a file directly in `email/` is used for every language. Examples are in `/usr/local/hestia/install/common/templates/email/examples/`.

### One e-mail

These e-mails, sent from the web interface, can be replaced: `account_ready`, `reset_password`, `email_credentials`, `database_credentials` and `ftpaccount_created` (the FTP e-mail; its example is `ftp_credentials.html`). The first `<subject>…</subject>` in the file is the subject. Words between double braces, such as `{{user}}`, are filled in by Hestia; the examples show the ones each e-mail has.

Every line break in a template becomes a line break in the e-mail. Write an HTML template on one line, or it will have extra empty lines.

### Every e-mail

`layout.html` is put around every e-mail Hestia sends, including the ones from the command line and the system (backups, updates, …). It needs `{{content}}` where the message goes, and can use `{{subject}}`, `{{appname}}` and `{{hostname}}`. A template that is already a whole HTML page (it contains `<html`) is sent without the layout.

An image in a template or in the layout can be written as a `data:` URL: it is sent inside the e-mail, so nothing is loaded from the internet when the e-mail is opened.

## Running commands before and after updates

With the release of Hestia 1.4.6 we have added pre-install and post-install hooks. For example, you can use hooks to:

- Disable and enable demo mode before and after an update.
- Restore a customised skeleton page.

Hooks are located in one of the following files:

- `/etc/hestiacp/hooks/pre_install.sh`
- `/etc/hestiacp/hooks/post_install.sh`

::: tip
Don’t forget to make the file executable by running `chmod +x /etc/hestiacp/hooks/[file].sh`.
:::

For example, to disable demo mode on pre-install:

```bash /etc/hestiacp/hooks/pre_install.sh
#!/bin/bash
sed -i "s|^DEMO_MODE=.*'|DEMO_MODE='no'|g" $HESTIA/conf/hestia.conf
```

::: warning
If you use custom error documents you will have to rebuild all websites again!
:::
