<div class="login">
	<a href="/" class="u-block u-mb40">
		<img src="/images/logo.svg" alt="<?= tohtml($_SESSION["APP_NAME"]) ?>" width="100" height="120">
	</a>
	<form id="login-form" method="post" action="/login/">
		<input type="hidden" name="token" value="<?= tohtml($_SESSION["token"]) ?>">
		<h1 class="login-title">
			<?= tohtml(sprintf(_("Welcome to %s"), $_SESSION["APP_NAME"])) ?>
		</h1>
		<?php if (!empty($error)) { ?>
			<p class="error"><?= tohtml($error) ?></p>
		<?php } ?>
		<p class="error u-hidden js-passkey-error" role="alert"></p>
		<div class="u-mb10">
			<label for="username" class="form-label"><?= tohtml( _("Username")) ?></label>
			<input type="text" class="form-control" name="user" id="username" autocomplete="username webauthn" required autofocus>
		</div>
		<div class="u-mb20">
			<label for="password" class="form-label u-side-by-side">
				<?= tohtml( _("Password")) ?>
				<?php if ($_SESSION["POLICY_SYSTEM_PASSWORD_RESET"] !== "no") { ?>
					<a class="login-form-link" href="/reset/">
						<?= tohtml( _("Forgot Password")) ?>
					</a>
				<?php } ?>
			</label>
			<input type="password" class="form-control" name="password" id="password" autocomplete="current-password" required>
		</div>
		<button type="submit" class="button">
			<i class="fas fa-right-to-bracket"></i><?= tohtml( _("Next")) ?>
		</button>
		<?php require $_SERVER["HESTIA"] . "/web/templates/includes/login-passkey.php"; ?>
	</form>
	<?php require $_SERVER["HESTIA"] . "/web/templates/includes/login-oidc.php"; ?>
</div>
