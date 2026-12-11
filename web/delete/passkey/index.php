<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

ob_start();
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";

// Check token
verify_csrf($_GET);

$edit_user_url = "/edit/user/?" . http_build_query(["token" => $_SESSION["token"]]);

if ($read_only === true) {
	header("Location: " . $edit_user_url);
	exit();
}

// $user is the user an administrator is logged in as, otherwise the own account.
// Other administrators must not manage the passkeys of the ROOT_USER account.
if (is_protected_root_target($user_plain)) {
	header("Location: /list/user/");
	exit();
}

if (!empty($_GET["id"]) && ctype_digit((string) $_GET["id"])) {
	exec(
		HESTIA_CMD . "v-delete-user-passkey " . $user . " " . quoteshellarg($_GET["id"]),
		$output,
		$return_var,
	);
	check_return_code($return_var, $output);
	unset($output);
	if ($return_var === 0) {
		$_SESSION["ok_msg"] = _("The passkey has been deleted.");
	}
}

header("Location: " . $edit_user_url);
exit();
