<?php

declare(strict_types=1);

namespace Hestia\WebApp\Installers\WordPress;

use Hestia\System\Util;
use Hestia\WebApp\BaseSetup;
use Hestia\WebApp\InstallationTarget\InstallationTarget;

class WordPressSetup extends BaseSetup {
    protected array $info = [
        "name" => "WordPress",
        "group" => "cms",
        "version" => "latest",
        "thumbnail" => "wordpress-logo.svg",
    ];

    protected array $config = [
        "form" => [
            "site_name" => ["type" => "text", "value" => "WordPress Blog"],
            "username" => ["value" => "wpadmin", "required" => true],
            "email" => ["type" => "email", "required" => true],
            "password" => ["type" => "password", "required" => true],
            "language" => [
                "type" => "select",
                "value" => "en_US",
                "options" => [
                    "ar" => "Arabic",
                    "cs_CZ" => "Czech",
                    "de_DE" => "German",
                    "es_ES" => "Spanish",
                    "en_US" => "English",
                    "fr_FR" => "French",
                    "hu_HU" => "Hungarian",
                    "it_IT" => "Italian",
                    "ja" => "Japanese",
                    "nl_NL" => "Dutch",
                    "pt_PT" => "Portuguese",
                    "pt_BR" => "Portuguese (Brazil)",
                    "sk_SK" => "Slovak",
                    "sr_RS" => "Serbian",
                    "sv_SE" => "Swedish",
                    "tr_TR" => "Turkish",
                    "ru_RU" => "Russian",
                    "uk" => "Ukrainian",
                    "zh_CN" => "Simplified Chinese (China)",
                    "zh_TW" => "Traditional Chinese",
                ],
            ],
        ],
        "database" => true,
        "resources" => [
            "wp" => ["src" => "https://wordpress.org/latest.tar.gz"],
        ],
        "server" => [
            "nginx" => [
                "template" => "wordpress",
            ],
            "php" => [
                "supported" => ["7.4", "8.0", "8.1", "8.2", "8.3", "8.4", "8.5"],
            ],
        ],
    ];

    protected function setupApplication(InstallationTarget $target, array $options = null): void {
        $this->appcontext->runWp($options["php_version"], [
            "config",
            "create",
            "--dbname=" . $target->database->name,
            "--dbuser=" . $target->database->user,
            "--dbpass=" . $target->database->password,
            "--dbhost=" . $target->database->host,
            "--dbprefix=" . "wp_" . Util::generateString(5, false) . "_",
            "--dbcharset=utf8mb4",
            "--locale=" . $options["language"],
            "--path=" . $target->getDocRoot(),
        ]);

        // WordPress CLI seems to have a bug that when site name has a space it will be seen as an
        // extra argument. Even when properly escaped. For now just install with install.php
        $this->appcontext->sendPostRequest(
            $target->getUrl() .
                "/" .
                $options["install_directory"] .
                "/wp-admin/install.php?step=2",
            [
                "weblog_title" => $options["site_name"],
                "user_name" => $options["username"],
                "admin_password" => $options["password"],
                "admin_password2" => $options["password"],
                "admin_email" => $options["email"],
            ],
            [],
            $target->getResolveUrl()
        );

        // install.php also answers with a normal page when it refuses to install
        try {
            $this->appcontext->runWp($options["php_version"], [
                "core",
                "is-installed",
                "--path=" . $target->getDocRoot(),
            ]);
        } catch (\RuntimeException) {
            throw new \RuntimeException(
                "WordPress could not be installed. Please check the username and email address.",
            );
        }

        // If en_US was downloaded as a fallback, install and activate the selected language
        if ($options["language"] !== "en_US") {
            try {
                $this->appcontext->runWp($options["php_version"], [
                    "language",
                    "core",
                    "install",
                    $options["language"],
                    "--activate",
                    "--path=" . $target->getDocRoot(),
                ]);
            } catch (\RuntimeException) {
                // Do not block the installation if the language pack fails
            }
        }
    }
}
