<?php
/**
 * OpenID Connect client for the Control Panel login, used by v-add-sys-oidc and
 * v-check-user-oidc. Runs as root from those scripts only, it is not reachable through the
 * web server, so the client secret never has to be readable by the panel.
 *
 * oidc.php discover ISSUER
 *   Reads the discovery document of the provider and prints
 *   "AUTHORIZATION_ENDPOINT<TAB>TOKEN_ENDPOINT<TAB>JWKS_URI<TAB>TOKEN_AUTH_METHOD"
 *
 * oidc.php login REQUEST_FILE SECRET_FILE ISSUER CLIENT_ID TOKEN_ENDPOINT TOKEN_AUTH_METHOD
 *     JWKS_URI USERNAME_CLAIM GROUPS_CLAIM ADMIN_GROUP
 *   REQUEST_FILE is the JSON written by the panel with code, code_verifier, nonce and
 *   redirect_uri. Exchanges the code for the ID token, verifies its signature with the keys of
 *   the provider and the iss, aud, azp, exp, iat and nonce claims, and prints
 *   "USERNAME<TAB>ADMIN" where ADMIN is yes if the user is in ADMIN_GROUP.
 *
 * Only HTTPS is used, plain HTTP only for a provider on the loopback address. ID tokens must be
 * signed with RS256, RS384 or RS512. On failure an error is printed and the exit code is 1.
 */

if (PHP_SAPI !== "cli") {
	exit(1);
}

const OIDC_ALGORITHMS = [
	"RS256" => OPENSSL_ALGO_SHA256,
	"RS384" => OPENSSL_ALGO_SHA384,
	"RS512" => OPENSSL_ALGO_SHA512,
];

// Allowed difference between the clock of the server and the provider, in seconds
const OIDC_LEEWAY = 120;

function oidc_fail(string $message): never {
	echo "Error: " . $message . "\n";
	exit(1);
}

function oidc_base64url_decode(string $value): string {
	if (!preg_match('/^[A-Za-z0-9_-]*$/', $value)) {
		return "";
	}
	$value = strtr($value, "-_", "+/");
	$value = str_pad($value, strlen($value) + ((4 - (strlen($value) % 4)) % 4), "=");
	return (string) base64_decode($value, true);
}

function oidc_is_allowed_url(string $url): bool {
	$parts = parse_url($url);
	if ($parts === false || empty($parts["host"]) || isset($parts["user"])) {
		return false;
	}
	$scheme = $parts["scheme"] ?? "";
	if ($scheme === "https") {
		return true;
	}
	return $scheme === "http" &&
		in_array(strtolower($parts["host"]), ["127.0.0.1", "[::1]", "localhost"], true);
}

/**
 * Sends a GET or (with $post) a form POST request and returns the decoded JSON response.
 */
function oidc_request(string $url, ?array $post = null, array $headers = []): array {
	if (!oidc_is_allowed_url($url)) {
		oidc_fail("only https URLs are allowed: " . $url);
	}
	$curl = curl_init($url);
	$options = [
		CURLOPT_RETURNTRANSFER => true,
		CURLOPT_FOLLOWLOCATION => false,
		CURLOPT_CONNECTTIMEOUT => 5,
		CURLOPT_TIMEOUT => 10,
		CURLOPT_SSL_VERIFYPEER => true,
		CURLOPT_SSL_VERIFYHOST => 2,
		CURLOPT_USERAGENT => "Hestia Control Panel",
		CURLOPT_HTTPHEADER => array_merge(["Accept: application/json"], $headers),
	];
	if (is_file("/etc/ssl/certs/ca-certificates.crt")) {
		$options[CURLOPT_CAINFO] = "/etc/ssl/certs/ca-certificates.crt";
	}
	if ($post !== null) {
		$options[CURLOPT_POST] = true;
		$options[CURLOPT_POSTFIELDS] = http_build_query($post, "", "&", PHP_QUERY_RFC3986);
	}
	curl_setopt_array($curl, $options);
	$body = curl_exec($curl);
	$status = curl_getinfo($curl, CURLINFO_RESPONSE_CODE);
	if ($body === false) {
		oidc_fail("request to " . $url . " failed: " . curl_error($curl));
	}
	$data = json_decode($body, true);
	if ($status !== 200 || !is_array($data)) {
		$detail = is_string($data["error"] ?? null) ? " (" . $data["error"] . ")" : "";
		oidc_fail("request to " . $url . " failed with HTTP " . $status . $detail);
	}
	return $data;
}

