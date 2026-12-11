<?php
// Log in with a passkey, shown by passkeys.js if the browser supports passkeys
if ($passkeys_available) { ?>
	<div class="u-mt15 u-hidden js-passkey-login" data-url="/login/passkey/" data-error="<?= tohtml( _("Unable to log in with this passkey.")) ?>">
		<button type="button" class="button button-secondary">
			<i class="fas fa-fingerprint"></i><?= tohtml( _("Log in with a Passkey")) ?>
		</button>
	</div>
<?php }
