# kamal-replication-demo

A deliberately tiny Rails 8 app whose only job is to **prove that a PostgreSQL
primary/standby pair set up with Kamal actually works**, in both shapes described in
these two posts:

1. [How to set up a PostgreSQL primary-replica with Kamal and Rails](https://guillaumebriday.fr/how-to-set-up-a-postgresql-primary-replica-with-kamal-and-rails) → the `solo` destination
2. [How to deploy Rails globally with Kamal and PostgreSQL replication](https://guillaumebriday.fr/how-to-deploy-rails-globally-with-kamal-and-postgresql-replication) → the `eu` + `us` destinations

The `solo` destination runs live at
**https://kamal-replication-demo.guillaumebriday.fr**.

PostgreSQL only. No Devise, no Solid Queue/Cache/Cable, no background jobs. One model,
one controller, one page. The only JavaScript is Turbo, served over importmap: no
bundler, no node, nothing to build.

The page has a Turbo Frame that refreshes itself once a second, so the whole demo
happens without a single page reload — you write a ping and watch it cross to the
standby. It tells you, on every poll:

- which region served it (`APP_REGION`)
- the **IP and port of the PostgreSQL behind each Active Record role**, so you can
  see with your own eyes that `writing` and `reading` are two different machines
- whether the reading side is a standby (`pg_is_in_recovery()`) and how far behind
- what the primary thinks of its standbys (`pg_stat_replication`)
- whether your session is currently pinned to the primary by the `DatabaseSelector`,
  and for how long

Plus two things you can trigger:

- **Write a ping** → submits over Turbo, goes to the primary, and shows up in the live
  panel on the standby a few milliseconds later
- **`/accidental-write`** → writes during a `GET`, which is what Devise's `trackable`,
  counter caches and analytics gems do. It raises `ActiveRecord::ReadOnlyError`,
  exactly as it will in your real app.

Turbo has no built-in polling, so `app/javascript/application.js` is six lines that
reload the frame on an interval while the tab is visible. The frame's endpoint is
`GET /live`, which goes through the `DatabaseSelector` like any other read.

And two health endpoints, because the difference matters:

| Path      | Answers                                    | Who should poll it     |
| --------- | ------------------------------------------ | ---------------------- |
| `/up`     | did the app boot?                          | kamal-proxy            |
| `/health` | is the standby caught up? (503 past 30s)   | your geo load balancer |

Pointing `proxy.healthcheck.path` at `/health` would make a lagging standby fail
your deploys. Don't.

⚠️ One trap worth knowing, because this app hit it on the first run:
`now() - pg_last_xact_replay_timestamp()` **is not replication lag**. It is the age of
the last transaction the standby replayed, so on an idle database it grows without
bound and a perfectly healthy region starts answering 503 after 30 quiet seconds. A
standby that has replayed everything it received has
`pg_last_wal_receive_lsn() = pg_last_wal_replay_lsn()`; only when that fails does the
timestamp mean anything. See `LAG_SQL` in `app/models/replication.rb`.

## Toolchain

Ruby comes from [mise](https://mise.jdx.dev), pinned in `.tool-versions`. The image
builds against the same version: `config/deploy.yml` passes `.ruby-version` to the
Dockerfile's `RUBY_VERSION` arg, so the two cannot drift.

```bash
mise install
bundle install
```

## Verify the Rails half on your laptop first

`compose.yml` runs a real primary and a real streaming standby locally, bootstrapped
with the same `pg_basebackup` invocation you'll run on a server. Do this before
spending money — every `ActiveRecord::ReadOnlyError` you're going to hit is already
reproducible here.

```bash
docker compose up -d          # primary on 5433, standby on 5434
bin/rails db:migrate          # runs against the primary only (replica: true skips it)
bin/rails server
```

Open http://localhost:3000. You should see `writing` on `:5433` as primary and
`reading` on `:5434` as standby, with a lag in milliseconds.

Things worth trying, in order:

1. Write a ping. Without touching the page, the live panel switches to the **writing**
   role: the session is pinned to the primary for 5 seconds. That is `delay` doing
   its job.
2. Keep watching. The panel flips back to **reading** on `:5434` on its own, and the
   ping you just wrote is still there — it crossed the replication link.
3. Click the accidental write link. `ActiveRecord::ReadOnlyError`, **even while you
   are pinned to the primary**: the middleware sets `prevent_writes: true` on both
   roles for a `GET`, so being on the primary buys you nothing. Every write hiding in
   a `GET` request in your real app fails exactly like this.
4. `docker compose stop replica`. The reading card goes red on the next poll, and
   `/health` starts failing. That is what your load balancer would act on.

Tear it down with `docker compose down -v` (the `-v` matters, otherwise the standby
keeps its old base backup).

## Deploying it for real

### Servers

| Step                 | Hosts                                                  |
| -------------------- | ------------------------------------------------------ |
| `solo` (post 1)      | 3 in one region: web, primary, standby                 |
| `eu` + `us` (post 2) | keep 2 of the EU ones, replace the third with a US one |

You can do post 1 on two hosts by putting web next to the primary. You cannot do it
on one: the entire point is two machines that fail independently.

Streaming replication means opening port `5432` between machines, and that must
never happen on a public interface. Every accessory publishes its port on a private
address only (`port: "172.16.0.3:5432:5432"`, never `"5432:5432"`), so the database
hosts need a private network between them.

**`solo` runs on Scaleway**: three `DEV1-S` in `fr-par-1`, attached to a Scaleway
Private Network (`172.16.0.0/22`). Kamal SSHes in over the public IPs, PostgreSQL only
listens on the private ones, and an instance security group only lets `22`, `80` and
`443` in. A Private Network stays inside one region, though.

**`eu` + `us` need a Tailscale tailnet** for that reason: no provider's private
network reaches across an ocean. Those destinations use tailnet addresses
(`100.64.0.0/10`); replace them with yours.

Either way, my Ansible playbook sets up the hosts for Kamal (Docker, ufw, fail2ban,
swap): [kamal-ansible-manager](https://github.com/guillaumebriday/kamal-ansible-manager).

### Secrets

The image goes to the Scaleway Container Registry (`rg.fr-par.scw.cloud`), whose
username is literally `nologin` and whose password is a Scaleway API secret key.
`.kamal/secrets-common` reads it from your `scw` CLI config, so a logged-in `scw` is
all it takes. Using another registry means changing `image` and `registry` in
`config/deploy.yml`.

The two PostgreSQL passwords are read from files in your home directory. Create them,
or swap the `$(cat ...)` for your password manager:

```bash
openssl rand -hex 24 > ~/.replication-demo-db-password
openssl rand -hex 24 > ~/.replication-demo-replicator-password
```

⚠️ Kamal parses each `.kamal/secrets*` file **on its own**: a variable defined in
`secrets-common` is empty in `secrets.<destination>`. That's why the database URLs
read the password file again instead of using `$POSTGRES_PASSWORD`. Get it wrong and
the app boots fine, `/up` is green, and every page fails with
`fe_sendauth: no password supplied`.

`config/master.key` is not in the repo. If you don't have it, delete
`config/credentials.yml.enc` and run `EDITOR=true bin/rails credentials:edit` to get a
new pair: the app only needs `secret_key_base` from it.

Then edit the IPs in `config/deploy.*.yml`, `.kamal/secrets.*` and
`config/postgres/pg_hba.conf`.

### 1. Boot the primary and create the replication role

```bash
kamal accessory boot db -d solo          # or -d eu

kamal accessory exec db --reuse -d solo \
  "psql -U replication_demo -d replication_demo_production \
   -c \"CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '$(cat ~/.replication-demo-replicator-password)'\""
```

### 2. Bootstrap the standby by hand, before Kamal touches it

A standby is **not** an empty PostgreSQL that catches up. It starts from a byte-for-byte
copy of the primary's data directory, so this happens once, manually, on the standby host.

⚠️ **The destination path is `$PWD/<service>-<accessory>/data`, and the accessory name
is not always `db`.** Kamal does *not* put the destination in that path, but it does
put the accessory name in it:

| Destination | Accessory    | Path on the standby host                  |
| ----------- | ------------ | ----------------------------------------- |
| `solo`      | `db_replica` | `/root/replication-demo-db_replica/data`  |
| `us`        | `db`         | `/root/replication-demo-db/data`          |

Get it wrong and the container boots on an empty directory with no `POSTGRES_USER`
and dies on *"Database is uninitialized and superuser password is not specified"*.

```bash
ssh root@163.172.176.218     # the solo standby (public IP); use 100.64.0.20 for -d us

mkdir -p /root/replication-demo-db_replica/data

docker run --rm \
  -v /root/replication-demo-db_replica/data:/var/lib/postgresql \
  postgres:19 \
  pg_basebackup \
    -d "postgresql://replicator:THE-REPLICATOR-PASSWORD@172.16.0.3:5432/postgres" \
    -D /var/lib/postgresql/19/docker \
    -Fp -Xs -P -R -C -S replica_1

# pg_basebackup ran as root, so hand the directory to postgres (uid 999) or it refuses to start
chown -R 999:999 /root/replication-demo-db_replica/data
chmod 0750 /root/replication-demo-db_replica/data/19/docker
```

For `-d us`, connect `pg_basebackup` to the primary's tailnet address (`100.64.0.10`)
and give the slot its own name (`-S replica_us`). The slot matters even more across
an ocean: without it the primary recycles WAL the standby still needs, and
re-bootstrapping across the Atlantic is not a five minute operation.

⚠️ The flip side: **a standby that stays down forever will fill the primary's disk.**
Drop the slot with `SELECT pg_drop_replication_slot('replica_1')` if you decommission one.

### 3. Boot the standby, deploy, migrate

```bash
kamal accessory boot db_replica -d solo    # -d us: kamal accessory boot db -d us

kamal setup -d solo                        # first time; kamal deploy -d solo after that
kamal app exec -d solo --reuse "bin/rails db:migrate"
```

For the two-region setup, order matters, and migrations run from the primary region
only — the entrypoint's `db:prepare` is deleted in this repo precisely so web
containers on two continents can't race each other to run the same migration:

```bash
kamal setup -d eu
kamal app exec -d eu --reuse "bin/rails db:migrate"
kamal deploy -d eu
kamal deploy -d us
```

### 4. Check it from the outside

```bash
kamal streaming -d solo   # pg_stat_replication on the primary: one row, state=streaming
kamal lag -d solo         # on the standby: pg_is_in_recovery() = t, lag in ms
```

Then open the web host in a browser. **Write down the lag you see under real
traffic** — that number is what `DATABASE_SELECTOR_DELAY` has to be comfortably
larger than. It is `5` for `solo` and `10` for `eu`/`us` in this repo; Rails' own
default of 2 seconds assumes a standby in the same rack.

For the two-region setup, load `eu` and `us` side by side. Same `PRIMARY_URL`,
different `REPLICA_URL`, and a ping written on one side shows up on the other. That
is the whole architecture.

## What this repo deliberately does not do

- **No Solid Queue / Cache / Cable.** Post 2 splits them (queue in the primary
  region, cache and cable region-local) and that split is right, but it triples the
  accessory count and none of it is needed to verify replication itself.
- **No geo load balancer.** Open `eu` and `us` by IP. Cloudflare Load Balancing or
  Route 53 latency records go in front of this; so does "just give people
  `eu.` and `us.` hostnames", which is genuinely the right answer for a lot of apps.
- **No automatic failover.** Promotion is `SELECT pg_promote()` on the standby, then
  repoint `DATABASE_*_URL` and redeploy. Automating it means Patroni or repmgr plus a
  consensus store, which is a different level of commitment.
