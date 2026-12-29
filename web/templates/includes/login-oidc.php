<?php
// Log in with the OpenID Connect provider configured with v-add-sys-oidc
if (!empty($_SESSION["OIDC_ISSUER"]) && !empty($_SESSION["OIDC_AUTHORIZATION_ENDPOINT"])) { ?>
	<div class="u-mt15">
		<a href="/login/oidc/" class="button button-secondary">
			<i class="fas fa-right-to-bracket"></i><?= tohtml(sprintf(_("Log in with %s"), empty($_SESSION["OIDC_NAME"]) ? "OpenID Connect" : $_SESSION["OIDC_NAME"])) ?>
		</a>
	</div>
<?php }
