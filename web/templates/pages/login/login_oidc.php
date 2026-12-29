<div class="login">
	<a href="/" class="u-block u-mb40">
		<img src="/images/logo.svg" alt="<?= tohtml($_SESSION["APP_NAME"]) ?>" width="100" height="120">
	</a>
	<h1 class="login-title">
		<?= tohtml(sprintf(_("Welcome to %s"), $_SESSION["APP_NAME"])) ?>
	</h1>
	<?php if (!empty($error)) { ?>
		<p class="error"><?= tohtml($error) ?></p>
	<?php } ?>
	<?php require $_SERVER["HESTIA"] . "/web/templates/includes/login-oidc.php"; ?>
</div>