function oidc_der_length(int $length): string {
	if ($length < 128) {
		return chr($length);
	}
	$bytes = ltrim(pack("N", $length), "\0");
	return chr(0x80 | strlen($bytes)) . $bytes;
}

function oidc_der_integer(string $bytes): string {
	$bytes = ltrim($bytes, "\0");
	if ($bytes === "" || ord($bytes[0]) > 0x7f) {
		$bytes = "\0" . $bytes;
	}
	return "\x02" . oidc_der_length(strlen($bytes)) . $bytes;
}

/**
 * Converts the modulus and exponent of an RSA JWK to a PEM public key (SubjectPublicKeyInfo).
 */
function oidc_rsa_pem(string $n, string $e): string {
	$key = oidc_der_integer($n) . oidc_der_integer($e);
	$key = "\x30" . oidc_der_length(strlen($key)) . $key;
	// AlgorithmIdentifier rsaEncryption (1.2.840.113549.1.1.1) with NULL parameters
	$algorithm = "\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01\x05\x00";
	$bit_string = "\x03" . oidc_der_length(strlen($key) + 1) . "\0" . $key;
	$info = $algorithm . $bit_string;
	return "-----BEGIN PUBLIC KEY-----\n" .
		chunk_split(base64_encode("\x30" . oidc_der_length(strlen($info)) . $info), 64, "\n") .
		"-----END PUBLIC KEY-----\n";
}

/**
 * Verifies the signature and the claims of an ID token and returns its claims.
 */
function oidc_verify_id_token(
	string $id_token,
	array $jwks,
	string $issuer,
	string $client_id,
	string $nonce,
	?int $now = null,
): array {
	$now ??= time();
	$parts = explode(".", $id_token);
	if (count($parts) !== 3) {
		oidc_fail("invalid ID token");
	}
	$header = json_decode(oidc_base64url_decode($parts[0]), true);
	$claims = json_decode(oidc_base64url_decode($parts[1]), true);
	$signature = oidc_base64url_decode($parts[2]);
	if (!is_array($header) || !is_array($claims) || $signature === "") {
		oidc_fail("invalid ID token");
	}

	// Only RSA signatures, never "none" or an HMAC with a key chosen by someone else
	$algorithm = $header["alg"] ?? "";
	if (!is_string($algorithm) || !isset(OIDC_ALGORITHMS[$algorithm])) {
		oidc_fail("unsupported ID token algorithm");
	}
	$kid = $header["kid"] ?? null;
	$keys = array_filter($jwks["keys"] ?? [], function ($key) use ($algorithm, $kid) {
		return is_array($key) &&
			($key["kty"] ?? "") === "RSA" &&
			($key["use"] ?? "sig") === "sig" &&
			($key["alg"] ?? $algorithm) === $algorithm &&
			($kid === null || ($key["kid"] ?? null) === $kid) &&
			is_string($key["n"] ?? null) &&
			is_string($key["e"] ?? null);
	});
	if (count($keys) !== 1) {
		oidc_fail("no matching key for the ID token");
	}
	$key = reset($keys);
	$public_key = openssl_pkey_get_public(
		oidc_rsa_pem(oidc_base64url_decode($key["n"]), oidc_base64url_decode($key["e"])),
	);
	if (
		$public_key === false ||
		openssl_pkey_get_details($public_key)["bits"] < 2048 ||
		openssl_verify(
			$parts[0] . "." . $parts[1],
			$signature,
			$public_key,
			OIDC_ALGORITHMS[$algorithm],
		) !== 1
	) {
		oidc_fail("invalid ID token signature");
	}

	$audience = $claims["aud"] ?? null;
	$audience = is_string($audience) ? [$audience] : $audience;
	if (($claims["iss"] ?? null) !== $issuer) {
		oidc_fail("invalid ID token issuer");
	}
	if (!is_array($audience) || !in_array($client_id, $audience, true)) {
		oidc_fail("invalid ID token audience");
	}
	// With several audiences the token must have been issued to this client
	if (
		(count($audience) > 1 || isset($claims["azp"])) &&
		($claims["azp"] ?? null) !== $client_id
	) {
		oidc_fail("invalid ID token authorized party");
	}
	if (!is_int($claims["exp"] ?? null) || $claims["exp"] + OIDC_LEEWAY < $now) {
		oidc_fail("ID token expired");
	}
	if (!is_int($claims["iat"] ?? null) || $claims["iat"] - OIDC_LEEWAY > $now) {
		oidc_fail("invalid ID token issue time");
	}
	if (!is_string($claims["nonce"] ?? null) || !hash_equals($nonce, $claims["nonce"])) {
		oidc_fail("invalid ID token nonce");
	}
	return $claims;
}

