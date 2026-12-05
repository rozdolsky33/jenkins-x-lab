# Jenkins X v3: Beginner Walkthrough

This guide continues from the kind setup in this repo's [README](../README.md). Read it as a web page at [rozdolsky33.github.io/jenkins-x-lab](https://rozdolsky33.github.io/jenkins-x-lab/). It covers:

1. [How Jenkins X works](#1-how-jenkins-x-works)
2. [Creating a new project (quickstart)](#2-create-a-new-project-quickstart)
3. [Importing an existing project](#3-import-an-existing-project)
4. [What the CI/CD workflow does, step by step](#4-the-cicd-workflow-step-by-step)
5. [Pipeline catalogs and build packs](#5-pipeline-catalogs-and-build-packs)
6. [Staging and production environments](#6-staging-and-production-environments)
7. [Jenkins X conventions](#7-conventions)
8. [Does it make developers faster?](#8-does-jenkins-x-make-developers-faster)
9. [Using Jenkins X with AI coding agents](#9-using-jenkins-x-with-ai-coding-agents)
10. [Team standards for shipping fast and safely](#10-team-standards-for-shipping-fast-and-safely)
11. [Beyond the basics: platforms, administration, extending, MLOps](#11-beyond-the-basics-platforms-administration-and-extending)
12. [Cheat sheet](#12-cheat-sheet)

> **Docs:** `jenkins-x.io/v3/...` currently redirects to `jayex.io/v3/...`. The paths are the same. The command flags below come from those reference pages, checked in December 2026.

---

## 1. How Jenkins X works

Jenkins X is **not** the classic Jenkins server. It runs on Kubernetes and connects four tools through Git:

| Part | What it does |
|---|---|
| **Lighthouse** | Receives webhooks from GitHub or GitLab, runs pipelines, and handles ChatOps (`/approve`, `/retest` …) |
| **Tekton** | Runs every pipeline step as a container in a pod |
| **Git operator + helmfile** | GitOps: what is in Git is what runs in the cluster |
| **jx CLI** | Creates and imports projects, promotes releases, shows pipelines and logs |

Everything is driven by Git. You change the cluster by merging a pull request, never by running `kubectl apply` yourself.

```
                   ┌────────── your app repo ──────────┐
 developer/agent ─▶ │ branch ─▶ PR ─▶ merge to main     │
                   └──────┬───────────────┬─────────────┘
                          │ PR pipeline   │ release pipeline
                          ▼               ▼
                   Preview env      tag v1.4.0 + image + chart
                   (per PR)               │ jx promote --all
                                          ▼
                   ┌──────── cluster GitOps repo ────────┐
                   │ PR "promote myapp to 1.4.0"         │
                   │  staging:    Auto   → auto-merged   │
                   │  production: Manual → you /approve  │
                   └──────────────┬──────────────────────┘
                                  ▼ git operator applies it
                         jx-staging / jx-production
```

There are three kinds of environment:

- **dev**: the `jx` namespace, where Jenkins X itself runs. It is managed by the cluster repo (`$CLUSTER_REPO` in your `.env`).
- **Preview**: a temporary namespace for each pull request. It is deleted after the PR is merged or closed.
- **staging / production**: long-lived namespaces (`jx-staging`, `jx-production`) that receive releases through promotion PRs.

---

## 2. Create a new project (quickstart)

Do this after `make up` and `make logs` show the boot job has finished. If you are on kind, also do the webhook step in the README; without it, GitHub cannot trigger pipelines.

```bash
kubectl config use-context kind-jx
jx project quickstart
```

`jx project quickstart` asks you to:

1. pick a quickstart (Go, Node, Spring Boot, Python and others, from the `jenkins-x-quickstarts` GitHub org)
2. name the app
3. choose the GitHub owner

It then:

- creates the repo on GitHub and pushes the code
- adds a `Dockerfile`, a Helm chart in `charts/<app>/`, and pipelines in `.lighthouse/jenkins-x/`
- opens a PR against the cluster repo to register the app; it waits for that PR by default
- registers the webhook, so the first release pipeline runs

Watch it run:

```bash
jx pipeline activities            # recent pipeline runs and their steps
jx pipeline log                   # pick a run and stream its logs
jx pipeline grid                  # live view in the terminal
```

On kind, the dashboard is at `http://dashboard-jx.127.0.0.1.nip.io:9080`.

---

## 3. Import an existing project

Run this from inside your repo:

```bash
cd ~/code/my-service
jx project import                         # detects the language and picks a "pack"
```

Or import by URL, or import many repos at once:

```bash
jx project import --url https://github.com/<owner>/my-service.git
jx project import --github --org <owner> --all --filter api-   # every repo whose name matches "api-"
```

Useful flags:

| Flag | When to use it |
|---|---|
| `--pack <name>` | Choose the build pack (e.g. `go`, `javascript`, `maven`) when auto-detection picks the wrong one |
| `--no-pack` | You already have your own `Dockerfile` and Helm chart and don't want the defaults added |
| `--dry-run` | See what would change before anything is committed |
| `--no-start` | Import without starting the first pipeline |
| `--batch-mode` / `-b` | Don't ask questions (CI or scripts) |

**Before importing an existing app, check:**

- [ ] The app listens on a port that matches the chart's `service.internalPort` and has a health endpoint. Add `/health` or `/healthz` if it doesn't.
- [ ] If you keep your own `Dockerfile`, it builds with no local state.
- [ ] Tests run headless with one command (`make test`, `npm test`, `go test ./...`).
- [ ] Secrets are not in the repo. Jenkins X uses External Secrets; put secret references in the chart's values.
- [ ] Commit the files the import adds to a branch and **review them like any other code**. They belong to you from now on.

---

## 4. The CI/CD workflow, step by step

Pipelines live in the app repo:

```
.lighthouse/jenkins-x/
  triggers.yaml      # which pipeline runs on which event
  pullrequest.yaml   # runs on every PR
  release.yaml       # runs on every merge to main
```

`triggers.yaml` maps events to pipelines:

```yaml
apiVersion: config.lighthouse.jenkins.io/v1alpha1
kind: TriggerConfig
spec:
  presubmits:            # run on pull requests
  - name: pr
    context: "pr"
    always_run: true
    optional: false
    source: "pullrequest.yaml"
  postsubmits:           # run after merge
  - name: release
    context: "release"
    source: "release.yaml"
    branches:
    - ^main$
    - ^master$
```

The generated `pullrequest.yaml` and `release.yaml` **reuse** shared pipelines from `jenkins-x/jx3-pipeline-catalog` with `uses:` lines, for example `image: uses:jenkins-x/jx3-pipeline-catalog/tasks/go/pullrequest.yaml@versionStream`. That way you get catalog updates without copying hundreds of lines into every repo. To change a single step:

```bash
jx pipeline effective     # print the fully resolved pipeline
jx pipeline override      # copy one step into your file so you can edit it
jx pipeline lint          # check the files before you push
```

### Pipeline anatomy: the Tekton building blocks

Jenkins X pipelines **are** Tekton pipelines. Four Tekton objects make up every run. Two are definitions (the recipe) and two are executions (one cooking of the recipe):

| Object | Kind | What it is | In Kubernetes |
|---|---|---|---|
| **Task** | definition | An ordered list of **steps**. Each step is a container image plus a command or script. All steps of a task share a workspace, so a file one step writes is there for the next | Becomes **one pod**; each step is **one container** in it, run in order |
| **Pipeline** | definition | A set of tasks and the order between them (`runAfter`), plus the parameters and workspaces they share. Tasks with no order between them can run in parallel | Nothing runs until something starts it |
| **TaskRun** | execution | One run of one task, with real parameter values. Records status, start and end times, and each step's result | Creates the pod; logs are the pod's container logs |
| **PipelineRun** | execution | One run of a whole pipeline. Creates a TaskRun for each task in the right order and reports overall success or failure | The object you look at when "the build failed" |

#### The four objects as standalone YAML

Plain Tekton keeps each object in its own file. Reading them one at a time is the easiest way to learn them. Jenkins X folds them into one file, as shown further down.

**Task**: parameters, a workspace, and steps.

```yaml
apiVersion: tekton.dev/v1
kind: Task
metadata:
  name: go-test
spec:
  params:                      # inputs, with optional defaults
  - name: package
    type: string
    default: ./...
  workspaces:                  # shared storage the caller must provide
  - name: source
  steps:                       # run in order, one container each, all in one pod
  - name: vet
    image: golang:1.23
    workingDir: $(workspaces.source.path)
    script: go vet $(params.package)
  - name: test
    image: golang:1.23
    workingDir: $(workspaces.source.path)
    script: go test $(params.package)
```

> Older tutorials also list **resources** (PipelineResources) as part of a Task. Tekton deprecated and then removed them. Use **params**, **workspaces** and **results** instead.

**Pipeline**: tasks, their order, and conditions on when they run.

```yaml
apiVersion: tekton.dev/v1
kind: Pipeline
metadata:
  name: build-and-test
spec:
  params:
  - name: repo-url
    type: string
  - name: push
    type: string
    default: "false"
  workspaces:
  - name: shared               # passed to every task that needs the code
  tasks:
  - name: clone
    taskRef: {name: git-clone} # from the Tekton catalog
    params:
    - {name: url, value: $(params.repo-url)}
    workspaces:
    - {name: output, workspace: shared}
  - name: test
    runAfter: [clone]          # order: test waits for clone
    taskRef: {name: go-test}
    workspaces:
    - {name: source, workspace: shared}
  - name: push-image
    runAfter: [test]
    when:                      # execution condition: skipped unless push=true
    - {input: $(params.push), operator: in, values: ["true"]}
    taskRef: {name: build-image}   # your own image-building Task
    workspaces:
    - {name: source, workspace: shared}
```

**TaskRun**: runs one Task by itself, with no Pipeline. Handy for testing a Task on its own.

```yaml
apiVersion: tekton.dev/v1
kind: TaskRun
metadata:
  generateName: go-test-run-   # Kubernetes adds a random suffix per run
spec:
  taskRef:
    name: go-test
  params:
  - {name: package, value: ./pkg/...}
  workspaces:
  - name: source
    persistentVolumeClaim:
      claimName: my-service-src    # a volume that already holds the code
```

**PipelineRun**: the starting point. It either *references* a Pipeline by name, as here, or *embeds* the whole Pipeline under `pipelineSpec`, which is what Jenkins X does.

```yaml
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  generateName: build-and-test-run-
spec:
  pipelineRef:
    name: build-and-test       # reference to the Pipeline above
  params:
  - {name: repo-url, value: "https://github.com/<owner>/my-service.git"}
  - {name: push, value: "false"}
  workspaces:
  - name: shared
    volumeClaimTemplate:       # a fresh volume for each run, deleted with the run
      spec:
        accessModes: [ReadWriteOnce]
        resources:
          requests:
            storage: 1Gi
```

**Try it on the lab cluster.** Tekton is already installed by Jenkins X. Install the catalog's `git-clone` Task, apply the Task and Pipeline above, then start a run. **Delete the `push-image` task from the Pipeline first**, or define a small Task named `build-image`. Tekton checks that every referenced Task exists when the run starts, even one its `when` condition would skip.

```bash
kubectl create namespace tekton-lab
kubectl -n tekton-lab apply -f https://raw.githubusercontent.com/tektoncd/catalog/main/task/git-clone/0.9/git-clone.yaml
kubectl -n tekton-lab apply -f task.yaml -f pipeline.yaml
kubectl -n tekton-lab create -f pipelinerun.yaml    # create, not apply: generateName needs it
kubectl -n tekton-lab get pipelineruns,taskruns,pods
```


**How a Git event becomes pods:**

```
GitHub webhook ─▶ Lighthouse ─▶ LighthouseJob ─▶ PipelineRun ─▶ TaskRun(s) ─▶ Pod(s)
  (PR opened,      (matches        (one per          (from            (one per      (one container
   push, /retest)   triggers.yaml)  trigger)          pullrequest.yaml) task)        per step)
```

**Where each object lives in your repo.** `pullrequest.yaml` and `release.yaml` are not separate Task and Pipeline files. Each is a **PipelineRun with everything embedded in it**: the Pipeline goes inline under `pipelineSpec`, and each Task inline under `taskSpec`. Trimmed, a generated file looks like this:

```yaml
apiVersion: tekton.dev/v1beta1
kind: PipelineRun                 # the execution Lighthouse creates on each PR
metadata:
  name: pullrequest
spec:
  pipelineSpec:                   # the Pipeline, inline
    tasks:
    - name: from-build-pack       # one Task...
      taskSpec:                   # ...defined inline
        stepTemplate:
          workingDir: /workspace/source   # every step starts in the cloned repo
        steps:                    # the steps: one container each
        - image: uses:jenkins-x/jx3-pipeline-catalog/tasks/go/pullrequest.yaml@versionStream
          name: ""
  serviceAccountName: tekton-bot
  timeout: 12h0m0s
```

That trimmed file puts the `uses:` reference on a step. The files Jenkins X generates for a language pack put it on `stepTemplate` instead and list the inherited steps by name, as the next subsection shows.

**Looking at runs in the cluster:**

```bash
kubectl -n jx get pipelineruns                      # newest runs and whether they succeeded
kubectl -n jx get taskruns -l tekton.dev/pipelineRun=<name>
kubectl -n jx get pods | grep <repo>               # one pod per TaskRun
jx pipeline log                                     # the friendly way: pick a run, stream every step
```

### Structure of the default pipeline: tasks and steps

A default Jenkins X PipelineRun has **one task**, `from-build-pack`, and a list of **steps** inside it. Here is the `release.yaml` an imported Go app gets:

```yaml
apiVersion: tekton.dev/v1beta1
kind: PipelineRun
metadata:
  name: release
spec:
  pipelineSpec:
    tasks:
    - name: from-build-pack                 # the one task: one pod
      resources: {}
      taskSpec:
        metadata: {}
        stepTemplate:                       # defaults applied to every step below
          image: uses:jenkins-x/jx3-pipeline-catalog/tasks/go/release.yaml@versionStream
          name: ""
          resources:
            requests:                       # CPU and memory for each step container
              cpu: 400m
              memory: 600Mi
          workingDir: /workspace/source
        steps:                              # names only: their bodies come from the catalog
        - image: uses:jenkins-x/jx3-pipeline-catalog/tasks/git-clone/git-clone.yaml@versionStream
          name: ""
          resources: {}
        - name: next-version
          resources: {}
        - name: jx-variables
          resources: {}
        - name: build-make-build
          resources: {}
        - name: check-registry
          resources: {}
        - name: build-container-build
          resources: {}
        - name: promote-changelog
          resources: {}
        - name: promote-helm-release
          resources: {}
        - name: promote-jx-promote
          resources: {}
  podTemplate: {}
  serviceAccountName: tekton-bot
  timeout: 12h0m0s
```

**`stepTemplate.image: uses:…`** doesn't name a real container image. It points at a Task in the pipeline catalog (`tasks/go/release.yaml`) that holds the real definitions. When the pipeline runs, each step listed by name is filled in from the catalog step with the same name: its image, script and environment. Your file only decides **which** steps run and **in what order**. The first step has its own `uses:` because cloning comes from a different catalog Task.

**Using your own images.** Write your own Task with the same step names but your own images and scripts, kept in your own catalog repo. Then point `stepTemplate` at it, for example `uses:my-org/my-pipeline-catalog/tasks/go/release.yaml@v1.0.0`.

**`resources`** sets CPU and memory for every step container. The defaults won't suit every app:
- **Raise** them if a step dies with `OOMKilled` or exit code 137, or if builds are slow because of CPU throttling.
- **Lower** them on a small cluster like the kind lab, where pods can't be scheduled because of `Insufficient cpu`.

**Release and pull request pipelines run different steps.** Typical Go steps are below. Names vary by language pack and catalog version, so check yours with `jx pipeline effective`.

| Step | Release (`release.yaml`) | Pull request (`pullrequest.yaml`) | What it does |
|---|---|---|---|
| clone | `git-clone` | `git-clone-pr` | Check out the merged commit, or the PR merged onto `main` |
| `next-version` | ✓ | | Work out the next semantic version from tags and commits |
| `jx-variables` | ✓ | ✓ | Write `VERSION`, `APP_NAME`, registry and other values to `.jx/variables.sh` |
| build and test | `build-make-build` | `build-make-linux` | Compile and run the tests |
| `check-registry` | ✓ | ✓ | Make sure the image repository exists |
| `build-container-build` | ✓ | ✓ | Build and push the image (Kaniko) |
| `promote-changelog` | ✓ | | Tag the release and write the changelog to a GitHub Release |
| `promote-helm-release` | ✓ | | Package and publish the Helm chart |
| `promote-jx-promote` | ✓ | | Open the promotion PRs (`jx promote --all`) |
| `promote-jx-preview` | | ✓ | Create or update the preview environment |

### Customizing pipelines

To change a pipeline, edit the YAML files in `.lighthouse/jenkins-x/`. Say you imported a JavaScript app: the build pack gave you a pipeline that builds and deploys it, but you need something different. There are four techniques:

1. **Add variables**
2. **Add a step** (or a whole new task)
3. **Add a pipeline**
4. **Override a step**

Run `jx pipeline lint` and `jx pipeline effective` before every push, so you see the pipeline exactly as it will run.

#### 1. Add variables

There are three kinds of variables:

- **Tekton variables** are replaced before a step starts. Examples: `$(params.<name>)`, `$(context.pipelineRun.name)`, `$(context.taskRun.name)`, `$(workspaces.<name>.path)`, `$(tasks.<task>.results.<name>)`.
- **Lighthouse parameters** carry the Git details of the run, such as `REPO_OWNER`, `REPO_NAME`, `PULL_NUMBER` and `PULL_PULL_SHA`. `jx pipeline effective` shows the full list for your pipeline.
- **`.jx/variables.sh`** is written by the `jx-variables` step while the pipeline runs. It holds values such as `VERSION`, `APP_NAME` and `DOCKER_REGISTRY`. A step only sees them after it **sources** the file.

Each step is a new container and shell, so an `export` in one step is lost in the next. To pass a value forward, **append it to `.jx/variables.sh`** and source the file in a later step:

```yaml
        - name: create-new-var
          image: alpine:3.20
          script: |
            #!/bin/sh
            echo 'export MYVAR=foo' >> .jx/variables.sh
        - name: access-new-var
          image: alpine:3.20
          script: |
            #!/bin/sh
            . .jx/variables.sh
            echo "now we can use variables like this: ${MYVAR}"
```

> Some older tutorials name the file `.jx/variables`. In Jenkins X v3 it is `.jx/variables.sh`, as the catalog's own steps show with `source .jx/variables.sh`. Use `export` so programs started by the script also see the variable.

#### 2. Add a step (or a task)

A step goes into the `steps:` list. **Its position decides when it runs**, because steps run strictly in order. To add `initialize-env` to the release pipeline after the version is known and before the build:

```yaml
        steps:
        - image: uses:jenkins-x/jx3-pipeline-catalog/tasks/git-clone/git-clone.yaml@versionStream
          name: ""
          resources: {}
        - name: next-version
          resources: {}
        - name: jx-variables
          resources: {}
        - name: initialize-env              # new: VERSION is known, the build hasn't started
          image: alpine:3.20                # a new step needs its own image
          script: |
            #!/bin/sh
            . .jx/variables.sh
            echo "adding new step: building ${APP_NAME} ${VERSION}"
            echo "export BUILD_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> .jx/variables.sh
        - name: build-make-build
          resources: {}
        # ...remaining steps unchanged
```

Where to put a new step:

| The new step needs to… | Put it |
|---|---|
| Read `VERSION` or `APP_NAME` | After `jx-variables` |
| Change what goes into the image | Before `build-container-build` |
| Run tests against the built code | After the build-and-test step |
| Stop a bad release from being promoted | Before `promote-jx-promote` |
| Test the preview (PR pipeline) | After `promote-jx-preview` |

**Adding a whole task** means a second entry under `pipelineSpec.tasks` with `runAfter: [from-build-pack]`. It runs in **its own pod**, so it doesn't see the first task's files unless you share a workspace or clone again. For most needs, a step is simpler.

#### 3. Add a pipeline

A new pipeline needs two things:

1. a **trigger** in `triggers.yaml` that says when it runs
2. a **pipeline file** (a PipelineRun) that says what it does

There are two kinds of trigger:

| Section | When it runs | Default pipeline |
|---|---|---|
| `presubmits` | On pull requests, **before** merge | `pullrequest.yaml` |
| `postsubmits` | On pushes to matching branches, **after** commit | `release.yaml` |

**Example: build and test every push to feature branches.** Add a `postsubmits` entry:

```yaml
  postsubmits:
  - name: feature
    context: "feature"
    source: "feature.yaml"
    branches:
    - ^feature/.*       # every branch named feature/...; "^feature$" matches only a branch called "feature"
```

Then create `.lighthouse/jenkins-x/feature.yaml`. This one reuses catalog steps by name: clone, variables, then build and test, with no release and no promotion:

```yaml
apiVersion: tekton.dev/v1beta1
kind: PipelineRun
metadata:
  name: feature
spec:
  pipelineSpec:
    tasks:
    - name: from-build-pack
      resources: {}
      taskSpec:
        metadata: {}
        stepTemplate:
          image: uses:jenkins-x/jx3-pipeline-catalog/tasks/go/pullrequest.yaml@versionStream
          name: ""
          resources: {}
          workingDir: /workspace/source
        steps:
        - image: uses:jenkins-x/jx3-pipeline-catalog/tasks/git-clone/git-clone.yaml@versionStream
          name: ""
          resources: {}
        - name: jx-variables
          resources: {}
        - name: build-make-linux
          resources: {}
  podTemplate: {}
  serviceAccountName: tekton-bot
  timeout: 1h0m0s
```

If the catalog has no steps that fit, write the steps yourself, or add a `feature.yaml` Task to your own catalog and point `uses:` at it.

**Example: an on-demand check on PRs.** Add a `presubmits` entry that runs only when someone asks:

```yaml
  presubmits:
  - name: lint
    context: "lint"
    always_run: false                         # don't run on every push
    optional: true                            # don't block the merge
    trigger: (?m)^/test( all| lint),?(\s+|$)
    rerun_command: /test lint
    source: "lint.yaml"
```

Comment `/test lint` on a PR to run it. Set `always_run: true` and `optional: false` to make it a required check.

#### 4. Override a step

To change an inherited step, run **`jx pipeline override`** from your local clone. It asks which pipeline and which step, then writes that step's **full definition** into your file, where you can edit it. Steps you don't override keep coming from the catalog and keep getting updates.

For example, `promote-jx-promote` in the release pipeline comes out like this. The image tag is whatever your catalog version uses:

```yaml
        - image: ghcr.io/jenkins-x-plugins/jx-promote:<version>
          name: promote-jx-promote
          resources: {}
          script: |
            #!/usr/bin/env sh
            source .jx/variables.sh
            jx promote -b --all --timeout 1h --no-poll
```

To promote this app to staging only, edit the script:

```yaml
          script: |
            #!/usr/bin/env sh
            source .jx/variables.sh
            jx promote -b --env staging --timeout 1h --no-poll
```

The same works for any step: a different build command in `build-make-build`, extra flags for Kaniko in `build-container-build`, and so on.

#### More options

- **Same setting for every step:** add `env` or `resources` to `stepTemplate`. For example, `env: [{name: GOFLAGS, value: "-mod=mod"}]`, or more memory for every step.
- **Pin the catalog version:** replace `@versionStream`, which follows your cluster's version, with a tag or commit of `jx3-pipeline-catalog`. You stop getting fixes until you change it, so treat that as a deliberate choice.
- **Own everything:** copy the whole effective pipeline into the file and remove the `uses:` references. Do this only when the catalog can't be bent to fit.

| You want | Technique |
|---|---|
| A value computed in one step, used in later steps | 1. Variables in `.jx/variables.sh` |
| An extra check or action at a specific point | 2. Add a step in the right position |
| A job for other branches or on demand | 3. New pipeline + trigger |
| A different command in an existing step | 4. `jx pipeline override` |
| More memory or an env var on every step | `stepTemplate` |
| Nothing changing under you | Pin the catalog version |

### What happens on a pull request

1. The developer (or an AI agent) pushes a branch and opens a PR.
2. Lighthouse starts `pullrequest.yaml`: build, unit tests, build the image, push it to the registry.
3. A **Preview environment** is created from `preview/helmfile.yaml`. A bot comment on the PR gives the preview URL.
4. Reviewers open the URL and comment `/lgtm`. An approver from the `OWNERS` file comments `/approve`.
5. Lighthouse merges the PR once checks pass and the labels are present. This is the "keeper" function.

### Preview environments in depth

A preview is **your app, built from the PR branch, running in its own namespace with its own URL**. Every new push to the PR updates it. It is deleted after the PR is merged or closed.

**How it gets created.** The last step of `pullrequest.yaml` runs `jx preview create`. That creates a `Preview` resource, runs `helmfile sync` on **`preview/helmfile.yaml`** into a namespace such as `jx-<owner>-<repo>-pr-12`, and posts the URL as a PR comment.

#### 1. Make the preview behave like production

`preview/helmfile.yaml` is an ordinary helmfile, so you can add whatever your app depends on next to it:

```yaml
# preview/helmfile.yaml (trimmed)
releases:
- chart: ../charts/myapp            # your app, built from this PR
  name: preview
  values:
  - jx-values.yaml
  - values.yaml                     # preview-only overrides (see below)
- chart: oci://registry-1.docker.io/bitnamicharts/postgresql
  name: db                          # throwaway database for this PR only
  values:
  - db-values.yaml                  # e.g. auth.database=myapp, primary.persistence.enabled=false
```

Keep the preview *shape* close to production (same chart, same probes, same env vars, real dependencies), but make it *small*:

```yaml
# preview/values.yaml
replicaCount: 1
resources:
  requests: {cpu: 50m, memory: 128Mi}
  limits:   {memory: 256Mi}
```

#### 2. Add system and integration tests that run against the preview

Add steps to `.lighthouse/jenkins-x/pullrequest.yaml` **after the preview is deployed**. If your file lists steps by name (see [Structure of the default pipeline](#structure-of-the-default-pipeline-tasks-and-steps)), put them after `promote-jx-preview`. If it has a single `uses:` step, as below, put them after that step. A failed step fails the PR check, so the PR can't merge:

```yaml
          steps:
          - image: uses:jenkins-x/jx3-pipeline-catalog/tasks/go/pullrequest.yaml@versionStream
            name: ""
            resources: {}
          # --- your additions, run after the preview is deployed ---
          - name: preview-smoke
            image: curlimages/curl:8.10.1
            script: |
              #!/bin/sh
              set -e
              . .jx/variables.sh            # jx preview create writes PREVIEW_URL here
              curl -fsS --retry 10 --retry-delay 5 "$PREVIEW_URL/healthz"
          - name: preview-e2e
            image: mcr.microsoft.com/playwright:v1.49.0-jammy
            script: |
              #!/bin/bash
              set -e
              . .jx/variables.sh
              BASE_URL="$PREVIEW_URL" npx playwright test --reporter=line
```

Run `jx pipeline effective` to confirm the step order and the variable name in your version, and `jx pipeline lint` before you push.

#### 3. Why previews make the team faster, and how to keep them cheap

| Without previews | With previews |
|---|---|
| Reviewer checks out the branch and runs it locally | Reviewer (or PM, designer, QA) clicks a link |
| Bugs found in shared staging after merge, blocking everyone | Bugs found in an isolated environment before merge |
| A shared "test" environment that people queue for | Each PR has its own environment, so many run in parallel |
| e2e tests run after merge | e2e tests run before merge and block it |
| An AI agent can only run unit tests | An agent can test the running app and post the evidence on the PR |

How to keep previews efficient:

- **Small resources.** One replica and low requests in `preview/values.yaml`. Twenty open PRs means twenty copies of your app.
- **Clean up promptly.** `jx preview gc` deletes previews of merged or closed PRs. It runs in the release pipeline. Add `--gc-drafts` to also delete previews for draft PRs. Running it on a schedule as well catches anything left behind.
- **Throwaway data.** Use in-cluster databases with no persistent volume, or one shared database with a schema per PR. Never point previews at production data.
- **Fast pipelines.** Cache dependencies, keep the image small, and put the slow e2e suite last so cheap checks fail first.
- **Keep PRs small.** Smaller PRs mean shorter-lived previews and less cluster load.
- **Limit the namespaces.** A `ResourceQuota` and `LimitRange` in preview namespaces stop one PR from starving the cluster. This matters on kind.

### What happens on merge to main

1. `release.yaml` runs. It works out the next **semantic version** from the git tags and commits, then tags `v1.4.0`.
2. It builds and pushes the image and chart, and writes the changelog to a GitHub Release.
3. `jx promote --all` opens promotion PRs for each environment (next section).
4. `jx preview gc` deletes the previews of closed or merged PRs.

---

## 5. Pipeline catalogs and build packs

When you run `jx project import` or `jx project quickstart`, a pipeline starts without you writing one. That comes from the **pipeline catalog** and its **build packs**: Jenkins X detects your language and adds a ready-made pipeline, Dockerfile and Helm chart. When your build, tests or deployment don't fit those defaults, you extend the catalog instead of fighting it.

By the end of this section you can:

- describe what is in the Jenkins X pipeline catalog
- create a custom catalog
- use a custom build pack

### What's in the catalog

The default catalog is the GitHub repo [`jenkins-x/jx3-pipeline-catalog`](https://github.com/jenkins-x/jx3-pipeline-catalog). It has three kinds of content:

```
jx3-pipeline-catalog/
├── packs/      one folder per build pack: go/, javascript/, maven/, python/ …
│               (what an app repo receives on import)
├── tasks/      reusable pipeline steps, grouped by language or tool: go/, javascript/, git-clone/ …
│               (what the app's .lighthouse files reference with uses:)
└── shared Helm chart and preview templates, copied into the packs with kpt
```

| Part | What it holds | Where it ends up |
|---|---|---|
| **Tasks** | `pullrequest.yaml` and `release.yaml` for each language, plus shared pieces such as `git-clone` used by many pipelines | **Referenced**, not copied. Your `.lighthouse/jenkins-x/*.yaml` points at them with `uses:…tasks/go/release.yaml@versionStream`, so catalog fixes reach every repo |
| **Helm charts** | A default chart (`charts/`) for staging and production, and a `preview/` helmfile for preview environments | **Copied** into your app repo on import. You own and edit them there |
| **Packs** | One folder per language or tool, putting the pieces together | **Copied** into your app repo on import (see below) |

The **`preview/`** helmfile is what the `promote-jx-preview` step hands to the `jx preview` plugin to create a preview for each PR. Edit it in your repo to customize previews, as shown in section 4.

### What a build pack contains

A build pack is a folder holding everything needed to build and deploy one kind of app. The Go pack looks like this:

```
packs/go/
├── .lighthouse/jenkins-x/
│   ├── pullrequest.yaml   # PR pipeline: steps by name, uses: tasks/go/pullrequest.yaml
│   ├── release.yaml       # release pipeline: uses: tasks/go/release.yaml
│   └── triggers.yaml      # which pipeline runs on which event
├── Dockerfile             # how the app's image is built
├── Makefile               # build and test commands the pipeline calls
├── charts/                # Helm chart for staging and production
│   └── …                  #   Chart.yaml, values.yaml, templates/
└── preview/               # helmfile for preview environments
    └── helmfile.yaml
```

The general pattern:

| File | Purpose | Needed? |
|---|---|---|
| `Dockerfile` | Build the deployable image | Only if the app is deployed |
| `charts/` | Kubernetes resources for staging and production | Only if deployed |
| `preview/` | Resources for preview environments | Only if deployed |
| `.lighthouse/jenkins-x/` | Pipelines and triggers | **Always** |
| scripts or `Makefile` | Compile, test, deploy commands | Usually |

**How a pack is chosen.** `jx project import` scans your files. `.go` files select `go`, `package.json` selects `javascript`, `pom.xml` selects `maven`, and so on. It then copies that pack into your repo. Override the choice with `--pack <name>`, or skip the copied Dockerfile and chart with `--no-pack`.

### How the pieces reference each other

```
your app repo                                  pipeline catalog
.lighthouse/jenkins-x/release.yaml   ──uses:──▶ tasks/go/release.yaml     (real step definitions)
   steps: git-clone, jx-variables,              tasks/git-clone/…         (shared by every pack)
          build-make-build, …
```

The files in `.lighthouse/jenkins-x/` are the **starting point** of the pipeline. Their `uses:` lines point at Task files in the catalog. A `uses:` line can point at **any** Git repo, so standards can live at three levels:

| Level | Where | Example |
|---|---|---|
| Global | The community catalog | `uses:jenkins-x/jx3-pipeline-catalog/tasks/go/release.yaml@versionStream` |
| Team or company | Your fork or your own catalog repo | `uses:my-org/jx3-pipeline-catalog/tasks/go/release.yaml@v1.2.0` |
| One repo | `.lighthouse/jenkins-x/` in the app | Added or overridden steps (section 4) |

### Creating a custom catalog

**1. Fork the catalog:**

```bash
gh repo fork jenkins-x/jx3-pipeline-catalog --org my-org --clone
```

**2. Point your cluster at it.** In the **cluster repo** (`$CLUSTER_REPO` in this lab), edit `extensions/pipeline-catalog.yaml`. The default looks like this:

```yaml
apiVersion: project.jenkins-x.io/v1alpha1
kind: PipelineCatalog
metadata:
  creationTimestamp: null
spec:
  repositories:
  - id: jx3-pipeline-catalog
    label: JX3 Pipeline Catalog
    gitUrl: https://github.com/jenkins-x/jx3-pipeline-catalog
    gitRef: master          # check the file in your cluster repo for the current value
```

Change `gitUrl` to your fork. Set `gitRef` to a branch (following `main` is fine while learning), or to a tag or commit for stability. Commit and push. Like any cluster change, it goes through the git operator.

```bash
cd cluster-repo/$CLUSTER_REPO
yq -i '.spec.repositories[0].gitUrl = "https://github.com/my-org/jx3-pipeline-catalog" |
       .spec.repositories[0].gitRef = "main"' extensions/pipeline-catalog.yaml
git commit -am "chore: use my-org pipeline catalog" && git push
```

New imports and quickstarts now offer your packs. Existing apps keep the `uses:` lines they already have. Change those lines to `my-org/…` when you want an app to follow your fork. For a fork, pin `@` to a tag or commit: `@versionStream` resolves through the cluster's version stream, which tracks the community catalog.

**3. Keep the charts up to date.** The Helm charts in packs are managed with **kpt**: a `Kptfile` records which upstream they were copied from and at which version. To pull upstream updates manually:

```bash
jx gitops upgrade --ignore-yaml-error
```

### Creating a custom build pack

Example: a **Terraform** pack. Terraform needs an environment to run in, not a deployment, so it has no Dockerfile, chart or preview, only pipelines.

**1. Add a reusable task** to your catalog fork at `tasks/terraform/pullrequest.yaml`:

```yaml
apiVersion: tekton.dev/v1beta1
kind: PipelineRun
metadata:
  name: terraform-pr
spec:
  pipelineSpec:
    tasks:
    - name: terraform
      taskSpec:
        stepTemplate:
          image: hashicorp/terraform:1.9
          workingDir: /workspace/source
        steps:
        - name: terraform-fmt
          script: terraform fmt -check -recursive
        - name: terraform-init
          script: terraform init -backend=false -input=false
        - name: terraform-validate
          script: terraform validate
```

**2. Add the pack** at `packs/terraform/`. Its `.lighthouse/jenkins-x/` files reference the task:

```
packs/terraform/
└── .lighthouse/jenkins-x/
    ├── triggers.yaml        # presubmit "pr" → pullrequest.yaml (copy from packs/go and trim)
    └── pullrequest.yaml     # clone, then the terraform steps by name
```

```yaml
# packs/terraform/.lighthouse/jenkins-x/pullrequest.yaml
apiVersion: tekton.dev/v1beta1
kind: PipelineRun
metadata:
  name: pullrequest
spec:
  pipelineSpec:
    tasks:
    - name: from-build-pack
      taskSpec:
        stepTemplate:
          image: uses:my-org/jx3-pipeline-catalog/tasks/terraform/pullrequest.yaml@v0.1.0
          name: ""
          workingDir: /workspace/source
        steps:
        - image: uses:jenkins-x/jx3-pipeline-catalog/tasks/git-clone/git-clone-pr.yaml@versionStream
          name: ""
        - name: terraform-fmt
        - name: terraform-init
        - name: terraform-validate
  serviceAccountName: tekton-bot
  timeout: 30m0s
```

For an app that **is** deployed, the pack also gets a `Dockerfile`, `charts/` and `preview/`. Copy them from the closest existing pack and adapt them.

**3. Tag the fork** (`git tag v0.1.0 && git push --tags`) so the `@v0.1.0` reference resolves.

**4. Use it:**

```bash
jx project import --pack terraform --dry-run   # see which files would be added
jx project import --pack terraform
# test a pack before pushing it, from a local clone of your catalog:
jx project import --pipeline-catalog-dir ~/code/jx3-pipeline-catalog --pack terraform --dry-run
```

Open a PR in the imported repo. The three Terraform steps should appear in `jx pipeline log`.

### Why a custom catalog matters for speed

A team catalog turns **your standards into the default**. Security scans, test gates, image-signing steps and resource limits written once in your catalog reach every new repo on import, and existing repos the next time they move their `uses:` reference forward. That works the same for human developers and AI agents: an agent that imports or creates a service gets your pipeline with nothing extra to remember. See section 9.

---

## 6. Staging and production environments

Environments are set in **`jx-requirements.yml` in the cluster repo**:

```yaml
apiVersion: core.jenkins-x.io/v4beta1
kind: Requirements
spec:
  environments:
  - key: dev
  - key: staging
    promotionStrategy: Auto      # promotion PR auto-merges once its checks pass
  - key: production
    promotionStrategy: Manual    # opens a draft PR that waits for a human
```

| Strategy | Behaviour |
|---|---|
| `Auto` | Every release goes to staging with no one involved |
| `Manual` | A draft PR is opened. Someone must comment `/approve` and then `/hold cancel` |
| `Never` | Nothing is promoted automatically |

By default, staging and production are **namespaces in the same cluster** (`jx-staging` and `jx-production`), and their app versions live in the cluster repo under `helmfiles/<namespace>/helmfile.yaml`. A promotion is a PR that changes a version number there.

**Production on a separate cluster.** This is the normal setup for real workloads. The environment points at its own GitOps repo:

```yaml
  - key: production
    owner: my-org
    repository: jx3-prod-cluster
    remoteCluster: true
    promotionStrategy: Manual
```

Install the git operator in the production cluster pointing at `jx3-prod-cluster`. Promotion PRs then go to that repo.

### Promoting by hand

```bash
jx promote --app myapp --version 1.4.0 --env production
jx promote --version 1.4.0 --env staging --no-wait     # don't wait for the PR to merge
jx updatebot sync --source-env staging --target-env production   # copy every staging version to production
```

**Rolling back** means promoting the previous version, or reverting the promotion PR. Git history is your deployment log.

### Promotion to production, step by step

1. A merge to `main` creates a release, e.g. `v1.4.0`.
2. The release pipeline runs **`jx promote --all`**, which opens one PR **for each environment** in `jx-requirements.yml`.
3. **Staging PR:** `Auto`, so it merges once its checks pass, and the git operator deploys it to `jx-staging`.
4. **Production PR:** `Manual`, so it is opened as a draft. Before approving, check staging: dashboards, error rate, smoke tests.
5. An approver from `OWNERS` comments `/approve` and then `/hold cancel`. The PR merges and the git operator deploys it to `jx-production`.
6. If something breaks, revert that PR or promote the previous version.

Each release opens its **own** production PR, so if you skip `v1.4.0` and approve `v1.4.1`, close the old PR. To keep one PR per app that is updated with each new version, set `reusePullRequest: true` in the app's promotion settings (see the Jenkins X environment config docs for the exact file).

### Changing where an app is promoted

- **Turn promotion off for an environment:** remove it from `jx-requirements.yml`, or set `promotionStrategy: Never`.
- **Change it for one app:** override the promote step in `release.yaml` (`jx pipeline override`) and replace `--all` with explicit targets:

  ```bash
  jx promote --version "$VERSION" --env staging --batch-mode     # this app goes to staging only
  ```

- **Per-repo settings:** use `.jx/settings.yaml` (`kind: Settings`) with `promoteEnvironments` or `ignoreDevEnvironments`, e.g. to promote to environments on another cluster.

### Drift between staging and production

With `Manual` production, staging gets every release but production only gets the ones someone approved. Over time the two **drift apart**. Some apps in staging may not exist in production at all, or may be several versions behind. Then production is no longer what you tested.

Fix it with **one sync PR** instead of chasing a PR per app:

```bash
jx updatebot sync --source-env staging --target-env production
```

This opens a single PR to production that adds missing apps and brings versions in line with staging. Review it like a release: it is the state you have already tested.

**Team habit:** merge or close production promotion PRs every day, and run the sync before each planned production release. Approving that one sync PR is your release.

---

## 7. Conventions

These are the rules Jenkins X expects, written for a team to adopt:

| Area | Convention |
|---|---|
| Branching | Trunk-based: short-lived branches and PRs into `main`. No long-lived `develop` branch |
| Commits | [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `chore:`, `feat!:`). The release step uses them to bump the semver and write the changelog |
| Versions | One immutable version per merge (`v1.4.0`), shared by the image tag, chart version and git tag |
| Config | Everything in Git. Change environments only through PRs to GitOps repos |
| Review | An `OWNERS` file in each repo lists `approvers` and `reviewers`. `/lgtm` plus `/approve` lets Lighthouse merge |
| Environments | Previews are disposable. Staging is `Auto`. Production is `Manual` and needs a human approval |
| Pipelines | Reuse the catalog with `uses:` and override only the steps you must |
| Secrets | External Secrets backed by a vault or the cloud's secret manager. Never in Git |

Example `OWNERS`:

```yaml
approvers:
  - alice
  - bob
reviewers:
  - alice
  - bob
  - carol
```

ChatOps commands you will use every day:

| Command | Effect |
|---|---|
| `/lgtm` | Reviewer approval (adds the `lgtm` label) |
| `/approve` | Approver sign-off. Must be in `OWNERS` |
| `/hold`, `/hold cancel` | Block or unblock the merge |
| `/retest`, `/test this`, `/test <context>` | Rerun pipelines |
| `/override <context>` | Treat a failing check as passed (use sparingly) |
| `/assign @user`, `/cc @user` | Route the review |
| `/ok-to-test` | Allow pipelines on a PR from an outside contributor |

---

## 8. Does Jenkins X make developers faster?

Partly. Here is where it helps and where it doesn't.

**Where it helps**

- **Time to first deploy is short.** A new service goes from `jx project quickstart` to a running app in staging with no hand-written pipeline, Dockerfile or chart. That removes platform tickets.
- **Preview per PR.** Reviewers click a link instead of checking out code. This is the biggest gain in practice, and it also matters for AI agents (§9).
- **Every merge is a release.** Semantic versioning, changelogs and promotion are automatic, so lead time goes down and the size of each deploy stays small.
- **GitOps audit trail.** Who deployed what and when is in Git history. Rollback is a revert.
- **Same path for every service.** One workflow across repos lowers the mental load and makes onboarding faster.

**Where it costs**

- **It needs Kubernetes**, and someone has to run Jenkins X: upgrades, Tekton, Lighthouse, webhooks. Expect real platform work.
- **Debugging is harder.** A failed step is a pod in Tekton. Learn `jx pipeline log` and `kubectl -n jx get pods`.
- **The community is smaller** than GitHub Actions + Argo CD or Flux. Check how active the project is before you commit a team to it.
- **It is opinionated.** It helps teams that accept trunk-based development, semver and GitOps. It fights teams that don't.

**Rule of thumb:** it is worth it with several services on Kubernetes and a team that will follow the conventions. For one or two services, GitHub Actions plus Argo CD is usually less work.

**Measure it**, don't assume it. Track the four DORA metrics before and after you adopt it:

| Metric | Where Jenkins X provides the data |
|---|---|
| Deployment frequency | Merged promotion PRs per environment |
| Lead time for changes | PR opened → production promotion merged |
| Change failure rate | Reverted or rolled-back promotions ÷ total promotions |
| Time to restore | Incident start → fix promoted |

---

## 9. Using Jenkins X with AI coding agents

Jenkins X suits agents because **everything is a PR, and every PR gets an automatic, objective check**: pipeline results plus a live preview. An agent can run the whole loop without cluster credentials. The humans keep the decisions that matter.

### The loop

```
 ┌──────────────────────────────────────────────────────────────────┐
 │ 1. Issue / spec (human)  →  acceptance criteria + tests to pass  │
 │ 2. Agent: branch, write a test first, implement, `jx pipeline    │
 │    lint`, conventional commit, open PR                           │
 │ 3. Lighthouse: PR pipeline → image → Preview env                 │
 │ 4. Agent reads results:  checks red? → `jx pipeline log` → fix → │
 │    push (back to 3)  |  green? → smoke-test the preview URL      │
 │ 5. Human: review diff + preview  →  /lgtm  /approve              │
 │ 6. Merge → release v1.x.y → staging (Auto)                       │
 │ 7. Human: /approve production promotion PR (Manual)              │
 └──────────────────────────────────────────────────────────────────┘
          steps 2–4 repeat with no human involved; 5 and 7 are human gates
```

### Setting it up

1. **Agent instructions in the repo.** Add a `CLAUDE.md` or `AGENTS.md` that says how to build, test and lint, the Conventional Commits rule, "never edit `.lighthouse/` or `charts/` without saying so in the PR", and how to read pipeline output.
2. **Least privilege.** The agent's GitHub identity can push branches and open PRs. **It must not be in `OWNERS` approvers** and must have no access to the cluster repo or production. Then `/approve` and the production promotion always need a human.
3. **Use the preview as the agent's test environment.** Have the agent run a smoke test against the preview URL from the PR comment and post the result on the PR. Add an e2e step to `pullrequest.yaml` that tests the preview, so it is enforced and not optional.
4. **Feed back the pipeline failures.** The agent fetches failure logs (`jx pipeline log`, or the check details on GitHub) and fixes them in a loop. **Cap the loop**, for example 3 attempts, then the agent comments with a summary and asks for help.
5. **Small PRs.** One task per PR. Small diffs give fast pipelines, quick reviews and easy reverts.
6. **Run agents in parallel.** Each agent works in its own branch or worktree and gets its own preview, so several features can be built and reviewed at once without blocking each other.
7. **Label what agents wrote.** Use a commit trailer or a PR label (e.g. `ai-authored`) so you can compare change failure rates for human and agent PRs.

### Checks that let you trust agent output

Add these to `pullrequest.yaml` as required checks:

- unit and integration tests, plus a coverage floor for changed lines
- lint and format
- dependency and image vulnerability scan (e.g. Trivy or Grype)
- secret scanning
- e2e smoke test against the preview
- a policy check that fails if a PR from an agent touches `OWNERS`, `.lighthouse/`, or files in the GitOps repo

If a check isn't required, agents and humans will both skip it under pressure. Put these steps in a **team pipeline catalog** (section 5), so every repo, including the ones agents create, gets them on import.

---

## 10. Team standards for shipping fast and safely

A **definition of done** for any feature, written by a human or an agent:

- [ ] There is an issue with acceptance criteria
- [ ] Tests are written first, or at least in the same PR
- [ ] Conventional commit message
- [ ] PR is under about 400 changed lines and does one thing
- [ ] All required checks are green, including the preview e2e test
- [ ] A reviewer looked at the preview, not only the diff
- [ ] New behaviour is behind a **feature flag** if it is risky. Merge dark and turn it on later
- [ ] Logs, metrics and an alert exist for the new code path
- [ ] Rollback is known: revert the promotion PR, or turn off the flag

**Feature flags plus continuous promotion** let unfinished work merge to `main` and reach staging every day without waiting for a release train. That is how trunk-based teams ship quickly.

**Release policy:**

| Environment | Who | When |
|---|---|---|
| Preview | automatic | every push to a PR |
| Staging | automatic (`Auto`) | every merge |
| Production | human `/approve` (`Manual`) | after staging checks pass. Daily, or more often as confidence grows |

Once your change failure rate stays low, consider moving production to `Auto` for low-risk services and adding a canary or progressive rollout.

---

## 11. Beyond the basics: platforms, administration and extending

Sections 1–10 cover the everyday loop: create or import, pipelines, previews, promotion. This section is the next step: running Jenkins X yourself, extending it, and the more specialised features.

By the end of it you can:

- describe the supported platforms
- outline the core administration tasks
- explain the ways to extend Jenkins X
- describe progressive delivery with Jenkins X
- explain how Jenkins and Jenkins X work together
- discuss MLOps support
- find the community and contribute

### Supported platforms

| Platform | Notes |
|---|---|
| **GKE** (Google) | The most documented path, and the one many courses use |
| **EKS** (AWS) | Supported |
| **AKS** (Azure) | Supported |
| **OpenShift** | Supported |
| **On-premises Kubernetes** | Any standard cluster can run it |
| **Minikube / kind** | For learning only, not production. **This lab uses kind** |

The cloud installs are usually done with Terraform, which creates the cluster, storage buckets and secret manager, then runs `jx admin operator`, the same command `make jx` runs here. See the platform pages in the Jenkins X docs for each provider.

### Administering Jenkins X

Jenkins X is a Kubernetes application, so someone has to look after it. The core tasks:

**Cluster recovery.** Have a written playbook *before* you need it. GitOps makes recovery mostly mechanical, because the cluster repo describes everything:

1. Create a new cluster.
2. Point the git operator at the **same cluster repo**: `jx admin operator --url <cluster-repo>`, as `make jx` does.
3. Make sure secrets come back. They live in an external secret store (Vault or a cloud secret manager) through External Secrets, not in the cluster. Back that store up.
4. Restore anything stateful that isn't in Git, such as databases and persistent volumes, from their own backups.
5. Check that webhooks and DNS point at the new cluster.

The Jenkins X docs describe a recommended recovery strategy. Use it as your starting point and **rehearse it**. On this lab, `make down && make up` is exactly that rehearsal.

**Migration from v2.** This guide and lab are Jenkins X **v3**. Teams still on v2 (`jx boot`, `jenkins-x.yml`) should follow the official v2-to-v3 migration guide. Imports still read an old `jenkins-x.yml`, but v3 pipelines live in `.lighthouse/`.

**Multi-cluster setup.** This lab runs dev, staging and production in one cluster to save resources. In real use, put **production in its own cluster** for security and stability. Do it with `remoteCluster: true` and a separate GitOps repo for that environment (section 6), plus a git operator installed in the production cluster. The docs include a worked multi-cluster example on Google Cloud.

**Observability.** Monitoring isn't installed by default. You add it by **editing the cluster repo's `helmfile.yaml`** to include the Prometheus and Grafana charts, which is a PR like any other change. Measure two things:

- **Stack health:** Tekton, Lighthouse and the git operator. Failed webhooks and pending pipeline pods are the usual early warnings.
- **Delivery performance:** pipelines run, PRs merged, deployments per environment, lead time. The Jenkins X docs show an example of collecting these continuous delivery indicators. They map directly onto the DORA metrics in section 8.

**Scaling preview environments.** Previews multiply with open PRs and sit idle most of the time. Options, from simplest to most involved:

| Approach | What it does |
|---|---|
| Small resources and `jx preview gc` (section 4) | Fewer and smaller pods; nothing left behind after merge |
| **Scale to zero** behind a proxy | Idle previews scale down to zero pods and wake on the first request |
| Pod autoscaling | Busy previews scale up, quiet ones scale down |

The Jenkins X docs and the course use **Osiris** for scale-to-zero: a proxy that scales idle preview pods down and brings them back on demand, combined with a pod autoscaler. **Osiris is no longer maintained** (its repository is archived). For new setups, look at the **KEDA HTTP add-on** or **Knative Serving**, which do the same job and are actively developed.

**Routine upkeep:**
- Upgrade on a schedule with `jx gitops upgrade`, which opens a PR in the cluster repo.
- Watch the boot job with `jx admin log` after every cluster repo change.
- Rotate the bot's Git token before it expires.

### Extending Jenkins X

You've already seen the main extension point: **custom pipeline catalogs and build packs** (section 5). There are three more:

**Quickstarts.** Template projects that `jx project quickstart` creates from. There are about 20 built in, and more over time. **Custom quickstarts** let a team start every new service from its own template, already set up with your logging, health checks and folder layout. Make a template repo, then register your quickstart repos in the cluster repo (the `extensions/` folder, next to `pipeline-catalog.yaml`). The docs explain the exact file.

**Plugins.** The `jx` CLI is **made of plugins**. `jx promote` runs the `jx-promote` binary, `jx preview` runs `jx-preview`, and so on. Each is a separate Go program in the `jenkins-x-plugins` GitHub org. You can write your own in Go to add commands for your team, following the docs' plugin guide. You'll need to know Go.

**Apps (Helm charts).** Extra tools run in the cluster as Helm chart releases, such as monitoring, a chat bot or a database. Three ways to add one:

| Way | How |
|---|---|
| Edit a helmfile | Add a release to `helmfiles/<namespace>/helmfile.yaml` in the cluster repo, then open a PR |
| Use the CLI | `jx gitops helmfile add --chart <repo/chart> --namespace <ns>` makes the same edit for you |
| From source | Import the app's own repo with `jx project import`; it then builds, releases and promotes like any app |

```yaml
# helmfiles/monitoring/helmfile.yaml (cluster repo): an app added by hand
repositories:
- name: prometheus-community
  url: https://prometheus-community.github.io/helm-charts
releases:
- chart: prometheus-community/kube-prometheus-stack
  name: kube-prometheus-stack
  namespace: monitoring
  values:
  - values.yaml
```

Jenkins X v2 used **addons** for this. They're deprecated: in v3, Helm charts are the only way to add apps.

### Progressive delivery

By default, a promotion replaces the old version with the new one all at once. **Progressive delivery** releases gradually instead, and rolls back automatically when metrics get worse:

- **Canary:** send 5%, then 20%, then 50% of traffic to the new version, checking error rate and latency at each step.
- **Blue/green:** run both versions and switch traffic in one step once the new one is healthy.

With Jenkins X this is usually done with **Flagger**, plus something that can shift traffic: a service mesh such as Istio or Linkerd, or a capable ingress controller. Install them as apps (above). Then add a Flagger `Canary` resource to your app's chart, and each promotion becomes a canary release. Combined with `Manual` production promotion, a human decides *when* to release and Flagger decides *whether* it stays.

The course chapter lists this topic without giving text for it, so this summary comes from general Jenkins X and Flagger practice. Check the Jenkins X docs' progressive delivery page for the currently supported setup.

### Jenkins and Jenkins X together

Many teams have years of classic Jenkins jobs and can't move everything at once. Jenkins X v3 supports running both:

- **Jenkins servers** can be installed and managed through GitOps from the cluster repo, like any other app.
- **Lighthouse** can trigger jobs on those Jenkins servers from PRs and pushes. Existing Jenkinsfile pipelines keep running while new services use Tekton pipelines.
- You then move repos one at a time. When a repo is imported into Jenkins X, its Tekton pipeline takes over.

Follow the Jenkins X docs' "Jenkins" getting-started guide for the setup.

### MLOps with Jenkins X

**MLOps** applies CI/CD to machine learning: training, model versioning, release and serving, shared between data scientists and operations. Jenkins X supports it with:

| Feature | Detail |
|---|---|
| **ML quickstarts** | `jx project mlquickstart` creates a project from an ML template. These typically set up a training project and a service project that serves the trained model |
| **Languages** | Python only, as of September 2024 |
| **Frameworks** | Several ML frameworks; the docs list which ones |
| **GPUs** | Training steps can request GPUs. See the docs on GPU node pools |
| **Data** | Two documented approaches: **buckets** (object storage for datasets and model files) and **volumes** (persistent volumes attached to pipeline pods) |

The same flow applies to models: a training run is a pipeline, a trained model is a versioned release, and putting a model into production is a promotion PR that needs approval.

### Community and contributing

- **Code:** the `jenkins-x` and `jenkins-x-plugins` GitHub orgs. Issues and PRs are welcome; docs fixes and quickstarts are a good first contribution.
- **Chat:** the Jenkins X channels in the Kubernetes Slack workspace (`#jenkins-x-user` for questions, `#jenkins-x-dev` for development). Check the docs' community page for the current channels and meetings.
- **Docs:** the website source is on GitHub too. Every page has an edit link, so improving a page you found unclear is the easiest place to start.

### Where to go next with this lab

- [ ] Rebuild the lab from scratch with `make down && make up`: your recovery rehearsal
- [ ] Add Prometheus and Grafana through the cluster repo's helmfile
- [ ] Fork the pipeline catalog and import a repo with your own pack (section 5)
- [ ] Move production to a second kind cluster with `remoteCluster: true` (section 6)
- [ ] Try a Flagger canary on one app

---

## 12. Cheat sheet

```bash
# projects
jx project quickstart
jx project import [--pack go] [--dry-run]
jx project import --github --org <owner> --all --filter <prefix>

# pipelines
jx pipeline activities | jx pipeline log | jx pipeline grid
jx pipeline effective | jx pipeline override | jx pipeline lint

# environments
jx promote --app <app> --version <x.y.z> --env production
jx updatebot sync --source-env staging --target-env production
jx preview gc

# catalog, extending, admin
jx project import --pack <name> [--pipeline-catalog-dir <dir>]
jx project mlquickstart
jx gitops helmfile add --chart <repo/chart> --namespace <ns>
jx gitops upgrade
jx admin log

# cluster (this repo)
make up | make logs | make status | make hook | make down
```

On a PR: `/lgtm` · `/approve` · `/retest` · `/hold` · `/hold cancel` · `/ok-to-test`
