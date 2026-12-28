<?php
// Log in with a passkey, shown by passkeys.js if the browser supports passkeys and the page is
// opened with the address in data-origin
if ($passkeys_available) { ?>
	<div class="u-mt15 u-hidden js-passkey-login" data-url="/login/passkey/" data-origin="<?= tohtml($passkey_rp["origin"]) ?>" data-error="<?= tohtml( _("Unable to log in with this passkey.")) ?>" data-error-not-allowed="<?= tohtml( _("The passkey login was cancelled or the browser does not allow it, for example because the certificate of the Control Panel is not trusted.")) ?>">
		<button type="button" class="button button-secondary">
			<i class="fas fa-fingerprint"></i><?= tohtml( _("Log in with a Passkey")) ?>
		</button>
	</div>
<?php }
