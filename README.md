[![tests](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml?query=branch%3Amain)

# ddev-perimetre

Périmètre's DDEV add-on for WordPress sites. It holds the DDEV tooling that's the same on every site; each site keeps only its own settings.

Today it provides:

- `ddev pull <env>`: a scrubbed copy of a site's database, plus the plugins the repo doesn't track, from Cloudways or WP Engine
- media without copying it: uploads missing locally are fetched from the live site
- `ddev pull-uploads <env>`: a full copy of the uploads, when a developer wants one
- `ddev backup <env>`: a copy of a server's database and plugins (and uploads, when asked), kept apart, without changing anything local
- `ddev push-to <env>`: the local site copied to a server that isn't live yet, overwriting it
- a local guard, so the copy can't act on the outside world

## Install on a site

```bash
ddev add-on get perimetre/ddev-perimetre
ddev restart
```

Then add the site's settings in `.ddev/perimetre.yaml` (below) and commit `.ddev/` (the add-on's files and the settings; DDEV's own `.ddev/.gitignore` and the add-on's keep out what's generated or per machine). New sites get all of this from the `wp-project-setup` skill.

A new site can install the add-on before it has a server: the local guard works from the start, the media proxy stays off, and `ddev pull` only says there's nothing to pull from yet. Add the environments once the servers exist.

A site that already runs locally: the first pull replaces your local database (a snapshot is kept, see below), makes the plugins the server has match it, and may change WordPress core. Remove any uploads proxy you set up yourself in `.ddev/nginx/` first: the add-on's replaces it.

## Site settings: `.ddev/perimetre.yaml`

Committed, the same for every developer. Nothing about a developer goes here. A site lists the environments it has, each on Cloudways or WP Engine, usually `prod`, `staging` and `dev`.

**Other names.** A site with more servers than that, such as one codebase run as several regional sites, can use other environment names: `na-prod`, `eu-staging`, and so on (a-z, 0-9, `-` and `_`). The add-on ships providers for `prod`, `staging` and `dev` only, so `ddev start` writes `.ddev/providers/<env>.yaml` for each other environment in this file, and removes the ones it wrote for environments taken out. After adding an environment, run `ddev restart` before `ddev pull <env>`, and commit the new provider file, so others can pull it before their next restart. A provider file the add-on didn't write is never changed. On Cloudways, the built SSH username includes the full name: `jdoe-acme-na-prod` for `project: acme`.

| Key | What it is |
|---|---|
| `project` | Short project slug, used to build Cloudways SSH usernames. Not needed when every environment has a `user` |
| `environments.<env>.host` | The server's address. Cloudways: the server's IP. WP Engine: `<environment name>.ssh.wpengine.net` |
| `environments.<env>.path` | WordPress's folder on the server, as the SSH user sees it. WP Engine: `/sites/<environment name>` |
| `environments.<env>.user` | Only when everyone logs in with the same SSH username. WP Engine: the environment name. On Cloudways each developer has their own, so leave it out (see Pulling) |
| `environments.<env>.media_url` | Optional: where missing uploads come from after pulling this environment. Default: the environment's own site URL. Set it when that environment doesn't keep every file, for example staging pointing to prod |
| `scrub.delete_options` | Options holding secrets (API keys, tokens), deleted after import |
| `scrub.empty_tables` | Tables with personal data (plugin tables, with prefix), emptied after import |
| `allowed_hosts` | Hosts WordPress may still call locally, on top of `*.wordpress.org` |
| `addon_version` | Optional: keep the site on this release of the add-on (`v0.4.0`) instead of updating to the latest. For when a release misbehaves on this site |

```yaml
project: flexdeco
environments:
  prod:
    host: 203.0.113.10
    path: /home/123456.cloudwaysapps.com/abcdefghij/public_html
  staging:
    host: 203.0.113.10
    path: /home/123456.cloudwaysapps.com/klmnopqrst/public_html
    media_url: https://www.flexdeco.com
  dev:                                 # on WP Engine
    host: flexdecodev.ssh.wpengine.net
    path: /sites/flexdecodev
    user: flexdecodev                  # shared by everyone, so it's a site setting
scrub:
  delete_options: []
  empty_tables: []
allowed_hosts: []
```

An optional `.ddev/perimetre-post-pull.sh`, also the site's own, runs in the web container after every import, for anything only that site needs.

## Pulling

```bash
ddev pull prod      # or: ddev pull staging, ddev pull dev, ddev pull na-prod...
```

The SSH steps run on your machine with your own SSH setup. What each developer needs depends on the host:

- **Cloudways:** an app user on each app, named `<user part of their git email>-<project>-<env>` (for example `yproulx-flexdeco-prod`), with their SSH key on it, and SSH access turned on for the app. The pull builds that name from `git config user.email`; if yours differs, set `user` for that environment in your own `local.yaml`.
- **WP Engine:** a User Portal user with access to the environment (the "Partial" role limits someone to chosen environments), and an ed25519 SSH key in their portal profile. Everyone logs in as the environment name, set as `user` in the site's file; your key is what identifies you. If your SSH agent holds several keys, set `IdentitiesOnly` with your WP Engine key for `*.ssh.wpengine.net` in your own `~/.ssh/config`: the gateway disconnects after about six rejected keys.

What a pull does:

1. Checks that your `wp-config.php` reads the same table prefix as the server's (see below), then exports the database over SSH. Saves your local database as a DDEV snapshot (`perimetre-before-pull-<env>-<date>-<time>`, unless it's empty), prints how to restore and delete it, then imports the export. Snapshots stay in `.ddev/db_snapshots` (not committed) until you delete them: list them with `ddev snapshot --list`, delete one with `ddev snapshot --cleanup --name <name> -y`.
2. Makes local WordPress core match the server's version: downloads it if it's missing, replaces it if it differs (`wp-content` is never touched).
3. Scrubs it, every time:
   - users anonymized and named after their role and ID (`editor10`, `editor10@example.test`); the lowest-ID administrator becomes **`admin`** (created if the site has none). Every password is `password`; sessions and application passwords are removed
   - comment authors anonymized, admin email replaced
   - Gravity Forms entries emptied
   - the site's `scrub` settings applied
   - Perimetre Core's revalidation webhooks switched off
   - cache plugins deactivated (WP Rocket, Breeze, Object Cache Pro, Redis Object Cache, LiteSpeed Cache, W3 Total Cache and the like): nothing needs caching locally, and a stale cache hides your changes
