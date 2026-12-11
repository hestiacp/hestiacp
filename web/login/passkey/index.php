<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

define("NO_AUTH_REQUIRED", true);
// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";
require_once $_SERVER["DOCUMENT_ROOT"] . "/inc/login.php";
require_once $_SERVER["DOCUMENT_ROOT"] . "/inc/passkeys.php";

// Log in with a passkey. The login page first requests the options (a new challenge) for
// navigator.credentials.get(), then sends the response of the authenticator to verify.
// The passkey identifies the user, no username or password is needed.

if ($_SERVER["REQUEST_METHOD"] !== "POST") {
	passkey_json_response(["error" => _("Invalid request")], 405);
}

if (isset($_SESSION["user"])) {
	passkey_json_response(["redirect" => "/login/"]);
}

if (!verify_csrf($_POST, true)) {
	passkey_json_response(["error" => _("Your session has expired. Please reload the page.")], 400);
}

$rp = passkey_relying_party();
if ($rp === null) {
	passkey_json_response(
		[
			"error" => _(
				"Passkeys can only be used when the Control Panel is opened with its domain name.",
			),
		],
		400,
	);
}

$action = $_POST["action"] ?? "";

if ($action === "options") {
	passkey_json_response([
		"publicKey" => [
			"challenge" => passkey_create_challenge("login", $rp),
			"rpId" => $rp["id"],
			"timeout" => 300000,
			"userVerification" => "required",
			"allowCredentials" => [],
		],
	]);
}

if ($action !== "verify") {
	passkey_json_response(["error" => _("Invalid request")], 400);
}

$state = passkey_take_challenge("login", $rp);
$credential_id = passkey_request_value("id", 1364);
$client_data = passkey_request_value("clientDataJSON", 8192);
$authenticator_data = passkey_request_value("authenticatorData", 8192);
$signature = passkey_request_value("signature", 8192);
$user_handle = empty($_POST["userHandle"]) ? "" : passkey_request_value("userHandle", 86);

if (
	$credential_id === null ||
	$client_data === null ||
	$authenticator_data === null ||
	$signature === null ||
	$user_handle === null
) {
	passkey_json_response(["error" => _("Invalid request")], 400);
}
if ($state === null) {
	passkey_json_response(
		["error" => _("The passkey request has expired. Please try again.")],
		400,
	);
}

// Drop a password login that was started before
unset($_SESSION["login"]);

$ip = get_real_user_ip();
exec(
	HESTIA_CMD .
		"v-check-user-passkey " .
		quoteshellarg($credential_id) .
		" " .
		quoteshellarg($state["rp_id"]) .
		" " .
		quoteshellarg($state["origin"]) .
		" " .
		quoteshellarg($state["challenge"]) .
		" " .
		quoteshellarg($client_data) .
		" " .
		quoteshellarg($authenticator_data) .
		" " .
		quoteshellarg($signature) .
		" " .
		quoteshellarg($user_handle) .
		" " .
		quoteshellarg($ip),
	$output,
	$return_var,
);
$user = trim($output[0] ?? "");
unset($output);

if ($return_var !== 0 || !preg_match('/^[[:alnum:]][-|\.|_[:alnum:]]{0,28}[[:alnum:]]$/', $user)) {
	sleep(2);
	if ($return_var === 5) {
		passkey_json_response(["error" => _("Account has been suspended")], 400);
	}
	passkey_json_response(["error" => _("Unable to log in with this passkey.")], 400);
}

// Get user specific parameters
exec(HESTIA_CMD . "v-list-user " . quoteshellarg($user) . " json", $output, $return_var);
$data = json_decode(implode("", $output), true);
unset($output);

if (
	$return_var !== 0 ||
	!isset($data[$user]) ||
	!is_login_allowed($user, $data[$user], $ip, $_POST["token"])
) {
	passkey_json_response(["error" => _("Unable to log in with this passkey.")], 400);
}

// A passkey requires user verification (PIN or biometrics) and replaces the password
// and the two-factor authentication
passkey_json_response(["redirect" => start_user_session($data, $ip, $_POST["token"])]);
