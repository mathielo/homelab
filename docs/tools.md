# Tools

More like "services", but using namespace `tools` to not conflict with k8s names. This namespace hosts miscellaneous tools and services for end-users.

## Services

| Service | URL                      | Port | Purpose                              |
| ------- | ------------------------ | ---- | ------------------------------------ |
| SearXNG | `https://srx.m6o.dev`    | 8080 | Privacy-respecting metasearch engine |
| Immich  | `https://photos.m6o.dev` | 2283 | Photo and video library              |

## SearXNG

Single pod: the `searxng` container plus an `init-settings` initContainer.

- `settings.yml` ships as a ConfigMap with a `__SECRET_KEY__` placeholder. The
  initContainer copies it into a writable emptyDir and `sed`-replaces the
  placeholder with `$SEARXNG_SECRET` (from sops) before the app reads it — so no
  secret ever lands in the ConfigMap.
- The image runs as uid/gid `977`; `fsGroup: 977` makes the emptyDir writable. The
  startup `"/etc/searxng" is not owned by searxng:searxng` line is a cosmetic
  warning.
- **No Valkey.** Its only role is the limiter / bot-protection, which only matters
  for public instances. JSON output is disabled (`search.formats: [html]`); add
  `json` if a local-AI/RAG backend ever needs it (a `format=json` request returns
  403 until then).

## Immich

Two pods, both pinned to k3s-node-01:

- **`immich`** — the server, with Postgres and Valkey as native sidecars and a
  `wait-for-db` initContainer.
- **`immich-machine-learning`** — smart search and face recognition on CPU, reached by
  the server at `http://immich-machine-learning:3003`.

Every container runs as uid/gid `1000`, as upstream's `docker-compose.rootless.yml`
does.

| Data                                                   | Where                                         | Backup             |
| ------------------------------------------------------ | --------------------------------------------- | ------------------ |
| Originals, thumbnails, encoded video, nightly DB dumps | `Photos` NAS share → `photos-data` at `/data` | none on-cluster    |
| Postgres cluster                                       | `immich-db-lh` (Longhorn)                     | Longhorn recurring |
| Model cache                                            | `immich-ml-cache-lh` (`longhorn-no-bkp`)      | none (refetched)   |

Immich writes its own database dump to `/data/backups` every night, so the `Photos`
share alone holds everything needed for a restore.

### NAS share

Share `Photos` on UNAS-4, exported to the three k3s nodes at `/var/nfs/shared/Photos`.
The NAS UI is not IaC-managed, so the share is created by hand. The export is
`all_squash` with `anonuid=977,anongid=988` and the share root is `988:988` mode `770`,
so Immich creates its folder tree itself — no `mkdir`/`chown` on the NAS.

### Postgres

`ghcr.io/immich-app/postgres` is Immich's build of Postgres with the VectorChord and
pgvector extensions. The volume is mounted at `/var/lib/postgresql`; the cluster lives
in `<major>/docker` below it. The entrypoint refuses to start on NFS.

A Postgres major bump arrives as a Renovate major (dashboard approval) with the plain
tag, which on its own refuses to start next to the old cluster. It goes through the
image's `-upgrade` variant instead, which runs `pg_upgrade` on start:

1. Set the tag to the new major's `-upgrade` variant (e.g.
   `20-vectorchord<x.y.z>-pgvector<x.y.z>-upgrade`) and let Argo sync. The old cluster
   is kept beside the new one in a `.bak` folder, so the volume needs room for a second
   copy of the database.

2. Once Immich is up on the new major, set the tag to the same version without
   `-upgrade`.

3. Delete the `.bak` folder from the volume.

### Secret

`k3s/apps/tools/immich/values.sops.yaml`:

```yaml
app-template:
  secrets:
    immich:
      stringData:
        DB_PASSWORD: <openssl rand -hex 24>
```
