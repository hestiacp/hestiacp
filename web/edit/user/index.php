<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

ob_start();
$TAB = "USER";

// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";

if (empty($_SESSION["user"])) {
	header("Location: /login/");
	exit();
}

if ($_SESSION["userContext"] === "admin" && $_SESSION["look"] !== "") {
	$user = $_SESSION["look"];
} else {
	$user = $_SESSION["user"];
}

$v_username = $user;

// 2FA setup (as opposed to disabling it) is restricted to the account owner:
// only the person who can prove they hold a valid token should be able to
// activate 2FA for that account.
$is_own_account = $v_username === $_SESSION["user"];

// AJAX: generate a pending 2FA secret without a full page reload, so the
// QR code can appear as soon as the checkbox is ticked. verify_csrf() must not
// redirect here, since a fetch() call needs a JSON response either way.
if (($_REQUEST["ajax"] ?? null) == 1 && ($_REQUEST["twofa_action"] ?? null) === "generate") {
	header("Content-Type: application/json");
	if (!$is_own_account || $read_only === true || !verify_csrf($_REQUEST, true)) {
		http_response_code(403);
		echo json_encode(["success" => false, "error" => _("Invalid request.")]);
		exit();
	}
	exec(
		HESTIA_CMD . "v-generate-user-2fa-secret " . quoteshellarg($v_username),
		$output,
		$return_var,
	);
	if ($return_var !== 0) {
		echo json_encode(["success" => false, "error" => implode("<br>", $output)]);
		exit();
	}
	$secret_data = json_decode(implode("", $output), true);
	$_SESSION["twofa_setup"] = [
		"secret" => $secret_data["SECRET"],
		"qrcode" => $secret_data["QRCODE"],
		"created" => time(),
		"attempts" => 0,
	];
	echo json_encode([
		"success" => true,
		"secret" => $secret_data["SECRET"],
		"qrcode" => $secret_data["QRCODE"],
	]);
	exit();
}

// Prevent other users with admin privileges from editing properties of the ROOT_USER account.
// Only a session whose real logged-in user IS the ROOT_USER may edit it,
// regardless of impersonation state ($_SESSION["look"] is always set by main.php).
if (
	$_SESSION["userContext"] === "admin" &&
	!empty($_SESSION["ROOT_USER"]) &&
	$user === $_SESSION["ROOT_USER"] &&
	$_SESSION["user"] !== $_SESSION["ROOT_USER"]
) {
	header("Location: /list/user/");
	exit();
}

// Check token
verify_csrf($_GET);

// List user
exec(HESTIA_CMD . "v-list-user " . quoteshellarg($v_username) . " json", $output, $return_var);
check_return_code_redirect($return_var, $output, "/list/user/");

$data = json_decode(implode("", $output), true);
unset($output);

// Parse user
$v_password = "";
$v_email = $data[$v_username]["CONTACT"];
$v_package = $data[$v_username]["PACKAGE"];
$v_language = $data[$v_username]["LANGUAGE"];
$v_user_theme = $data[$v_username]["THEME"];
$v_sort_order = $data[$v_username]["PREF_UI_SORT"];
$v_name = $data[$v_username]["NAME"];
$v_shell = $data[$v_username]["SHELL"];
$v_twofa = $data[$v_username]["TWOFA"];
$v_qrcode = $data[$v_username]["QRCODE"];
$v_twofa_backup_count = $data[$v_username]["TWOFA_BACKUP_COUNT"] ?? 0;
$v_twofa_device_name = $data[$v_username]["TWOFA_DEVICE_NAME"] ?? "";
$v_phpcli = $data[$v_username]["PHPCLI"];
$v_role = $data[$v_username]["ROLE"];
$v_login_disabled = $data[$v_username]["LOGIN_DISABLED"];
$v_login_use_iplist = $data[$v_username]["LOGIN_USE_IPLIST"];
$v_login_allowed_ips = $data[$v_username]["LOGIN_ALLOW_IPS"];
$v_ns = $data[$v_username]["NS"];
$nameservers = explode(",", $v_ns);
if (empty($nameservers[0])) {
	$v_ns1 = "";
} else {
	$v_ns1 = $nameservers[0];
}
if (empty($nameservers[1])) {
	$v_ns2 = "";
} else {
	$v_ns2 = $nameservers[1];
}
if (empty($nameservers[2])) {
	$v_ns3 = "";
} else {
	$v_ns3 = $nameservers[2];
}
if (empty($nameservers[3])) {
	$v_ns4 = "";
} else {
	$v_ns4 = $nameservers[3];
}
if (empty($nameservers[4])) {
	$v_ns5 = "";
} else {
	$v_ns5 = $nameservers[4];
}
if (empty($nameservers[5])) {
	$v_ns6 = "";
} else {
	$v_ns6 = $nameservers[5];
}
if (empty($nameservers[6])) {
	$v_ns7 = "";
} else {
	$v_ns7 = $nameservers[6];
}
if (empty($nameservers[7])) {
	$v_ns8 = "";
} else {
	$v_ns8 = $nameservers[7];
}

