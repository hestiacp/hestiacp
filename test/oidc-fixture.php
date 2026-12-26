<?php
/**
 * OpenID Connect provider for the OIDC tests in test.bats, run with the built-in web server:
 *
 *   php -S 127.0.0.1:18089 oidc-fixture.php
 *
 * The provider reads its settings from /tmp/hestia-test-oidc/config.json on every request:
 *   code, code_verifier, client_id, client_secret  expected in the token request
 *   claims                                        claims of the ID token, iss, aud, iat and exp
 *                                                 are added unless they are set
 *   alg                                           RS256 (default), none or HS256 (signed with
 *                                                 the public key as HMAC secret)
 *   sign_key                                      sign with another key file than key.pem
 * The signing key is /tmp/hestia-test-oidc/key.pem.
 */

const OIDC_FIXTURE_DIR = "/tmp/hestia-test-oidc";
const OIDC_FIXTURE_ISSUER = "http://127.0.0.1:18089";

function b64url(string $data): string {
	return rtrim(strtr(base64_encode($data), "+/", "-_"), "=");
}

function respond(int $status, array $data): void {
	http_response_code($status);
	header("Content-Type: application/json");
	echo json_encode($data, JSON_UNESCAPED_SLASHES);
}

$config = json_decode((string) file_get_contents(OIDC_FIXTURE_DIR . "/config.json"), true) ?: [];
$key = openssl_pkey_get_private("file://" . OIDC_FIXTURE_DIR . "/key.pem");
$details = openssl_pkey_get_details($key);
$path = parse_url($_SERVER["REQUEST_URI"], PHP_URL_PATH);
// Discovery below another path reports the issuer above, for the test with a wrong issuer
if (str_ends_with((string) $path, "/.well-known/openid-configuration")) {
	$path = "/.well-known/openid-configuration";
}

switch ($path) {
	case "/.well-known/openid-configuration":
		respond(200, [
			"issuer" => OIDC_FIXTURE_ISSUER,
			"authorization_endpoint" => OIDC_FIXTURE_ISSUER . "/authorize",
			"token_endpoint" => OIDC_FIXTURE_ISSUER . "/token",
			"jwks_uri" => OIDC_FIXTURE_ISSUER . "/jwks",
			"response_types_supported" => ["code"],
			"id_token_signing_alg_values_supported" => ["RS256"],
			"token_endpoint_auth_methods_supported" => ["client_secret_basic"],
		]);
		break;

	case "/jwks":
		respond(200, [
			"keys" => [
				[
					"kty" => "RSA",
					"use" => "sig",
					"alg" => "RS256",
					"kid" => "test",
					"n" => b64url($details["rsa"]["n"]),
					"e" => b64url($details["rsa"]["e"]),
				],
			],
		]);
		break;

	case "/token":
		$auth = getallheaders()["Authorization"] ?? "";
		$expected =
			"Basic " .
			base64_encode(
				rawurlencode($config["client_id"] ?? "") .
					":" .
					rawurlencode($config["client_secret"] ?? ""),
			);
		if ($auth !== $expected) {
			respond(401, ["error" => "invalid_client"]);
			break;
		}
		if (
			($_POST["grant_type"] ?? "") !== "authorization_code" ||
			($_POST["code"] ?? "") !== ($config["code"] ?? null) ||
			($_POST["code_verifier"] ?? "") !== ($config["code_verifier"] ?? null)
		) {
			respond(400, ["error" => "invalid_grant"]);
			break;
		}

		$alg = $config["alg"] ?? "RS256";
		$claims = ($config["claims"] ?? []) + [
			"iss" => OIDC_FIXTURE_ISSUER,
			"aud" => $config["client_id"] ?? "",
			"iat" => time(),
			"exp" => time() + 300,
		];
		$input =
			b64url(json_encode(["alg" => $alg, "typ" => "JWT", "kid" => "test"])) .
			"." .
			b64url(json_encode($claims));
		if ($alg === "none") {
			$signature = "";
		} elseif ($alg === "HS256") {
			$signature = hash_hmac("sha256", $input, $details["key"], true);
		} else {
			$sign_key = isset($config["sign_key"])
				? openssl_pkey_get_private("file://" . $config["sign_key"])
				: $key;
			openssl_sign($input, $signature, $sign_key, OPENSSL_ALGO_SHA256);
		}
		respond(200, [
			"access_token" => "test",
			"token_type" => "Bearer",
			"id_token" => $input . "." . b64url($signature),
		]);
		break;

	default:
		respond(404, ["error" => "not_found"]);
}
