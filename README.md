# Solo AI Software Factory Engine (Ring 0)

This directory holds the Ring-0 containment and orchestration engine for the Solo AI Software Factory. It is designed to live in a **sibling directory** next to each project repository on the host machine so that agents running inside `/workspace` cannot modify the `Dockerfile`, Git hooks, orchestration scripts, or skill definitions.

## Expected Host Directory Layout

```text
parent-folder/
├── factory-engine/              # This folder (mounted read-only at /opt/factory)
│   ├── .devcontainer/
│   │   ├── Dockerfile           # Shared container image built by project devcontainer.json
│   │   └── install_packages
│   ├── bin/                     # On PATH inside container (/opt/factory/bin)
│   │   ├── setup-worktree.sh
│   │   ├── plan-wo.sh
│   │   ├── run-wo.sh
│   │   ├── ship-wo.sh
│   │   └── lint-wiki.sh
│   ├── githooks/                # System-wide core.hooksPath (/opt/factory/githooks)
│   │   ├── pre-commit
│   │   ├── post-commit
│   │   └── post-merge
│   └── skills/                  # Mounted read-only at /opt/factory/skills
└── ai-software-factory/         # Project repository (open THIS folder in VS Code)
    └── .devcontainer/
        └── devcontainer.json    # Static read-only-locked pointer to ../factory-engine
```

## How to Launch

Open **your project repository** (for example `ai-software-factory`) in VS Code—not `factory-engine`—and run **Dev Containers: Rebuild and Reopen in Container**.

Each project repository's `.devcontainer/devcontainer.json` builds `../../factory-engine/.devcontainer/Dockerfile`, names the Linux Docker worktree volume `${localWorkspaceFolderBasename}-worktree`, overlays a `readonly` bind mount onto `/repo/.devcontainer`, and mounts `../factory-engine` `readonly` at `/opt/factory`.

## Managing Runtimes and Libraries

- Maintain common system packages and language runtimes in `.devcontainer/Dockerfile` here so they are shared across all projects.
- For per-project version differences, expose Docker `ARG` parameters in `.devcontainer/Dockerfile` and pass values from the project's `.devcontainer/devcontainer.json` under `"build": { "args": { ... } }`.

## Completing the Extraction on Your Windows Host

If this folder was staged inside `ai-software-factory/factory-engine`, move it to the sibling directory on your host:

1. Close the container / VS Code window if it is attached to the old configuration.
2. In PowerShell inside `ai-software-factory`:
   ```powershell
   Move-Item .\factory-engine ..\factory-engine
   git rm -r factory-engine
   git commit -m "chore: finish extracting factory-engine to sibling directory"
   ```
   *(If you want `..\factory-engine` tracked in its own Git repository, run `git init` inside `..\factory-engine`.)*
3. Open `ai-software-factory` in VS Code and run **Dev Containers: Rebuild and Reopen in Container**.
