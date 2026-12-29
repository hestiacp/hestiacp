# Git deployment

A web domain can be deployed from a branch of a remote Git repository, for example on GitHub, GitLab, Gitea or Forgejo: with a button, with a command or on every push. Hestia keeps a history of the deployments, and you can return to an earlier one.

Everything runs as the owner of the domain, never as root. Hestia only reads from the repository.

## Set up a domain

1. Edit the web domain and check **Deploy this domain from a Git repository**.
2. Enter the **Repository**:
   - `git@github.com:owner/repository.git` or `ssh://git@example.com:2222/owner/repository.git` for SSH. Private repositories need SSH.
   - `https://github.com/owner/repository.git` for public repositories. An address with a user name or a password is refused.
3. Enter the **Branch** and the **Directory** in the folder of the domain, by default `public_html`.
4. Choose the **Mode**:
   - **Automatic**: on every push to the branch, see [below](#deploy-on-every-push). The button works too.
   - **Manual**: only with the button or the command.
   - **Off**: neither of them.
5. Optionally enter a [**Command After Deployment**](#command-after-deployment).
6. Click **Save**, then **Git Deployments** in the top right.
7. For SSH, copy the **Deploy Key** and add it to the deploy keys of the repository. Read access is enough. Every domain has its own key.
8. Click **Deploy Now**.

The first deployment replaces the default page of Hestia. If the directory has other files, nothing is changed and you are asked whether to overwrite them.

::: tip
If your framework has a public folder, such as `public` in Laravel, keep `public_html` as the directory and [change the root directory](./web-domains#using-a-different-root-directory) of the domain to `/public/`. The rest of the project is in `public_html` then, but it is not served.
:::

## What a deployment does

1. Fetches the branch. The repository itself is kept outside of the domain folder, so there is no `.git` folder on your website.
2. Brings the directory to the state of the last commit:
   - Files that were deleted in the repository are deleted.
   - Changes made on the server to files of the repository are **overwritten**.
   - Files that are not in the repository, such as uploads or `.env`, are kept.
3. Runs the command after deployment.

::: warning
Removing a file only from the repository (`git rm --cached`) also deletes it on the server with the next deployment. Make a copy first if the website needs it.
:::

Only one deployment of a domain runs at a time. A second one waits, and further ones are skipped because the waiting one deploys the last commit anyway.

Submodules and Git LFS are not supported.

## Command after deployment

A single line that runs in the directory after every deployment and every rollback, for example:

- `composer install --no-dev`
- `npm ci && npm run build`
- `bash deploy.sh`, with a script in the repository for anything longer
- `npm ci && touch .restart` for a [web app](./web-apps#restart-from-a-script) in the same directory

It has the same restrictions as web apps and stops after 30 minutes. When it fails, the deployment is shown as failed, but the files stay at the new commit.

The panel waits up to 10 minutes for a deployment you start with the button and then shows an error page. The deployment goes on: open **Git Deployments** again later to see the result.

`php` is the default PHP version of the server, not the one of the domain. Use for example `php8.3 ~/.composer/composer install` for another one.

## Return to an earlier deployment

Hover over the deployment in the **History** and click <i class="fas fa-rotate-left"><span class="visually-hidden">Return to this commit</span></i>. The history has the last 20 deployments.

::: warning
Only files are reverted. Changes that the command after deployment made to a database, such as migrations, are not.
:::

In automatic mode, the next push deploys the last commit of the branch again. Change the mode if you want to stay at the earlier commit.

## Deploy on every push

1. Set the **Mode** to **Automatic** and save. The form now shows the **Webhook URL** and the **Webhook Secret**.
2. Add a webhook to the repository with both values, for push events only:
   - **GitHub**: **Settings** → **Webhooks** → **Add webhook**. Both content types work.
   - **GitLab**: **Settings** → **Webhooks**, with the secret as **Secret token**.
   - **Gitea** and **Forgejo**: **Settings** → **Webhooks** → **Add Webhook**, with the type of the same name.

The webhook URL is an address of the domain, `https://example.com/.well-known/git`, which nginx passes to the panel. The port of the panel doesn’t have to be reachable from the internet. The domain needs SSL and its DNS has to point to the server. For a domain without SSL, the form shows an address with the port of the panel (`8083` by default) instead, and that port must be reachable for the Git provider.

Pushes to other branches and tags are ignored, and so are all pushes while the domain is suspended.

If the webhook doesn’t work, check the answer in the list of deliveries of your Git provider:

| Answer                                         | Reason                                                                                                                                                                        |
| ---------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| No connection                                  | The DNS of the domain has to point to the server. If the URL has the port of the panel, the firewall has to allow it                                                          |
| Certificate error                              | The domain, or the panel if the URL has its port, needs a [valid certificate](../server-administration/ssl-certificates)                                                      |
| `404`                                          | Automatic mode is off, or the DNS points to another server                                                                                                                    |
| `401 Invalid domain or signature`              | The domain or the secret is wrong                                                                                                                                             |
| `200 Ignored: …`                               | The push was not to the branch of the deployment, or the mode is not automatic                                                                                                |
| `202 Deployment requested`, but nothing is new | See the log under **Git Deployments**. The first deployment to a directory with other files has to be made with the button. Nothing is deployed while the domain is suspended |

## Changes to the domain

- **Rename**: the deployment moves along and keeps its key. Change the webhook URL at your Git provider.
- **Change the owner**: turn off Git deployment first, so that the new owner does not get the deploy key.
- **Suspend**: nothing is deployed until the domain is unsuspended.
- **Backup**: settings, deploy key and history are included. When a deleted domain is restored, everything works as before. A domain that still exists keeps its current settings and gets the files of the backup.
- **Turn off** by unchecking the box, or delete the domain: deletes the deploy key, the settings and the history. Turning it off keeps the deployed files. Remove the deploy key and the webhook at your Git provider too.

## Command line

| Command                                                                              | Description                                                                      |
| ------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------- |
| `v-add-web-domain-git USER DOMAIN REPO [BRANCH] [PATH] [MODE] [ACTION]`              | Set up the deployment. `MODE` is `auto`, `manual` or `off`                       |
| `v-change-web-domain-git USER DOMAIN [REPO] [BRANCH] [PATH] [MODE] [ACTION]`         | Change settings. An empty argument keeps the value, `none` removes the command   |
| `v-delete-web-domain-git USER DOMAIN`                                                | Turn it off, the deployed files are kept                                         |
| `v-deploy-web-domain-git USER DOMAIN [FORCE]`                                        | Deploy the last commit. `FORCE` is `yes` to overwrite other files the first time |
| `v-rollback-web-domain-git USER DOMAIN [COMMIT]`                                     | Return to a commit of the history, by default to the last successful one before  |
| `v-list-web-domain-git USER DOMAIN [FORMAT]`, `v-list-web-domains-git USER [FORMAT]` | Settings, deploy key, webhook secret and history                                 |
| `v-list-web-domain-git-log USER DOMAIN`                                              | Log of the last deployment                                                       |
