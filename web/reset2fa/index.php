<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

define("NO_AUTH_REQUIRED", true);
$TAB = "RESET PASSWORD";

// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";

if (isset($_SESSION["user"])) {
	header("Location: /list/user/");
	exit();
}

// Check CSRF token. Don't use the default redirect to /login/: it hides the
// reason from the user (e.g. page opened in a new browser / expired session)
$success = false;
$csrf_valid = true;
if (!empty($_POST) && !verify_csrf($_POST, true)) {
	$csrf_valid = false;
	$error = _("Your session has expired. Please try again.");
}

// The CSRF token is normally only generated on /login/, so make sure the
// form on this page always has one
if (empty($_SESSION["token"])) {
	$_SESSION["token"] = bin2hex(random_bytes(16));
}

// Check values
if (
	$csrf_valid &&
	!empty($_POST["user"]) &&
	!empty($_POST["password"]) &&
	!empty($_POST["twofa"]) &&
	is_string($_POST["user"]) &&
	is_string($_POST["password"]) &&
	is_string($_POST["twofa"])
) {
	$user = $_POST["user"];
	$password = $_POST["password"];
	// Backup codes are often copied with spaces or dashes
	$backup_code = strtoupper(str_replace([" ", "-"], "", $_POST["twofa"]));

	$v_user = quoteshellarg($user);
	$v_ip = quoteshellarg(get_real_user_ip());
	$v_session_id = quoteshellarg($_POST["token"]);
	$v_user_agent = quoteshellarg($_SERVER["HTTP_USER_AGENT"] ?? "");

	$password_ok = false;
	$backup_code_ok = false;

	exec(HESTIA_CMD . "v-list-user " . $v_user . " json", $output, $return_var);
	$data = json_decode(implode("", $output), true);
	unset($output);

	if (
		$return_var === 0 &&
		!empty($data[$user]["TWOFA"]) &&
		strpbrk($password, "\r\n") === false
	) {
		$fp = tmpfile();
		fwrite($fp, $password . "\n");
		exec(
			HESTIA_CMD .
				"v-check-user-password " .
				$v_user .
				" " .
				quoteshellarg(stream_get_meta_data($fp)["uri"]) .
				" " .
				$v_ip .
				" yes",
			$output,
			$return_var,
		);
		fclose($fp);
		unset($output, $fp);
		$password_ok = $return_var === 0;

		// Only spend a backup code once the password has already matched
		if ($password_ok) {
			exec(
				HESTIA_CMD .
					"v-check-user-2fa-backup-code " .
					$v_user .
					" " .
					quoteshellarg($backup_code),
				$output,
				$return_var,
			);
			unset($output);
			$backup_code_ok = $return_var === 0;
		}
	}
	unset($password);

	if ($password_ok && $backup_code_ok) {
		exec(HESTIA_CMD . "v-delete-user-2fa " . $v_user, $output, $return_var);
		unset($output);
		if ($return_var === 0) {
			$success = true;
			// Disabling 2FA via account recovery is a security-relevant event -
			// leave a record the user (or an admin looking at their account)
			// will see even if they miss the confirmation page.
			exec(
				HESTIA_CMD .
					"v-add-user-notification " .
					$v_user .
					" " .
					quoteshellarg(_("Two-factor authentication disabled via account recovery")) .
					" " .
					quoteshellarg(
						_(
							"Two-factor authentication was disabled for your account using the account recovery form (password and backup code). If this wasn't you, secure your account and contact your administrator immediately.",
						),
					),
				$output,
				$return_var,
			);
			unset($output);
			session_destroy();
		} else {
			$error = _("Unable to disable two-factor authentication. Please try again.");
		}
	} else {
		// Deliberately the same message and delay whether the account, the
		// password, or the backup code was wrong - this avoids telling an
		// attacker which one of the three failed.
		$error = _("Invalid username, password, or backup code.");
		exec(
			HESTIA_CMD .
				"v-log-user-login " .
				$v_user .
				" " .
				$v_ip .
				" failed " .
				$v_session_id .
				" " .
				$v_user_agent .
				' yes "Failed 2FA account recovery attempt"',
			$output,
			$return_var,
		);
		unset($output);
		sleep(5);
	}
}

require_once "../templates/header.php";
require_once "../templates/pages/login/reset2fa.php";
require_once "../templates/includes/login-footer.php";