$v_suspended = $data[$v_username]["SUSPENDED"];
if ($v_suspended == "yes") {
	$v_status = "suspended";
} else {
	$v_status = "active";
}
$v_time = $data[$v_username]["TIME"];
$v_date = $data[$v_username]["DATE"];

// List passkeys
exec(
	HESTIA_CMD . "v-list-user-passkeys " . quoteshellarg($v_username) . " json",
	$output,
	$return_var,
);
$passkeys = $return_var === 0 ? json_decode(implode("", $output), true) : [];
if (!is_array($passkeys)) {
	$passkeys = [];
}
unset($output);
// Passkeys need the domain name of the Control Panel, they don't work with an IP address
require_once $_SERVER["DOCUMENT_ROOT"] . "/inc/passkeys.php";
$passkey_rp = passkey_relying_party();
$passkeys_available = $passkey_rp !== null;

if (empty($v_phpcli)) {
	$v_phpcli = substr(DEFAULT_PHP_VERSION, 4);
}

// A pending (unconfirmed) 2FA secret lives only in the session, never in
// user.conf, until the owner proves they can generate a valid token from
// it. Expire it after 10 minutes so a stale QR code can't be confirmed.
if (!empty($_SESSION["twofa_setup"]) && time() - $_SESSION["twofa_setup"]["created"] > 600) {
	unset($_SESSION["twofa_setup"]);
}

// List packages
exec(HESTIA_CMD . "v-list-user-packages json", $output, $return_var);
$packages = json_decode(implode("", $output), true);
unset($output);

// List languages
exec(HESTIA_CMD . "v-list-sys-languages json", $output, $return_var);
$language = json_decode(implode("", $output), true);
foreach ($language as $lang) {
	$languages[$lang] = translate_json($lang);
}
asort($languages);
unset($output);

// List themes
exec(HESTIA_CMD . "v-list-sys-themes json", $output, $return_var);
$themes = json_decode(implode("", $output), true);
unset($output);

// List shells
exec(HESTIA_CMD . "v-list-sys-shells json", $output, $return_var);
$shells = json_decode(implode("", $output), true);
unset($output);

//List PHP Versions
// List supported php versions
exec(HESTIA_CMD . "v-list-sys-php json", $output, $return_var);
$php_versions = json_decode(implode("", $output), true);
unset($output);

