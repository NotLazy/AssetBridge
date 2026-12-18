# Publishing this repository

This local repository contains both branches and has no GitHub remote configured.
`main` is the standalone DLL edition. `ue4ss` is the UE4SS edition. Preserve these
branch names when deploying them to one GitHub repository.

Create an **empty** GitHub repository, then run from this repository directory:

```powershell
git remote add origin <your-github-repository-url>
git push -u origin main ue4ss
```

Use `main` as GitHub's default branch. Configure branch protection in GitHub as
desired. The included workflow builds, tests and packages pushes and pull
requests on both branches. It uploads build artifacts; it does not create GitHub
Releases, publish a website, install the mod, or launch the game.

To work on an edition locally:

```powershell
git switch main
# Or: git switch ue4ss
./build.ps1
./test.ps1
./package.ps1
```

The package command writes an installable ZIP under `out/`. Use the edition and
version in the artifact name when creating a GitHub Release. Install one edition
at a time. Source archives from GitHub are not installable mod distributions.

The initial local commits use the existing project's contributor identity,
`TLC addon project contributors <assetbridge@localhost>`. No account or global
Git configuration is changed. Set your preferred Git author for future commits.

If an accompanying Git bundle is used to transfer the repository, clone the
bundle first, then create both local branches before pushing:

```powershell
git clone AssetBridge-source.bundle AssetBridge
cd AssetBridge
git branch ue4ss origin/ue4ss
git remote remove origin
git remote add origin <your-github-repository-url>
git push -u origin main ue4ss
```

## Redistribution and rewritten history

These deployment instructions are for the official maintainer or someone with
written redistribution permission. They do not expand the project license.
The project license was rewritten throughout both branch histories. Existing
clones should be backed up and refreshed rather than merging old history back
into these branches. Rewriting history does not withdraw earlier valid license
grants or remove copies, forks or cached commit views held elsewhere.
