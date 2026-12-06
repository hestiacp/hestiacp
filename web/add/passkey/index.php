<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";
require_once $_SERVER["DOCUMENT_ROOT"] . "/inc/passkeys.php";

// Add a passkey to the own account. The Edit User page first requests the options (a new
// challenge) for navigator.credentials.create(), then sends the response of the
// authenticator to verify and save.

if ($_SERVER["REQUEST_METHOD"] !== "POST" || !verify_csrf($_POST, true)) {
	passkey_json_response(["error" => _("Invalid request")], 400);
}

// A passkey logs in as the account it was added to, so it can only be added by the
// user, not by an administrator that is logged in as the user
if ($_SESSION["look"] !== "" || $read_only === true) {
	passkey_json_response(["error" => _("Passkeys can only be added to your own account.")], 400);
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

$v_username = $_SESSION["user"];
$action = $_POST["action"] ?? "";

if ($action === "options") {
	exec(
		HESTIA_CMD . "v-list-user-passkeys " . quoteshellarg($v_username) . " json",
		$output,
		$return_var,
	);
	$passkeys = json_decode(implode("", $output), true);
	unset($output);
	if ($return_var !== 0 || !is_array($passkeys)) {
		passkey_json_response(["error" => _("Unable to add the passkey.")], 400);
	}

	// All passkeys of a user share the same user handle, an authenticator keeps one
	// passkey per user handle. Passkeys that are already added are excluded.
	$user_handle = "";
	$exclude_credentials = [];
	foreach ($passkeys as $passkey) {
		if ($user_handle === "") {
			$user_handle = $passkey["USER_HANDLE"];
		}
		$exclude_credentials[] = ["type" => "public-key", "id" => $passkey["CREDENTIAL_ID"]];
	}
	if ($user_handle === "") {
		$user_handle = passkey_base64url_encode(random_bytes(32));
	}

	$display_name = trim($user_data["NAME"] ?? "");
	passkey_json_response([
		"publicKey" => [
			"rp" => [
				"id" => $rp["id"],
				"name" => !empty($_SESSION["APP_NAME"])
					? $_SESSION["APP_NAME"]
					: "Hestia Control Panel",
			],
			"user" => [
				"id" => $user_handle,
				"name" => $v_username,
				"displayName" => $display_name !== "" ? $display_name : $v_username,
			],
			"challenge" => passkey_create_challenge("register", $rp, [
				"user_handle" => $user_handle,
			]),
			// ES256 and RS256
			"pubKeyCredParams" => [
				["type" => "public-key", "alg" => -7],
				["type" => "public-key", "alg" => -257],
			],
			"timeout" => 300000,
			"attestation" => "none",
			"authenticatorSelection" => [
				"residentKey" => "required",
				"requireResidentKey" => true,
				"userVerification" => "required",
			],
			"excludeCredentials" => $exclude_credentials,
		],
	]);
}

if ($action !== "verify") {
	passkey_json_response(["error" => _("Invalid request")], 400);
}

$state = passkey_take_challenge("register", $rp);
$client_data = passkey_request_value("clientDataJSON", 8192);
$attestation = passkey_request_value("attestationObject", 65536);
if ($client_data === null || $attestation === null) {
	passkey_json_response(["error" => _("Invalid request")], 400);
}

$name = trim(preg_replace("/\s+/u", " ", (string) ($_POST["name"] ?? "")));
if ($name === "") {
	$name = "Passkey";
}
if (
	mb_strlen($name) > 64 ||
	strlen($name) > 255 ||
	preg_match('/[\'"\\\\`$<>|;&\p{Cc}]/u', $name) !== 0
) {
	passkey_json_response(
		["error" => _("The passkey name must not contain quotes or special characters.")],
		400,
	);
}

if ($state === null) {
	passkey_json_response(
		["error" => _("The passkey request has expired. Please try again.")],
		400,
	);
}

exec(
	HESTIA_CMD .
		"v-add-user-passkey " .
		quoteshellarg($v_username) .
		" " .
		quoteshellarg($state["rp_id"]) .
		" " .
		quoteshellarg($state["origin"]) .
		" " .
		quoteshellarg($state["user_handle"]) .
		" " .
		quoteshellarg($state["challenge"]) .
		" " .
		quoteshellarg($client_data) .
		" " .
		quoteshellarg($attestation) .
		" " .
		quoteshellarg($name),
	$output,
	$return_var,
);
if ($return_var !== 0) {
	$error = implode(" ", $output);
	passkey_json_response(
		["error" => $error !== "" ? $error : _("Unable to add the passkey.")],
		400,
	);
}
unset($output);

$_SESSION["ok_msg"] = _("The passkey has been added.");
passkey_json_response(["ok" => true]);