4. Replaces the URL of the host WordPress runs on with the local one. On a headless site the home URL is the frontend's and is left as it is.
5. Runs the site's `.ddev/perimetre-post-pull.sh`, if there is one.
6. Copies the plugins git doesn't track from the server. Each one the server has becomes an exact copy of it: local files it doesn't have are deleted (the pull lists them), so files a plugin update removed can't linger and break the new version. Tracked ones are never touched, nor are plugins that exist only locally, such as one someone is writing. Must-use plugins aren't copied (on WP Engine they're the host's own).

   Themes aren't copied: we work in themes git tracks, and the others are WordPress's defaults or parent themes, which come from wordpress.org or a plugin and are updated on each environment that way. When a tracked theme is a child theme (`Template:` in its `style.css`) and its parent is missing locally, the pull installs the parent from wordpress.org at the server's version, or says it's missing if wordpress.org doesn't have it.
7. Points missing media at the environment just pulled (see below).

If anything fails after the import, the imported tables are dropped: a pulled database is never left unscrubbed.

**Scrubbing on a site.** The defaults in step 3 cover WordPress itself and Gravity Forms. Each site adds what its own plugins store, in `.ddev/perimetre.yaml`: tables holding personal data (logs with IP addresses, form or search entries, subscribers) in `scrub.empty_tables`, and options holding secrets (API keys, tokens) in `scrub.delete_options`, with a comment saying which plugin each comes from. To find them, look through the pulled database's non-core tables and the plugins' settings. Anything else goes in `.ddev/perimetre-post-pull.sh`.

