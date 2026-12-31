<?php
/**
 * Verifies passkey (WebAuthn) responses for v-add-user-passkey and v-check-user-passkey.
 * Runs as root from those scripts only, it is not reachable through the web server.
 *
 * passkey.php register RP_ID ORIGIN CHALLENGE CLIENT_DATA ATTESTATION
 *   Verifies a registration response, prints "CREDENTIAL_ID<TAB>PUBLIC_KEY<TAB>SIGN_COUNT"
 *
 * passkey.php verify RP_ID ORIGIN CHALLENGE CLIENT_DATA AUTHENTICATOR_DATA SIGNATURE PUBLIC_KEY SIGN_COUNT
 *   Verifies an authentication response, prints the new SIGN_COUNT
 *
 * Binary values are base64url encoded, PUBLIC_KEY is the base64 encoded PEM public key.
 * On failure an error is printed and the exit code is 1.
 */

use lbuchs\WebAuthn\WebAuthn;

if (PHP_SAPI !== "cli") {
	exit(1);
}

require_once __DIR__ . "/../../web/inc/vendor/autoload.php";

function passkey_fail(string $message): never {
	echo "Error: " . $message . "\n";
	exit(1);
}

if (!class_exists(WebAuthn::class)) {
	passkey_fail("the WebAuthn library is missing, try running v-add-sys-dependencies");
}

function passkey_decode(string $value, string $name, int $max_length): string {
	if (
		$value === "" ||
		strlen($value) > $max_length ||
		!preg_match('/^[A-Za-z0-9_-]+$/', $value)
	) {
		passkey_fail("invalid " . $name);
	}
	$value = strtr($value, "-_", "+/");
	$value = str_pad($value, strlen($value) + ((4 - (strlen($value) % 4)) % 4), "=");
	$decoded = base64_decode($value, true);
	if ($decoded === false || $decoded === "") {
		passkey_fail("invalid " . $name);
	}
	return $decoded;
}

function passkey_encode(string $value): string {
	return rtrim(strtr(base64_encode($value), "+/", "-_"), "=");
}

// The library only checks that the origin ends with the RP ID, require the exact origin
// of the Control Panel and refuse responses collected in a cross-origin iframe
function passkey_check_client_data(string $client_data, string $origin): void {
	$data = json_decode($client_data);
	if (!is_object($data) || ($data->origin ?? null) !== $origin) {
		passkey_fail("invalid origin");
	}
	if (!empty($data->crossOrigin)) {
		passkey_fail("cross-origin requests are not allowed");
	}
}

// Only keys that can be verified with OpenSSL are accepted (ES256 and RS256)
function passkey_check_public_key(string $pem): void {
	$key = openssl_pkey_get_public($pem);
	$details = $key === false ? false : openssl_pkey_get_details($key);
	$valid =
		is_array($details) &&
		(($details["type"] === OPENSSL_KEYTYPE_EC &&
			($details["ec"]["curve_name"] ?? "") === "prime256v1") ||
			($details["type"] === OPENSSL_KEYTYPE_RSA && $details["bits"] >= 2048));
	if (!$valid) {
		passkey_fail("unsupported public key type, only ES256 and RS256 are supported");
	}
}

function passkey_webauthn(string $rp_id, string $origin): WebAuthn {
	$label = "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?";
	if (strlen($rp_id) > 253 || !preg_match("/^($label\\.)*$label\$/", $rp_id)) {
		passkey_fail("invalid rp_id");
	}
	if (!preg_match("/^https:\/\/" . preg_quote($rp_id, "/") . '(:[1-9][0-9]{0,4})?$/', $origin)) {
		passkey_fail("invalid origin");
	}
	return new WebAuthn("Hestia Control Panel", $rp_id);
}

$action = $argv[1] ?? "";

try {
	if ($action === "register" && $argc === 7) {
		[, , $rp_id, $origin] = $argv;
		$webauthn = passkey_webauthn($rp_id, $origin);
		$challenge = passkey_decode($argv[4], "challenge", 128);
		$client_data = passkey_decode($argv[5], "client data", 8192);
		$attestation = passkey_decode($argv[6], "attestation", 65536);

		passkey_check_client_data($client_data, $origin);
		// User presence and user verification (PIN, biometrics) are both required,
		// so a passkey replaces the password and the second factor
		$data = $webauthn->processCreate($client_data, $attestation, $challenge, true, true, false);
		passkey_check_public_key($data->credentialPublicKey);

		$credential_id = (string) $data->credentialId;
		if ($credential_id === "" || strlen($credential_id) > 1023) {
			passkey_fail("invalid credential id");
		}

		echo passkey_encode($credential_id) .
			"\t" .
			base64_encode($data->credentialPublicKey) .
			"\t" .
			(int) $data->signatureCounter .
			"\n";
		exit(0);
	}

	if ($action === "verify" && $argc === 10) {
		[, , $rp_id, $origin] = $argv;
		$webauthn = passkey_webauthn($rp_id, $origin);
		$challenge = passkey_decode($argv[4], "challenge", 128);
		$client_data = passkey_decode($argv[5], "client data", 8192);
		$authenticator_data = passkey_decode($argv[6], "authenticator data", 8192);
		$signature = passkey_decode($argv[7], "signature", 8192);
		$public_key = base64_decode($argv[8], true);
		if ($public_key === false || !str_starts_with($public_key, "-----BEGIN PUBLIC KEY-----")) {
			passkey_fail("invalid public key");
		}
		if (!ctype_digit($argv[9])) {
			passkey_fail("invalid sign count");
		}

		passkey_check_client_data($client_data, $origin);
		$webauthn->processGet(
			$client_data,
			$authenticator_data,
			$signature,
			$public_key,
			$challenge,
			(int) $argv[9],
			true,
			true,
		);

		echo (int) $webauthn->getSignatureCounter() . "\n";
		exit(0);
	}
} catch (Throwable $e) {
	passkey_fail("passkey verification failed (" . $e->getMessage() . ")");
}

passkey_fail("usage: passkey.php register|verify ...");
