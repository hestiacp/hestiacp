<?php
/**
 * Creates passkey (WebAuthn) responses like an authenticator for the passkey tests in test.bats.
 *
 * passkey-fixture.php register KEY_FILE RP_ID ORIGIN CHALLENGE
 *   Creates a P-256 key in KEY_FILE and prints "CLIENT_DATA ATTESTATION CREDENTIAL_ID"
 *
 * passkey-fixture.php login KEY_FILE RP_ID ORIGIN CHALLENGE SIGN_COUNT [FLAGS]
 *   Prints "CLIENT_DATA AUTHENTICATOR_DATA SIGNATURE", FLAGS defaults to 5 (user present
 *   and user verified)
 *
 * All values are base64url encoded.
 */

function b64url(string $data): string {
	return rtrim(strtr(base64_encode($data), "+/", "-_"), "=");
}

function cbor_head(int $major, int $length): string {
	if ($length < 24) {
		return chr(($major << 5) | $length);
	}
	if ($length < 256) {
		return chr(($major << 5) | 24) . chr($length);
	}
	return chr(($major << 5) | 25) . pack("n", $length);
}

function cbor_int(int $value): string {
	return $value >= 0 ? cbor_head(0, $value) : cbor_head(1, -1 - $value);
}

function cbor_bytes(string $value): string {
	return cbor_head(2, strlen($value)) . $value;
}

function cbor_text(string $value): string {
	return cbor_head(3, strlen($value)) . $value;
}

function cbor_map(array $pairs): string {
	$map = cbor_head(5, count($pairs));
	foreach ($pairs as [$key, $value]) {
		$map .= $key . $value;
	}
	return $map;
}

function client_data(string $type, string $challenge, string $origin): string {
	return json_encode(
		["type" => $type, "challenge" => $challenge, "origin" => $origin, "crossOrigin" => false],
		JSON_UNESCAPED_SLASHES,
	);
}

[, $action, $key_file, $rp_id, $origin, $challenge] = $argv + array_fill(0, 6, "");

if ($action === "register") {
	$key = openssl_pkey_new([
		"private_key_type" => OPENSSL_KEYTYPE_EC,
		"curve_name" => "prime256v1",
	]);
	openssl_pkey_export($key, $pem);
	file_put_contents($key_file, $pem);
	$details = openssl_pkey_get_details($key);
	$x = str_pad($details["ec"]["x"], 32, "\0", STR_PAD_LEFT);
	$y = str_pad($details["ec"]["y"], 32, "\0", STR_PAD_LEFT);

	// COSE key: kty EC2, alg ES256, crv P-256
	$cose_key = cbor_map([
		[cbor_int(1), cbor_int(2)],
		[cbor_int(3), cbor_int(-7)],
		[cbor_int(-1), cbor_int(1)],
		[cbor_int(-2), cbor_bytes($x)],
		[cbor_int(-3), cbor_bytes($y)],
	]);
	$credential_id = random_bytes(32);
	// Flags: user present, user verified, attested credential data
	$authenticator_data =
		hash("sha256", $rp_id, true) .
		chr(0x45) .
		pack("N", 0) .
		str_repeat("\0", 16) .
		pack("n", strlen($credential_id)) .
		$credential_id .
		$cose_key;
	$attestation = cbor_map([
		[cbor_text("fmt"), cbor_text("none")],
		[cbor_text("attStmt"), cbor_map([])],
		[cbor_text("authData"), cbor_bytes($authenticator_data)],
	]);

	echo b64url(client_data("webauthn.create", $challenge, $origin)) .
		" " .
		b64url($attestation) .
		" " .
		b64url($credential_id) .
		"\n";
	exit(0);
}

if ($action === "login") {
	$key = openssl_pkey_get_private(file_get_contents($key_file));
	$flags = (int) ($argv[7] ?? 5);
	$authenticator_data = hash("sha256", $rp_id, true) . chr($flags) . pack("N", (int) $argv[6]);
	$client_data = client_data("webauthn.get", $challenge, $origin);
	openssl_sign(
		$authenticator_data . hash("sha256", $client_data, true),
		$signature,
		$key,
		OPENSSL_ALGO_SHA256,
	);

	echo b64url($client_data) . " " . b64url($authenticator_data) . " " . b64url($signature) . "\n";
	exit(0);
}

fwrite(STDERR, "usage: passkey-fixture.php register|login ...\n");
exit(1);
