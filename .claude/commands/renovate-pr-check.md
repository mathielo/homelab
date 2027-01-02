---
description: Overview of the open Renovate PRs — which are safe to merge as-is, which need prep work and how much — then offers to merge the safe ones (`--merge` merges them without asking)
argument-hint: "[--merge] [focus]"
allowed-tools: Bash(gh pr list:*), Bash(gh pr view:*), Bash(gh pr diff:*), Bash(gh pr checks:*), Bash(gh issue view:*), Bash(gh issue list:*), Bash(gh release list:*), Bash(gh release view:*), Bash(docker buildx imagetools inspect:*), Bash(kubectl get:*), Bash(kubectl logs:*), Bash(git status:*), Bash(git log:*), Bash(jq:*), Bash(grep:*), Bash(sed:*), Bash(head:*), Bash(tail:*), Bash(cut:*), Bash(sort:*), Read
---

Triage every open Renovate PR and report in the **Output** format. This is an overview:
investigate enough to be sure of each verdict, but report only the verdict. The user takes
the PRs that need work one by one afterwards.

Read-only until the user approves the merges: no merging, no commits, no edits to a PR
branch, no changes to the cluster.

`--merge` in the arguments approves in advance every PR whose verdict is a bare **Safe to
merge**: go straight to **After approval** for those once the report is out. A verdict
that names a follow-up step (a playbook, the ytdl-sub image tag) needs the user anyway, so it
stays in the closing offer; merging it alone would leave git ahead of the live version.

## 1. Collect

Open Renovate PRs (**X**). The author filter keeps everyone else's PRs out:

```
gh pr list --author app/renovate --state open --limit 100 \
  --json number,title,url,headRefName,mergeable,labels,files
```

Upgrades without an open PR (**Y**), from the Dependency Dashboard:

```
gh issue view 1 --json body --jq .body | sed '/^## Detected Dependencies/,$d' \
  | grep -E '^## |<!-- [a-zA-Z]+-branch=' | grep -v '<!-- rebase-branch='
```

Y is the number of checkbox lines left, not counting any whose branch is already in the PR
list. `rebase-branch` marks an open PR; every other marker (`unschedule-`, `approve-`,
`unlimit-`, `retry-`, `recreate-`) is an upgrade waiting for one. `recreate-` entries sit
behind a PR that was closed unmerged: they count, and the closed PR's comments say why.

A "failed to look up" warning in the same issue body hides upgrades: Renovate opens no PR
and lists no checkbox for that package. Check its newest tag by hand and count a newer one
in Y. If a sibling image from the same release has a PR, that PR's verdict line names the
missing bump. A lookup that fails on every run needs a `renovate.json5` fix, such as
`overrideDatasource`.

## 2. Assess each PR

Batch the lookups in parallel across PRs.

- **Diff** — `gh pr diff <n>`. A group PR carries several upgrades; assess each one.
- **Release notes for every version in the range**, not only the target. The PR body has
  them but truncates long ones; `gh release view <tag> -R <owner/repo>` has the full text.
  For a Helm chart, cover the chart and the app version it ships. A digest-only bump
  (`main@sha256:…`) has no release: read each digest's
  `org.opencontainers.image.revision` label with `docker buildx imagetools inspect
  <image>@sha256:<d> --format '{{json .Image}}'`, then compare those two commits upstream
  and read its changelog.
- **Our usage** — hold each breaking change, removed or renamed setting and changed
  default against the component's `values.yaml`, templates, docs, and whatever else in the
  repo consumes it. A breaking change we don't touch is not prep work.
- **Upstream deployment files** — release notes skip changes to the reference
  deployment (a new volume, env var or port in `docker-compose*.yml`, chart defaults).
  List the files in the range's compare and read any such diff against our manifests.
  A new mount the code does not read yet is not prep work.
- **Rendered chart** — for a Helm chart, copy the component to a scratch directory once per
  version, leaving out `values.sops.yaml`, then run `helm dependency update` and
  `helm template` on both copies in parallel and diff the output. It shows what the bump
  changes under our values, and whether any pod template changes, which is what restarts pods.
- **Local pins and workarounds** — grep the component's files and docs for comments that
  wait on an upstream fix or hold a version back. A bump that resolves one makes removing
  it an action.
- **Downloads pinned by hash** — a merge restarts the pod, which drops anything it cached
  outside a volume. When a container downloads a file at startup and checks it against a
  hash the PR doesn't update, compare that hash with the file upstream serves now. A
  mismatch is prep work. For SABnzbd's `article-check`, run in the container:
  `cat /secret/script-sha256; curl -fsSL "$(cat /secret/script-url)" | sha256sum`.