// Check POST request
if (!empty($_POST["save"]) && $read_only !== true) {
	// Check token
	verify_csrf($_POST);

	// A non-ROOT_USER admin must never modify the ROOT_USER account
	if (
		$_SESSION["userContext"] === "admin" &&
		!empty($_SESSION["ROOT_USER"]) &&
		$v_username === $_SESSION["ROOT_USER"] &&
		$_SESSION["user"] !== $_SESSION["ROOT_USER"]
	) {
		header("Location: /list/user/");
		exit();
	}

	// Change password
	if (!empty($_POST["v_password"]) && empty($_SESSION["error_msg"])) {
		// Check password length
		$pw_len = strlen($_POST["v_password"]);
		if (!validate_password($_POST["v_password"])) {
			$_SESSION["error_msg"] = _("Password does not match the minimum requirements.");
		}
		if (empty($_SESSION["error_msg"])) {
			$v_password = tempnam("/tmp", "vst");
			$fp = fopen($v_password, "w");
			fwrite($fp, $_POST["v_password"] . "\n");
			fclose($fp);
			exec(
				HESTIA_CMD .
					"v-change-user-password " .
					quoteshellarg($v_username) .
					" " .
					$v_password,
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			unset($output);
			if (file_exists($v_password)) {
				unlink($v_password);
			}
			$v_password = quoteshellarg($_POST["v_password"]);
		}
	}

	// Two-factor authentication setup is a 3-step flow, restricted to the
	// account owner (an admin editing someone else can only disable it).
	if ($is_own_account && empty($_SESSION["error_msg"])) {
		if (!empty($_POST["v_twofa_confirm"]) && !empty($_SESSION["twofa_setup"]["secret"])) {
			// Step 2: confirm the pending secret with a currently valid token.
			// Only now is anything written to user.conf.
			$pending_secret = $_SESSION["twofa_setup"]["secret"];
			$device_name = trim($_POST["v_twofa_device_name"] ?? "");
			exec(
				HESTIA_CMD .
					"v-add-user-2fa " .
					quoteshellarg($v_username) .
					" " .
					quoteshellarg($pending_secret) .
					" " .
					quoteshellarg($_POST["v_twofa_confirm"]) .
					" " .
					quoteshellarg($device_name),
				$output,
				$return_var,
			);
			if ($return_var == 0) {
				// $output now holds the one-time backup codes
				$_SESSION["twofa_backup_codes"] = $output;
				unset($output);
				unset($_SESSION["twofa_setup"]);

				// List user
				exec(
					HESTIA_CMD . "v-list-user " . quoteshellarg($v_username) . " json",
					$output,
					$return_var,
				);
				check_return_code($return_var, $output);
				$data = json_decode(implode("", $output), true);
				unset($output);

				$v_twofa = $data[$v_username]["TWOFA"];
				$v_twofa_backup_count = $data[$v_username]["TWOFA_BACKUP_COUNT"] ?? 0;
				$v_twofa_device_name = $data[$v_username]["TWOFA_DEVICE_NAME"] ?? "";
			} elseif ($return_var != 9 && preg_match('/^[0-9]{6}$/', $_POST["v_twofa_confirm"])) {
				// Not a wrong code (9 = E_PASSWORD), for example an invalid device
				// name: show the reason and don't count it as a failed attempt
				check_return_code($return_var, $output);
				unset($output);
			} else {
				unset($output);
				sleep(2);
				$_SESSION["twofa_setup"]["attempts"] =
					($_SESSION["twofa_setup"]["attempts"] ?? 0) + 1;
				if ($_SESSION["twofa_setup"]["attempts"] >= 5) {
					unset($_SESSION["twofa_setup"]);
					$_SESSION["error_msg"] = _(
						"Too many failed attempts. Please start the setup again.",
					);
				} else {
					$_SESSION["error_msg"] = _(
						"The code you entered is not valid. Please try again.",
					);
				}
			}
		} elseif (!empty($_POST["v_twofa"]) && empty($v_twofa) && empty($_SESSION["twofa_setup"])) {
			// Step 1: generate a secret, but do not activate it yet
			exec(
				HESTIA_CMD . "v-generate-user-2fa-secret " . quoteshellarg($v_username),
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			if ($return_var == 0) {
				$secret_data = json_decode(implode("", $output), true);
				$_SESSION["twofa_setup"] = [
					"secret" => $secret_data["SECRET"],
					"qrcode" => $secret_data["QRCODE"],
					"created" => time(),
					"attempts" => 0,
				];
			}
			unset($output);
		} elseif (empty($_POST["v_twofa"]) && empty($v_twofa) && !empty($_SESSION["twofa_setup"])) {
			// Step 3: setup was cancelled before confirmation
			unset($_SESSION["twofa_setup"]);
		} elseif (
			!empty($_POST["v_twofa"]) &&
			!empty($v_twofa) &&
			!empty($_POST["v_twofa_new_codes"])
		) {
			// Replace the backup codes. Accounts that enabled 2FA before backup
			// codes existed get their first set this way.
			exec(
				HESTIA_CMD . "v-add-user-2fa-backup-codes " . quoteshellarg($v_username),
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			if ($return_var == 0) {
				$_SESSION["twofa_backup_codes"] = $output;
				$v_twofa_backup_count = count($output);
			}
			unset($output);
		}
	}

	// Disable twofa (the account owner, or an admin editing someone else)
	if (empty($_POST["v_twofa"]) && !empty($v_twofa) && empty($_SESSION["error_msg"])) {
		exec(HESTIA_CMD . "v-delete-user-2fa " . quoteshellarg($v_username), $output, $return_var);
		check_return_code($return_var, $output);
		unset($output);
		$v_twofa = "";
		$v_qrcode = "";
		$v_twofa_backup_count = 0;
		$v_twofa_device_name = "";
		unset($_SESSION["twofa_setup"]);
		unset($_SESSION["twofa_backup_codes"]);
	}

	// Change default sort order
	if ($v_sort_order != $_POST["v_sort_order"] && empty($_SESSION["error_msg"])) {
		$v_sort_order = quoteshellarg($_POST["v_sort_order"]);
		exec(
			HESTIA_CMD .
				"v-change-user-sort-order " .
				quoteshellarg($v_username) .
				" " .
				$v_sort_order,
			$output,
			$return_var,
		);
		check_return_code($return_var, $output);
		unset($_SESSION["userSortOrder"]);
		$_SESSION["userSortOrder"] = $v_sort_order;
		unset($output);
	}

	// Update Control Panel login disabled status (admin only)
	if (empty($_SESSION["error_msg"])) {
		if (empty($_POST["v_login_disabled"])) {
			$_POST["v_login_disabled"] = "";
		}
		if ($_POST["v_login_disabled"] != $v_login_disabled) {
			if ($_POST["v_login_disabled"] == "on") {
				$_POST["v_login_disabled"] = "yes";
			} else {
				$_POST["v_login_disabled"] = "no";
			}
			exec(
				HESTIA_CMD .
					"v-change-user-config-value " .
					quoteshellarg($v_username) .
					" LOGIN_DISABLED " .
					quoteshellarg($_POST["v_login_disabled"]),
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			$data[$user]["LOGIN_DISABLED"] = $_POST["v_login_disabled"];
			unset($output);
		}
	}

	// Update IP whitelist option
	if (empty($_SESSION["error_msg"])) {
		if (empty($_POST["v_login_use_iplist"])) {
			$_POST["v_login_use_iplist"] = "";
		}
		if ($_POST["v_login_use_iplist"] != $v_login_use_iplist) {
			if ($_POST["v_login_use_iplist"] == "on") {
				$_POST["v_login_use_iplist"] = "yes";
			} else {
				$_POST["v_login_use_iplist"] = "no";
			}
			exec(
				HESTIA_CMD .
					"v-change-user-config-value " .
					quoteshellarg($v_username) .
					" LOGIN_USE_IPLIST " .
					quoteshellarg($_POST["v_login_use_iplist"]),
				$output,
				$return_var,
			);
			if ($_POST["v_login_use_iplist"] === "no") {
				exec(
					HESTIA_CMD .
						"v-change-user-config-value " .
						quoteshellarg($v_username) .
						" LOGIN_ALLOW_IPS ''",
					$output,
					$return_var,
				);
				$v_login_allowed_ips = "";
			} else {
				exec(
					HESTIA_CMD .
						"v-change-user-config-value " .
						quoteshellarg($v_username) .
						" LOGIN_ALLOW_IPS " .
						quoteshellarg($_POST["v_login_allowed_ips"]),
					$output,
					$return_var,
				);
				unset($v_login_allowed_ips);
				$v_login_allowed_ips = $_POST["v_login_allowed_ips"];
			}
			check_return_code($return_var, $output);
			$data[$user]["LOGIN_USE_IPLIST"] = $_POST["v_login_use_iplist"];
			unset($output);
		}
	}

	if ($_SESSION["userContext"] === "admin") {
		// Change package (admin only)
		if (
			$v_package != $_POST["v_package"] &&
			$_SESSION["userContext"] === "admin" &&
			empty($_SESSION["error_msg"])
		) {
			$v_package = quoteshellarg($_POST["v_package"]);
			exec(
				HESTIA_CMD .
					"v-change-user-package " .
					quoteshellarg($v_username) .
					" " .
					$v_package,
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			unset($output);
		}

		// Change phpcli (admin only)
		if (
			$v_phpcli != $_POST["v_phpcli"] &&
			$_SESSION["userContext"] === "admin" &&
			empty($_SESSION["error_msg"])
		) {
			$v_phpcli = quoteshellarg($_POST["v_phpcli"]);
			exec(
				HESTIA_CMD .
					"v-change-user-php-cli " .
					quoteshellarg($v_username) .
					" " .
					$v_phpcli,
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			unset($output);
		}

		$_POST["v_role"] = $_POST["v_role"] ?? "";

		if (
			$v_role != $_POST["v_role"] &&
			$_SESSION["userContext"] === "admin" &&
			$v_username != $_SESSION["ROOT_USER"] &&
			empty($_SESSION["error_msg"])
		) {
			if (!empty($_POST["v_role"])) {
				$v_role = quoteshellarg($_POST["v_role"]);
				exec(
					HESTIA_CMD . "v-change-user-role " . quoteshellarg($v_username) . " " . $v_role,
					$output,
					$return_var,
				);
				check_return_code($return_var, $output);
				unset($output);
				$v_role = $_POST["v_role"];
			}
		}
		// Change shell (admin only)
		if (!empty($_POST["v_shell"])) {
			if (
				$v_shell != $_POST["v_shell"] &&
				$_SESSION["userContext"] === "admin" &&
				empty($_SESSION["error_msg"])
			) {
				$v_shell = quoteshellarg($_POST["v_shell"]);

				exec(
					HESTIA_CMD .
						"v-change-user-shell " .
						quoteshellarg($v_username) .
						" " .
						$v_shell,
					$output,
					$return_var,
				);
				check_return_code($return_var, $output);
				unset($output);
			}
		}
	}
	// Change language
	if ($v_language != $_POST["v_language"] && empty($_SESSION["error_msg"])) {
		$v_language = quoteshellarg($_POST["v_language"]);
		exec(
			HESTIA_CMD . "v-change-user-language " . quoteshellarg($v_username) . " " . $v_language,
			$output,
			$return_var,
		);
		check_return_code($return_var, $output);
		if (empty($_SESSION["error_msg"])) {
			if ($_GET["user"] == $_SESSION["user"]) {
				unset($_SESSION["language"]);
				$_SESSION["language"] = $_POST["v_language"];
				// Reload in the new language at the end, after the rest of the form is saved
				$refresh = $_SERVER["REQUEST_URI"];
			}
		}
		unset($output);
	}

	// Change contact email
	if ($v_email != $_POST["v_email"] && empty($_SESSION["error_msg"])) {
		if (!filter_var($_POST["v_email"], FILTER_VALIDATE_EMAIL)) {
			$_SESSION["error_msg"] = _("Please enter a valid email address.");
		} else {
			$v_email = quoteshellarg($_POST["v_email"]);
			exec(
				HESTIA_CMD . "v-change-user-contact " . quoteshellarg($v_username) . " " . $v_email,
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			unset($output);
		}
	}

	// Change full name
	if ($v_name != $_POST["v_name"]) {
		if (empty($_POST["v_name"])) {
			$_SESSION["error_msg"] = _("Please enter a valid contact name.");
		} else {
			$v_name = quoteshellarg($_POST["v_name"]);
			exec(
				HESTIA_CMD . "v-change-user-name " . quoteshellarg($v_username) . " " . $v_name,
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			unset($output);
			$v_name = $_POST["v_name"];
		}
	}

	// Update theme
	if (empty($_SESSION["error_msg"])) {
		if (empty($_SESSION["userTheme"])) {
			$_SESSION["userTheme"] = "";
		}
		if ($_POST["v_user_theme"] != $_SESSION["userTheme"]) {
			exec(
				HESTIA_CMD .
					"v-change-user-theme " .
					quoteshellarg($v_username) .
					" " .
					quoteshellarg($_POST["v_user_theme"]),
				$output,
				$return_var,
			);
			check_return_code($return_var, $output);
			unset($output);
			$v_user_theme = $_POST["v_user_theme"];
			if ($_SESSION["user"] === $v_username) {
				unset($_SESSION["userTheme"]);
				$_SESSION["userTheme"] = $v_user_theme;
			}
		}
	}

	if (!empty($_SESSION["DNS_SYSTEM"])) {
		if ($_SESSION["userContext"] === "admin") {
			// Change NameServers
			if (empty($_POST["v_ns1"])) {
				$_POST["v_ns1"] = "";
			}
			if (empty($_POST["v_ns2"])) {
				$_POST["v_ns2"] = "";
			}
			if (empty($_POST["v_ns3"])) {
				$_POST["v_ns3"] = "";
			}
			if (empty($_POST["v_ns4"])) {
				$_POST["v_ns4"] = "";
			}
			if (empty($_POST["v_ns5"])) {
				$_POST["v_ns5"] = "";
			}
			if (empty($_POST["v_ns6"])) {
				$_POST["v_ns6"] = "";
			}
			if (empty($_POST["v_ns7"])) {
				$_POST["v_ns7"] = "";
			}
			if (empty($_POST["v_ns8"])) {
				$_POST["v_ns8"] = "";
			}

			if (
				$v_ns1 != $_POST["v_ns1"] ||
				$v_ns2 != $_POST["v_ns2"] ||
				$v_ns3 != $_POST["v_ns3"] ||
				$v_ns4 != $_POST["v_ns4"] ||
				$v_ns5 != $_POST["v_ns5"] ||
				$v_ns6 != $_POST["v_ns6"] ||
				$v_ns7 != $_POST["v_ns7"] ||
				($v_ns8 != $_POST["v_ns8"] &&
					empty($_SESSION["error_msg"] && !empty($_POST["v_ns1"]) && $_POST["v_ns2"]))
			) {
				$v_ns1 = quoteshellarg($_POST["v_ns1"]);
				$v_ns2 = quoteshellarg($_POST["v_ns2"]);
				$v_ns3 = quoteshellarg($_POST["v_ns3"]);
				$v_ns4 = quoteshellarg($_POST["v_ns4"]);
				$v_ns5 = quoteshellarg($_POST["v_ns5"]);
				$v_ns6 = quoteshellarg($_POST["v_ns6"]);
				$v_ns7 = quoteshellarg($_POST["v_ns7"]);
				$v_ns8 = quoteshellarg($_POST["v_ns8"]);

				$ns_cmd =
					HESTIA_CMD .
					"v-change-user-ns " .
					quoteshellarg($v_username) .
					" " .
					$v_ns1 .
					" " .
					$v_ns2;
				if (!empty($_POST["v_ns3"])) {
					$ns_cmd = $ns_cmd . " " . $v_ns3;
				}
				if (!empty($_POST["v_ns4"])) {
					$ns_cmd = $ns_cmd . " " . $v_ns4;
				}
				if (!empty($_POST["v_ns5"])) {
					$ns_cmd = $ns_cmd . " " . $v_ns5;
				}
				if (!empty($_POST["v_ns6"])) {
					$ns_cmd = $ns_cmd . " " . $v_ns6;
				}
				if (!empty($_POST["v_ns7"])) {
					$ns_cmd = $ns_cmd . " " . $v_ns7;
				}
				if (!empty($_POST["v_ns8"])) {
					$ns_cmd = $ns_cmd . " " . $v_ns8;
				}
				exec($ns_cmd, $output, $return_var);
				check_return_code($return_var, $output);
				unset($output);

				$v_ns1 = str_replace("'", "", $v_ns1);
				$v_ns2 = str_replace("'", "", $v_ns2);
				$v_ns3 = str_replace("'", "", $v_ns3);
				$v_ns4 = str_replace("'", "", $v_ns4);
				$v_ns5 = str_replace("'", "", $v_ns5);
				$v_ns6 = str_replace("'", "", $v_ns6);
				$v_ns7 = str_replace("'", "", $v_ns7);
				$v_ns8 = str_replace("'", "", $v_ns8);
			}
		}
	}

	// Set success message
	if (empty($_SESSION["error_msg"])) {
		$_SESSION["ok_msg"] = _("Changes have been saved.");
	}

	if (!empty($refresh)) {
		header("Location: $refresh");
		exit();
	}
}

// Determine 2FA display state for the template
if (!empty($v_twofa)) {
	$twofa_state = "on";
} elseif ($is_own_account && !empty($_SESSION["twofa_setup"]["secret"])) {
	$twofa_state = "pending";
	$v_twofa_setup_secret = $_SESSION["twofa_setup"]["secret"];
	$v_twofa_setup_qrcode = $_SESSION["twofa_setup"]["qrcode"];
} else {
	$twofa_state = "off";
}
$v_twofa_backup_codes = $_SESSION["twofa_backup_codes"] ?? null;

// Render page
render_page($user, $TAB, "edit_user");

// Backup codes are shown exactly once, right after they were generated
unset($_SESSION["twofa_backup_codes"]);

// Flush session messages
unset($_SESSION["error_msg"]);
unset($_SESSION["ok_msg"]);
