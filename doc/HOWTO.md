# HOWTO

## How to Restore the Robynbase DB locally

This command restores the dev database using the given SQL dump.

The dev database is dropped and recreated, so make sure the dump also recreates the schema.

```
./utilities/restore_dev_from_dump.sh <MYSQL dump file>
```

Note: if this is production dump, you need to remove the CREATE DATABASE statement at the beginning

## Create backup of local db

This command writes a backup of the dev database (robyn_dev) to a backup database (robyn_dev_backup), which it creates from scratch.

```
./utilities/create_backup.sh 
```

## Import a venue location CSV file

Imports location information from a CSV file:

1. Subcity
2. Street Address (1 and 2)
3. Latitude
4. Longitude 

It'll ignore rows that don't have a longitude/latitude.

The command below must be run from the `imports` directory.

```
RAILS_ENV=development ruby import_venue_locations.rb <CSV FILE> [--csv <CSV DUMP DIRECTORY>] [-p]
```

## Use the staging server

There's no permanent staging server. `bin/staging` creates one from production's latest Linode backup and deletes it when you're done. It costs about $0.02 an hour until it's deleted, even while it's powered off.

```
bin/staging up        # create it (can take from a few minutes to a few hours)
bin/staging status    # address, running time and cost so far, and any other servers
bin/staging down      # delete the server and everything on it (can take 10 minutes or so)
```

`up` shows the price and asks you to confirm before it creates anything. Later, it asks for your password on the server twice. When it finishes, the site is at https://staging.askingtree.com. The browser asks for a staging login first; after that, use the app as usual. Every page has a "STAGING" badge in the corner and `[STAGING]` in its title, which Apache adds. The code and data are as old as the backup, so deploy your branch next:

```
bundle exec cap staging deploy
```

Deploys don't run migrations. If the branch has any, run them on the server:

```
ssh -o HostKeyAlias=66.228.36.37 ramseys@staging.askingtree.com
cd /var/www/robynbase/current
RAILS_ENV=production bundle exec rails db:migrate
```

If `up` fails partway, the server may still exist, and it costs money until you delete it. Run `bin/staging down`, then try again.

If Linode rejects the API token, it has probably expired. Create a new one and run `linode-cli configure --token`. `down` can't delete anything until then, so if you're in a hurry, delete the server in [Cloud Manager](https://cloud.linode.com/linodes).

If your Mac can't find `staging.askingtree.com` yet, get the address from `bin/staging status` and deploy with `STAGING_HOST=<address> bundle exec cap staging deploy`.

### One-time setup

- `brew install linode-cli`, then `linode-cli configure --token`, with a token that can only access Linodes, Firewalls and Domains.
- In Linode, a firewall called `robynbase-staging`, used by nothing else, and a DNS zone for `staging.askingtree.com`.
- At the domain registrar, NS records that delegate `staging.askingtree.com` to Linode's name servers.
- In `~/.config/robynbase-staging/` (never in this repo):
    - `htpasswd`: the staging logins. Add one with `htpasswd -B <file> <name>`.
    - `files-to-delete`: files to remove from the copy, one full path per line.

## Diagnose a Passenger error after a deploy

A Passenger error page right after a deploy usually means the app failed to boot. Production's address is in `config/deploy/production.rb`; for staging, run `bin/staging status`.

### 1. Reproduce the boot outside Passenger

This is the fastest way to get the full stack trace:

```
cd /var/www/robynbase/current
RAILS_ENV=production bundle exec rails runner 'Rails.application.eager_load!; puts :ok'
```

If it fails, the trace shows the cause. If it prints `ok`, the app boots and the problem is in how Passenger starts it (see step 3).

### 2. Find the error in the log

`config/environments/production.rb` logs to standard output, so Rails errors go to Passenger's or the web server's log, not `log/production.log`. In production the error page only shows an Error ID, so search the log for that ID.

```
# find where Passenger logs (if this isn't set, it logs to the web server's error log)
grep -ri -e passenger_log_file -e PassengerLogFile /etc/nginx /etc/apache2 2>/dev/null

sudo tail -200 /var/log/nginx/error.log      # or /var/log/apache2/error.log
sudo grep -A40 '<ERROR_ID>' /var/log/nginx/error.log
```

### 3. Common causes

- **Wrong Ruby.** Capistrano uses the rvm Ruby set in `config/deploy.rb` (`rvm1_ruby_version`), but Passenger uses whatever `passenger_ruby` (nginx) or `PassengerRuby` (Apache) points to. Compare `grep -ri passenger_ruby /etc/nginx /etc/apache2` with `rvm <version> do which ruby`.
- **Bundler version.** Check that the version under `BUNDLED WITH` in `Gemfile.lock` is installed for that Ruby (`gem list bundler`).
- **Gem incompatibility that only shows up in production.** Production boots with precompiled assets, so code that reads the Sprockets manifest runs only there. For example, json 3.x dropped the `create_additions:` option that sprockets < 4.3 passes, which crashed staging at boot but not locally.
- **File name case.** Production eager-loads on a case-sensitive file system, so a file name that doesn't match what Zeitwerk expects fails there even though `bin/rails zeitwerk:check` passes on macOS.
- **Credentials.** Check that `shared/config/master.key` on the server matches the repo's `config/credentials.yml.enc`.
- **Old Passenger.** Check `passenger -v`; old Passenger releases may not support the current Ruby or Rails.