function oidc_discover(string $issuer): void {
	$config = oidc_request(rtrim($issuer, "/") . "/.well-known/openid-configuration");
	if (($config["issuer"] ?? null) !== $issuer) {
		oidc_fail("the provider reports the issuer " . json_encode($config["issuer"] ?? null));
	}
	foreach (["authorization_endpoint", "token_endpoint", "jwks_uri"] as $endpoint) {
		$url = $config[$endpoint] ?? "";
		if (!is_string($url) || !oidc_is_allowed_url($url) || preg_match('/[\s\'"]/', $url)) {
			oidc_fail("invalid " . $endpoint);
		}
	}
	$algorithms = $config["id_token_signing_alg_values_supported"] ?? ["RS256"];
	if (!array_intersect(array_keys(OIDC_ALGORITHMS), (array) $algorithms)) {
		oidc_fail("the provider doesn't sign ID tokens with RS256, RS384 or RS512");
	}
	// client_secret_basic is the default of the specification
	$methods = (array) ($config["token_endpoint_auth_methods_supported"] ?? [
		"client_secret_basic",
	]);
	$method = in_array("client_secret_basic", $methods, true)
		? "client_secret_basic"
		: (in_array("client_secret_post", $methods, true)
			? "client_secret_post"
			: "");
	if ($method === "") {
		oidc_fail("the provider supports neither client_secret_basic nor client_secret_post");
	}
	echo implode("\t", [
		$config["authorization_endpoint"],
		$config["token_endpoint"],
		$config["jwks_uri"],
		$method,
	]) . "\n";
}

function oidc_login(array $args): void {
	[
		$request_file,
		$secret_file,
		$issuer,
		$client_id,
		$token_endpoint,
		$auth_method,
		$jwks_uri,
		$username_claim,
		$groups_claim,
		$admin_group,
	] = array_pad($args, 10, "");

	$request = json_decode((string) file_get_contents($request_file), true);
	foreach (["code", "code_verifier", "nonce", "redirect_uri"] as $field) {
		if (!is_string($request[$field] ?? null) || $request[$field] === "") {
			oidc_fail("invalid login request");
		}
	}
	$secret = is_file($secret_file) ? rtrim((string) file_get_contents($secret_file), "\n") : "";

	// Exchange the authorization code, PKCE binds it to this login
	$post = [
		"grant_type" => "authorization_code",
		"code" => $request["code"],
		"redirect_uri" => $request["redirect_uri"],
		"code_verifier" => $request["code_verifier"],
	];
	$headers = [];
	if ($secret !== "" && $auth_method === "client_secret_basic") {
		$headers[] =
			"Authorization: Basic " .
			base64_encode(rawurlencode($client_id) . ":" . rawurlencode($secret));
	} else {
		$post["client_id"] = $client_id;
		if ($secret !== "") {
			$post["client_secret"] = $secret;
		}
	}
	$tokens = oidc_request($token_endpoint, $post, $headers);
	if (!is_string($tokens["id_token"] ?? null)) {
		oidc_fail("the provider didn't return an ID token");
	}

	$claims = oidc_verify_id_token(
		$tokens["id_token"],
		oidc_request($jwks_uri),
		$issuer,
		$client_id,
		$request["nonce"],
	);

	$username = $claims[$username_claim] ?? null;
	if (
		!is_string($username) ||
		!preg_match('/^[[:alnum:]][-|\.|_[:alnum:]]{0,28}[[:alnum:]]$/', $username)
	) {
		oidc_fail("the ID token has no valid " . $username_claim . " claim");
	}
	$groups = $claims[$groups_claim] ?? [];
	$groups = is_string($groups) ? [$groups] : (is_array($groups) ? $groups : []);
	$admin = $admin_group !== "" && in_array($admin_group, $groups, true) ? "yes" : "no";

	echo $username . "\t" . $admin . "\n";
}

// Only run when called directly
if (realpath($_SERVER["SCRIPT_FILENAME"] ?? "") === realpath(__FILE__)) {
	switch ($argv[1] ?? "") {
		case "discover":
			oidc_discover($argv[2] ?? "");
			break;
		case "login":
			oidc_login(array_slice($argv, 2));
			break;
		default:
			oidc_fail("unknown command");
	}
}
