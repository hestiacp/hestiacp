<?php
// Helpers for adding passkeys (/add/passkey/) and logging in with a passkey (/login/passkey/).
// The browser runs the WebAuthn ceremony, the responses are verified by v-add-user-passkey
// and v-check-user-passkey.

// Maximum number of passkeys per user, the same as PASSKEY_LIMIT in func/passkey.sh
const PASSKEY_LIMIT = 20;

/**
 * Message to show when passkey_relying_party() returns null.
 */
function passkey_unavailable_message() {
	return _(
		"Passkeys can only be used when the Control Panel is opened with its domain name, not with an IP address or through a proxy on another port.",
	);
}

/**
 * Passkeys are bound to the domain name the Control Panel is opened with (the relying party).
 * Returns the RP ID and the origin the browser must report, or null when passkeys can't be
 * used because the Control Panel is opened with an IP address or through a proxy on another
 * port.
 *
 * @return array|null ["id" => "panel.example.com", "origin" => "https://panel.example.com:8083"]
 */
function passkey_relying_party() {
	$host = strtolower($_SERVER["HTTP_HOST"] ?? "");
	$label = "[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?";
	if (!preg_match("/^(?<id>(?:$label\\.)*$label)(?::(?<port>[0-9]+))?\$/", $host, $matches)) {
		return null;
	}
	if (strlen($matches["id"]) > 253 || preg_match('/^[0-9.]+$/', $matches["id"])) {
		return null;
	}
	// The port must be the one the request was received on, never the one in the Host header:
	// a page on another port of the same host (e.g. a website on 443) may use the same RP ID,
	// so the origin is what tells its responses apart from the ones of the Control Panel
	$port = (string) ($_SERVER["SERVER_PORT"] ?? "");
	if (!preg_match('/^[1-9][0-9]{0,4}$/', $port)) {
		return null;
	}
	// Behind a proxy on another port the browser reports the origin of the proxy. It is not
	// known here and the Host header can't be trusted for it, so every passkey would be
	// refused after the device has created it.
	if (($matches["port"] ?? "443") !== $port) {
		return null;
	}
	$origin = "https://" . $matches["id"] . ($port !== "443" ? ":" . $port : "");
	return ["id" => $matches["id"], "origin" => $origin];
}

function passkey_base64url_encode($data) {
	return rtrim(strtr(base64_encode($data), "+/", "-_"), "=");
}

/**
 * Returns the base64url encoded value of a request field, or null if it is missing or invalid.
 */
function passkey_request_value($name, $max_length) {
	$value = $_POST[$name] ?? "";
	if (
		!is_string($value) ||
		strlen($value) > $max_length ||
		!preg_match('/^[A-Za-z0-9_-]+$/', $value)
	) {
		return null;
	}
	return $value;
}

/**
 * Creates a new challenge for a passkey ceremony and remembers it in the session.
 *
 * @param string $ceremony "login" or "register"
 * @param array $rp the relying party from passkey_relying_party()
 * @param array $data additional values to remember
 * @return string the base64url encoded challenge
 */
function passkey_create_challenge($ceremony, $rp, $data = []) {
	$challenge = passkey_base64url_encode(random_bytes(32));
	$_SESSION["passkey_" . $ceremony] = $data + [
		"challenge" => $challenge,
		"rp_id" => $rp["id"],
		"origin" => $rp["origin"],
		"expires" => time() + 600,
	];
	return $challenge;
}

/**
 * Returns the remembered challenge of a passkey ceremony, or null if there is none or it has
 * expired. A challenge can only be used once.
 */
function passkey_take_challenge($ceremony, $rp) {
	$state = $_SESSION["passkey_" . $ceremony] ?? null;
	unset($_SESSION["passkey_" . $ceremony]);
	if (
		!is_array($state) ||
		$state["expires"] < time() ||
		$state["rp_id"] !== $rp["id"] ||
		$state["origin"] !== $rp["origin"]
	) {
		return null;
	}
	return $state;
}

// The Control Panel's nginx replaces 403, 404 and 5xx responses with its error pages
// (fastcgi_intercept_errors), so errors are sent with 400 to keep the JSON message
function passkey_json_response($data, $status = 200) {
	http_response_code($status);
	header("Content-Type: application/json");
	header("Cache-Control: no-store");
	echo json_encode($data);
	exit();
}
