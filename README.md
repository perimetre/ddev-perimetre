[![tests](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml?query=branch%3Amain)

# ddev-perimetre

Périmètre's DDEV add-on for WordPress sites. It holds the DDEV tooling that's the same on every site; each site keeps only its own settings.

Today it provides:

- `ddev pull prod|staging`: a scrubbed copy of a site's database, plus the plugins and themes the repo doesn't track
- media without copying it: uploads missing locally are fetched from the live site
- `ddev pull-uploads prod|staging`: a full copy of the uploads, when a developer wants one
- a local guard, so the copy can't act on the outside world

## Install on a site

```bash
ddev add-on get perimetre/ddev-perimetre
ddev restart
```

Then add the site's settings in `.ddev/perimetre.yaml` (below) and commit `.ddev/` (the add-on's files and the settings; DDEV's own `.ddev/.gitignore` and the add-on's keep out what's generated or per machine). Update later with `ddev add-on update` and commit the result. New sites get all of this from the `wp-project-setup` skill.

## Site settings: `.ddev/perimetre.yaml`

Committed, the same for every developer. Nothing about a developer goes here.

| Key | What it is |
|---|---|
| `project` | Short project slug, used in SSH usernames |
| `environments.<prod\|staging>.host` | The Cloudways server's address |
| `environments.<prod\|staging>.path` | WordPress's folder on the server, as the app user sees it |
| `environments.<prod\|staging>.media_url` | Optional: where missing uploads come from after pulling this environment. Default: the environment's own site URL. Set it when that environment doesn't keep every file, for example staging pointing to prod |
| `scrub.delete_options` | Options holding secrets (API keys, tokens), deleted after import |
| `scrub.empty_tables` | Tables with personal data (plugin tables, with prefix), emptied after import |
| `allowed_hosts` | Hosts WordPress may still call locally, on top of `*.wordpress.org` |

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
scrub:
  delete_options: []
  empty_tables: []
allowed_hosts: []
```

An optional `.ddev/perimetre-post-pull.sh`, also the site's own, runs in the web container after every import, for anything only that site needs.

## Pulling

```bash
ddev pull prod      # or: ddev pull staging
```

Each developer needs a Cloudways app user named `<user part of their git email>-<project>-<env>` (for example `yproulx-flexdeco-prod`), with their SSH key on it. The pull builds that name from `git config user.email`. The SSH steps run on your machine with your own SSH setup.

What a pull does:

1. Exports the database over SSH and imports it locally.
2. Makes local WordPress core match the server's version: downloads it if it's missing, replaces it if it differs (`wp-content` is never touched).
3. Scrubs it, every time:
   - users anonymized and named after their role and ID (`editor10`, `editor10@example.test`); the lowest-ID administrator becomes **`admin`** (created if the site has none). Every password is `password`; sessions and application passwords are removed
   - comment authors anonymized, admin email replaced
   - Gravity Forms entries emptied
   - the site's `scrub` settings applied
   - Perimetre Core's revalidation webhooks switched off
4. Replaces the URL of the host WordPress runs on with the local one. On a headless site the home URL is the frontend's and is left as it is.
5. Runs the site's `.ddev/perimetre-post-pull.sh`, if there is one.
6. Copies the plugins and themes git doesn't track from the server. Tracked ones are never overwritten, and nothing local is deleted.
7. Points missing media at the environment just pulled (see below).

If anything fails after the import, the imported tables are dropped: a pulled database is never left unscrubbed.

**Scrubbing on a site.** The defaults in step 3 cover WordPress itself and Gravity Forms. Each site adds what its own plugins store, in `.ddev/perimetre.yaml`: tables holding personal data (logs with IP addresses, form or search entries, subscribers) in `scrub.empty_tables`, and options holding secrets (API keys, tokens) in `scrub.delete_options`, with a comment saying which plugin each comes from. To find them, look through the pulled database's non-core tables and the plugins' settings. Anything else goes in `.ddev/perimetre-post-pull.sh`.

**Nothing starts WordPress on the server.** The pull only uses WP-CLI commands that stop at `wp-config.php` (`db`, `config`, `core version`). Loading WordPress there runs the site's plugins, and an object cache plugin can flush production's cache: Object Cache Pro did on stelpro.com. Keep it that way when changing the scripts, and avoid WordPress-loading `wp` commands by hand on production with these users.

## Your own settings: `.ddev/perimetre/local.yaml`

Optional, per developer, ignored by git. It's merged over the site's `.ddev/perimetre.yaml`, so it can change any environment for you alone (another server, path or username) and holds your media choices:

```yaml
environments:
  staging:
    host: 203.0.113.20                                      # pull "staging" from somewhere else
    path: /home/123456.cloudwaysapps.com/uvwxyzabcd/public_html
    user: jdoe-flexdeco-staging                             # instead of the name built from your git email
media:
  source: https://www.flexdeco.com   # see Media
  keep: true
```

`PERIMETRE_SSH_USER` in your shell also overrides the username, for every environment.

## Media

Uploads aren't copied by `ddev pull`. A file that exists locally is served locally; one that doesn't is fetched by DDEV's nginx from the live site (a proxy, so the browser and headless frontends only ever see the local site).

Each developer chooses for themselves, under `media` in `.ddev/perimetre/local.yaml` (apply a change with `ddev restart`):

- `source`: fetch from this site instead of the environment last pulled; `off` to stop fetching
- `keep: true`: also save each fetched file in `wp-content/uploads`

For the whole uploads folder: `ddev pull-uploads` (prod) or `ddev pull-uploads staging`. Nothing local is deleted.

## The local guard

`.ddev/php/perimetre.ini` loads `.ddev/perimetre/guard.php` before every PHP request, web and WP-CLI. **Outgoing HTTP from WordPress is blocked** (`WP_HTTP_BLOCK_EXTERNAL`), except `*.wordpress.org` and `allowed_hosts`. If the site's `wp-config.php` defines these constants too, PHP warns that they're already defined. Plugins that make their own connections without WordPress's HTTP functions (Sentry's SDK, for one) aren't covered: leave their keys out of local config.

Email already goes to DDEV's Mailpit.

## Limits

- Cloudways, or any host with SSH and WP-CLI. Nothing else is handled.
- No push: `ddev push` isn't supported.
- Only the host WordPress runs on is replaced. Sites with several domains (one per language, for example) handle the others in their post-pull hook.

## Developing the add-on

Test a change on a site with `ddev add-on get /path/to/ddev-perimetre`. Tests: `bats tests/test.bats` (needs bats-core, bats-assert, bats-file, bats-support). Release by creating a GitHub release; sites update with `ddev add-on update`.