**The table prefix must match.** The imported tables keep the server's prefix, so your `wp-config.php` must read the same one. If it doesn't, the pull stops before changing anything and says which prefix to set (`$table_prefix` in `wp-config.php`, or `DB_PREFIX` if the site's config reads it). It's fixed once.

**Nothing starts WordPress on the server.** The pull and the backup only use WP-CLI commands that stop at `wp-config.php` (`db export`, `db query`, `config get`, `core version`; not `db prefix`, which starts WordPress). Loading WordPress there runs the site's plugins, and an object cache plugin can flush production's cache: Object Cache Pro did on stelpro.com. Keep it that way when changing the scripts, and avoid WordPress-loading `wp` commands by hand on production with these users. The local prefix checks use `wp config get table_prefix` too: `wp db prefix` fails on an empty local database, which a fresh clone or a renamed project starts with.

**Remote commands go on stdin.** The scripts send each command to the server's `bash -s` on stdin, never as SSH arguments: WP Engine's SSH gateway parses arguments one extra time, which strips quotes and backslashes. Keep it that way, one line per command.

## Updates

The add-on updates itself. Before each `ddev pull`, `ddev pull-uploads` and `ddev backup`, it checks for a newer release (or the site's `addon_version`, if set). When there is one, it installs it, prints that release's notes, and stops: run `ddev restart`, then the command again, and the new version runs from there. The update changes the add-on's files in `.ddev/`; committing them, on their own, is up to you. If the check can't reach GitHub, the pull goes on with the installed version. An add-on installed from a folder or a branch (`ddev add-on get /path/to/ddev-perimetre`) is never updated.

Sites on v0.3.0 or earlier don't have the self-update yet: update them once with `ddev add-on update`.

## Your own settings: `.ddev/perimetre/local.yaml`

Optional, per developer, ignored by git. It's merged over the site's `.ddev/perimetre.yaml`, so it can change any environment for you alone (another server, path or username) and holds your media choices:

```yaml
environments:
  staging:
    host: 203.0.113.20                                      # pull "staging" from somewhere else
    path: /home/123456.cloudwaysapps.com/uvwxyzabcd/public_html
    user: jdoe-flexdeco-staging                             # instead of the name built from your git email
  dev:
    media_auth: flexdecodev:the-password                    # dev is behind a password: see Media
media:
  source: https://www.flexdeco.com   # see Media
  keep: true
```

## Media

Uploads aren't copied by `ddev pull`. A file that exists locally is served locally; one that doesn't is fetched by DDEV's nginx from the live site (a proxy, so the browser and headless frontends only ever see the local site).

Each developer chooses for themselves, under `media` in `.ddev/perimetre/local.yaml` (apply a change with `ddev restart`):

- `source`: fetch from this site instead of the environment last pulled; `off` to stop fetching
- `keep: true`: also save each fetched file in `wp-content/uploads`

**An environment behind a password.** WP Engine can protect an environment (often dev or staging) with a username and password, and the proxy then gets `401` for every file. Put that environment's credentials in your own `local.yaml` as `environments.<env>.media_auth: user:password`; they come from the User Portal. The proxy sends them when media comes from that environment after a pull (not to a `media.source` you set yourself). They stay in `local.yaml`, which git ignores, and in the container's generated nginx rules; never put them in the site's `.ddev/perimetre.yaml`.

For the whole uploads folder: `ddev pull-uploads` (prod), `ddev pull-uploads staging` or `ddev pull-uploads dev`. Nothing local is deleted.

## Pushing

For a server that isn't live yet: setting it up, and the pushes before launch. Once people edit content on a server, it's the source of truth, and a push overwrites their work.

```bash
ddev push-to staging --dry-run   # what it would do, nothing written
ddev push-to staging             # db, code and uploads
ddev push-to dev db              # only the database
```

It asks two things first: whether to back up the server (`ddev backup <env>`, the default), then the environment's name, typed out. Anything else stops it.

- **db:** the local database replaces the server's; tables that exist only on the server are kept. Then, on the server, the local host is replaced by the server's (only that host: on a headless site the home URL is the frontend's), and the cache is flushed. Your `wp-config.php` and the server's must read the same table prefix; if they don't, the push stops before changing anything.
- **code:** each plugin git doesn't track becomes an exact copy of yours on the server (files inside it that you don't have are deleted). Plugins git tracks (the deploy's), plugins that exist only on the server, must-use plugins and themes aren't touched.
- **uploads:** copied up; nothing on the server is deleted.

A database that came from a pull carries its scrub: users at `@example.test` with the password `password`, webhooks off, cache plugins off, the site's secret options deleted. The push locks those accounts on the server (an unusable password; a password reset gets people back in), since a site that isn't live is often still public. Afterwards, set Perimetre Core's webhooks for that environment, re-enter any secret options, reactivate its cache plugins, and purge the host's page cache if it has one.

Unlike the pull and the backup, the push starts WordPress on the server (the URL replacement, the cache flush): it's replacing everything there anyway.

## Backups

```bash
ddev backup staging              # the database and the plugins git doesn't track
ddev backup prod db              # only the database
ddev backup dev db code uploads  # everything, uploads included
```

Downloads what a server has into its own folder, `.ddev/perimetre/backups/<env>-<date>-<time>/`, ignored by git. Nothing local changes: no import, no snapshot. Uploads are only included when named, because of their size. On the server it's read-only, with the same commands as the pull.

The folder holds `db.sql.gz`, the files under their `wp-content/` paths, and `backup.env` (the environment, its URL, WordPress version and table prefix). Delete a backup by deleting its folder.

## The local guard

`.ddev/php/perimetre.ini` loads `.ddev/perimetre/guard.php` before every PHP request, web and WP-CLI. **Outgoing HTTP from WordPress is blocked** (`WP_HTTP_BLOCK_EXTERNAL`), except `*.wordpress.org` and `allowed_hosts`. If the site's `wp-config.php` defines these constants too, PHP warns that they're already defined. Plugins that make their own connections without WordPress's HTTP functions (Sentry's SDK, for one) aren't covered: leave their keys out of local config.

Email already goes to DDEV's Mailpit.

## Limits

- Cloudways and WP Engine, or any host with SSH, WP-CLI and rsync. Nothing else is handled.
- DDEV's own `ddev push` isn't supported: pushing is `ddev push-to`, for servers that aren't live.
- Only the host WordPress runs on is replaced. Sites with several domains (one per language, for example) handle the others in their post-pull hook.

## Developing the add-on

Test a change on a site with `ddev add-on get /path/to/ddev-perimetre`. Tests: `bats tests/test.bats` (needs bats-core, bats-assert, bats-file, bats-support). Release by creating a GitHub release (tag `vX.Y.Z`): sites pick it up on their next pull, which shows the release notes, so write them for the developers reading them there.