- **Migrations** — a one-way database migration needs a way back and the disk space for it.
  List them from the migrations directory's history, since the compare API stops at 300
  files: `gh api "repos/<owner/repo>/commits?path=<migrations dir>&sha=<new tag>&since=<old release date>"`.
  A Longhorn volume in the `default` recurring-job group already has a nightly backup to
  roll back to (`kubectl get volumes.longhorn.io -n longhorn-system <pv> -o jsonpath='{.status.lastBackupAt}'`).
- **Early regressions** — issues opened since the release, with
  `gh issue list -R <owner/repo> --state all --search "created:>=<release date>"`.
  Only reports that match how it runs here count: a Windows installer bug does not block
  a container image.
  When a startup crash might match, run the new image locally with the pod's uid, env and
  memory limit, on throwaway `--tmpfs` volumes, and remove the container afterwards.
- **Mergeability** — `CONFLICTING` or a failing check is prep work.

What a merge does depends on the path:

| Path                                 | Effect of merging                                                                     |
| ------------------------------------ | ------------------------------------------------------------------------------------- |
| `k3s/`                               | ArgoCD deploys it within minutes                                                      |
| `ansible/`                           | Nothing until the playbook that reads the changed file runs                           |
| `k3s/apps/media/ytdl-sub/Dockerfile` | Nothing until `scripts/ytdl-sub-image.sh` runs and its `values.yaml` change is pushed |

A step that follows the merge is not prep work. The PR is still safe, and the verdict line
names the step.

## 3. Verdict

**Safe to merge** means merging the PR exactly as it stands leaves the service working.
When something decisive could not be checked, say so on the verdict line instead of
guessing.

Otherwise list the prep work and score the total effort:

| Effort | Means                                                           |
| ------ | --------------------------------------------------------------- |
| 1–2    | A config line or two                                            |
| 3–4    | Edits across a few files, or a backup to take first             |
| 5–6    | Config migration plus manual steps in the app                   |
| 7–8    | Planned downtime, a data migration, or several services at once |
| 9–10   | A project of its own, with a hard or impossible rollback        |

## Output

Safe PRs first, then by ascending effort. One short line per action, with no release-note
summaries and no account of what was checked.

```
X open Renovate PRs; Y available upgrades
- <title of each available upgrade> (<why it has no PR>)

[#1234 Update dependency zeta to A.B.C](https://github.com/…/pull/1234)
Safe to merge

[#1235 Update Helm release eta to A.B.C](https://github.com/…/pull/1235)
Safe to merge, then run `ansible-playbook -i ansible/inventory.ini ansible/k3s/eta.yaml`

[#1236 Update theta to v2](https://github.com/…/pull/1236)
Required prep work:
- Rename `old_key` to `new_key` in `values.yaml`
- Take a Longhorn backup of its volume
Effort: 3/10
```

The list under the header line appears only when Y is above zero. With no open PRs, the
header and that list are the whole report.

End by offering to merge the safe PRs, naming each one by number and component. PRs that
need prep work are never part of the offer. Under `--merge`, the offer covers only what
is left: the safe PRs with a follow-up step.

## After approval

Merge only the approved PRs, one at a time, with `gh pr merge <n> --squash`. A merge can
put the next PR in conflict; leave that one for Renovate to rebase and say so.

For the `k3s/` ones, watch until the new version is running, then confirm from its logs
that it started cleanly. Not every app has probes, so `Ready` alone proves nothing. Hand
over the command for any playbook; the user runs those.

For ytdl-sub, run `git pull --ff-only` and then `scripts/ytdl-sub-image.sh`, every time its
Dockerfile gets a Renovate bump. That includes a PR the user merged: when the Dockerfile's
`FROM` version is ahead of the tag in `values.yaml`, the image is still to be built. Leave
the `values.yaml` change for the user to commit, and say that it is waiting.

A restart also surfaces faults that were already there: credentials changed while the old
pod stayed connected, a pinned hash on a file it had cached. Before blaming the bump for a
startup error, look up the previous pod's own startup in Loki (selector on its `pod` label)
and report the two cases apart.

Argo picks up a merge on its next poll, so match the running pod's image to the new tag
rather than trusting a rollout that may not have started yet.

A chart bump that leaves the pod templates alone restarts nothing and has no new image to
match. It is live when the Argo app is `Synced` and `Healthy` with `.status.sync.revision`
at the merge commit.
