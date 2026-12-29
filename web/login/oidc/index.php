<?php
// Log in with the OpenID Connect provider configured with v-add-sys-oidc. The panel only starts
// the login (state, nonce and PKCE verifier are kept in the session) and checks the state when
// the provider redirects back. The code is exchanged and the ID token verified as root by
// v-check-user-oidc, so the client secret is not readable for the panel.

use function Hestiacp\quoteshellarg\quoteshellarg;

// The provider redirects back from another site, where the browser doesn't send the
// SameSite=Strict session cookie that holds the state of the login. Load the page again from
// this site, before a new session is started that would replace the cookie.
if (
	(isset($_GET["code"]) || isset($_GET["error"])) &&
	!isset($_COOKIE[session_name()]) &&
	!isset($_GET["continue"])
) {
	$params = array_intersect_key($_GET, array_flip(["code", "state", "error"]));
	$url = "/login/oidc/?" . http_build_query($params + ["continue" => "1"]);
	header("Content-Type: text/html; charset=utf-8");
	header("Cache-Control: no-store");
	header("Referrer-Policy: no-referrer");
	echo '<!doctype html><meta http-equiv="refresh" content="0;url=' .
		htmlspecialchars($url, ENT_QUOTES) .
		'"><a href="' .
		htmlspecialchars($url, ENT_QUOTES) .
		'">Continue</a>';
	exit();
}

define("NO_AUTH_REQUIRED", true);
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";
require_once $_SERVER["DOCUMENT_ROOT"] . "/inc/login.php";

/**
 * Shows an error on the login page.
 */
function oidc_login_error($message) {
	$_SESSION["oidc_error"] = $message;
	header("Location: /login/");
	exit();
}

// Not configured or already logged in
if (
	empty($_SESSION["OIDC_ISSUER"]) ||
	empty($_SESSION["OIDC_AUTHORIZATION_ENDPOINT"]) ||
	isset($_SESSION["user"])
) {
	header("Location: /login/");
	exit();
}
$name = empty($_SESSION["OIDC_NAME"]) ? "OpenID Connect" : $_SESSION["OIDC_NAME"];
$failed = sprintf(_("Unable to log in with %s"), $name);

// Start the login at the provider
if (!isset($_GET["code"]) && !isset($_GET["error"])) {
	// The redirect URI must be registered at the provider, a wrong Host header only fails there
	$host = $_SERVER["HTTP_HOST"] ?? "";
	if (!preg_match('/^([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?$/', $host)) {
		oidc_login_error($failed);
	}
	$verifier = rtrim(strtr(base64_encode(random_bytes(32)), "+/", "-_"), "=");
	$_SESSION["oidc"] = [
		"state" => bin2hex(random_bytes(16)),
		"nonce" => bin2hex(random_bytes(16)),
		"verifier" => $verifier,
		"redirect_uri" => "https://" . $host . "/login/oidc/",
		"time" => time(),
	];
	$endpoint = $_SESSION["OIDC_AUTHORIZATION_ENDPOINT"];
	$query = http_build_query(
		[
			"response_type" => "code",
			"client_id" => $_SESSION["OIDC_CLIENT_ID"],
			"redirect_uri" => $_SESSION["oidc"]["redirect_uri"],
			"scope" => empty($_SESSION["OIDC_SCOPE"]) ? "openid profile" : $_SESSION["OIDC_SCOPE"],
			"state" => $_SESSION["oidc"]["state"],
			"nonce" => $_SESSION["oidc"]["nonce"],
			"code_challenge" => rtrim(
				strtr(base64_encode(hash("sha256", $verifier, true)), "+/", "-_"),
				"=",
			),
			"code_challenge_method" => "S256",
		],
		"",
		"&",
		PHP_QUERY_RFC3986,
	);
	header("Location: " . $endpoint . (str_contains($endpoint, "?") ? "&" : "?") . $query);
	exit();
}

// Callback of the provider: the state must belong to a login started in this session
$login = $_SESSION["oidc"] ?? null;
unset($_SESSION["oidc"]);
if (
	!is_array($login) ||
	!is_string($_GET["state"] ?? null) ||
	!hash_equals($login["state"], $_GET["state"]) ||
	time() - $login["time"] > 600
) {
	oidc_login_error($failed);
}
if (isset($_GET["error"]) || !is_string($_GET["code"] ?? null) || strlen($_GET["code"]) > 4096) {
	oidc_login_error($failed);
}

$ip = get_real_user_ip();
$fp = tmpfile();
fwrite(
	$fp,
	json_encode([
		"code" => $_GET["code"],
		"code_verifier" => $login["verifier"],
		"nonce" => $login["nonce"],
		"redirect_uri" => $login["redirect_uri"],
	]),
);
exec(
	HESTIA_CMD .
		"v-check-user-oidc " .
		quoteshellarg(stream_get_meta_data($fp)["uri"]) .
		" " .
		quoteshellarg($ip),
	$output,
	$return_var,
);
fclose($fp);
if ($return_var !== 0) {
	oidc_login_error($return_var === E_SUSPENDED ? _("Account has been suspended") : $failed);
}
$user = trim($output[0] ?? "");
unset($output);

exec(HESTIA_CMD . "v-list-user " . quoteshellarg($user) . " json", $output, $return_var);
$data = json_decode(implode("", $output), true);
unset($output);
if ($return_var !== 0 || !isset($data[$user])) {
	oidc_login_error($failed);
}

// The provider replaces password and 2FA, a disabled login and the IP allow list still apply
$_SESSION["token"] = bin2hex(random_bytes(16));
if (!is_login_allowed($user, $data[$user], $ip, $_SESSION["token"])) {
	oidc_login_error($failed);
}
header("Location: " . start_user_session($data, $ip, $_SESSION["token"]));
exit();
