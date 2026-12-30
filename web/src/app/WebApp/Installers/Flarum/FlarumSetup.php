<?php

declare(strict_types=1);

namespace Hestia\WebApp\Installers\Flarum;

use Hestia\System\Util;
use Hestia\WebApp\BaseSetup;
use Hestia\WebApp\InstallationTarget\InstallationTarget;

class FlarumSetup extends BaseSetup
{
    protected array $info = [
        'name' => 'Flarum',
        'group' => 'forum',
        'version' => 'latest',
        'thumbnail' => 'fl-thumb.png',
    ];

    protected array $config = [
        'form' => [
            'forum_title' => ['type' => 'text', 'value' => 'Flarum Forum'],
            'admin_username' => ['value' => 'fladmin', 'required' => true],
            'admin_email' => ['type' => 'email', 'required' => true],
            'admin_password' => ['type' => 'password', 'required' => true],
        ],
        'database' => true,
        'resources' => [
            'composer' => ['src' => 'flarum/flarum'],
        ],
        'server' => [
            'nginx' => [
                'template' => 'flarum-composer',
            ],
            'php' => [
                'supported' => ['8.3', '8.4', '8.5'],
            ],
        ],
    ];

    protected function setupApplication(InstallationTarget $target, array $options): void
    {
        $this->appcontext->createFile(
            $target->getDocRoot('.htaccess'),
            file_get_contents(__DIR__ . '/.htaccess'),
        );

        $this->appcontext->sendPostRequest($target->getUrl(), [
            'forumTitle' => $options['forum_title'],
            'dbDriver' => 'mysql',
            'dbHost' => $target->database->host,
            'dbName' => $target->database->name,
            'dbSchema' => '',
            'dbUsername' => $target->database->user,
            'dbPassword' => $target->database->password,
            'tablePrefix' => 'fl' . Util::generateString(5, false),
            'adminUsername' => $options['admin_username'],
            'adminEmail' => $options['admin_email'],
            'adminPassword' => $options['admin_password'],
            'adminPasswordConfirmation' => $options['admin_password'],
        ],
        [],
            $target->getResolveUrl()
        );
    }
}
