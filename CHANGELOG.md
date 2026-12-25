# Changelog

## 0.2.39 (2026-12-25)
* Update `libstdcxx` and `libstdcxx-ng` compatibility bounds through GCC 16.2.
* Pixi backends now specify the full platform when resolving. This means that
  environments using CUDA (e.g. `pytorch-gpu`) should now resolve correctly.
* Bug fix: the `libstdcxx` and `libstdcxx-ng` `<=julia` bounds no longer disappear on Julia
  1.13 when CompilerSupportLibraries_jll is loaded first (e.g. by Flux).
* 🎄 Merry Christmas!

## 0.2.38 (2026-10-12)
* Bug fixes.

## 0.2.37 (2026-10-12)
* Require Julia 1.10 or later.
* Add the conda-forge `libpython` build marker `**bundled-or-separate**` for Python embedding with older Julia libstdc++ runtimes.
* On Pixi backends, respect the user's existing `detached-environment` config.
* Support unresolved environments in the load path.
* Bug fixes.

## 0.2.36 (2026-05-16)
* `CondaPkg.gc()` now calls `pixi clean cache` on pixi backends (previously it did nothing).
* Bug fixes.

## 0.2.35 (2026-05-14)
* Stop using deprecated `[project]` in `pixi.toml`.
* Pixi backends now support the `binary=no` and `binary=only` options for pip dependencies.
* Fixed compatibility with Julia 1.13.

## 0.2.34 (2026-02-16)
* If the `env` preference (or `JULIA_CONDAPKG_ENV`) can now be a relative path, which is
  taken to be relative to the current Julia project.
* Internal: move from JSON3 to JSON v1.

## 0.2.33 (2025-09-18)
* Add `[dev]` section to CondaPkg.toml, specifying development dependencies which are only
  installed for packages being developed/tested.

## 0.2.32 (2025-09-17)
* Add `editable` property to pip packages, specifying whether to install them in
  editable mode.

## 0.2.31 (2025-08-28)
* Bug fix: pip packages specified by file location are now correctly converted to "path"
  installs with Pixi.

## 0.2.30 (2025-08-19)
* `build=**cpython**` functionality updated for newer build strings in conda-forge.
* Special handling of `libstdcxx` for compatibility with Julia's `libstdc++.so`, plus
  corresponding `libstdcxx_version` preference.

## 0.2.29 (2025-05-14)
* Bug fix: detect actual libstdcxx version.
* Bug fix: comparing paths on weird filesystems.

## 0.2.28 (2025-04-09)
* Bug fix: remove lazy loading for backends, which is incompatible with precompilation.

## 0.2.27 (2025-04-06)
* When `add`ing or `rm`ing a dependency, if resolving fails then CondaPkg.toml is now reverted.
* Bug fixes.

## 0.2.26 (2025-03-03)
* Add `allowed_channels` preference to restrict which Conda channels can be used.
* Add `channel_priority` preference to control channel priority (strict/flexible/disabled).
* Add `channel_order` preference to specify channel ordering.
* Add `channel_mapping` preference to rename channels (useful for proxies/mirrors).
* Default channel priority is now `flexible`, or `strict` on pixi backends (previously `disabled`).
* Bug fixes in lazy loading.

## 0.2.25 (2025-02-18)
* Add `Pixi` and `SystemPixi` backends to allow using [Pixi](https://pixi.sh/latest/) to install packages.
* The `Pixi` backend is now the default on systems which have it available.

## 0.2.24 (2024-11-08)
* Add `pip_backend` preference to choose between `pip` and `uv`.
* Add `libstdcxx_ng_version` preference to override automatic version bounds.
* Add `openssl_version` preference to override automatic version bounds.
* Pip packages now support extras.

## 0.2.23 (2024-07-20)
* Pip packages are now installed using [`uv`](https://pypi.org/project/uv/) if it is installed.
* Special handling of `openssl` for compatibility with `OpenSSL_jll` if it is installed.

## 0.2.22 (2023-10-20)
* `pkg> conda run conda ...` now runs whatever conda executable CondaPkg is configured with.

## 0.2.21 (2023-09-30)
* Special handling of `python` with `build="**cpython**"`.

## 0.2.20 (2023-09-22)
* Shared envs are now not always fully reinstalled when resolving.

## 0.2.19 (2023-09-21)
* Now configurable using preferences.

## 0.2.18 (2023-03-22)
* Lock file is always shown when locked.

## 0.2.17 (2023-01-27)
* Adds named shared environments: `JULIA_CONDAPKG_ENV=@<name>`.
* Add `update` function and PkgREPL command.
* The shared environment from using the `Current` backend is treated the same as other
  shared environments.
* Bug fixes.

## 0.2.16 (2023-01-23)
* Allow `JULIA_CONDAPKG_ENV` to specify the location of a shared Conda environment.
* The PkgREPL now supports the prefixes `@` for versions and `#` for build string.
* Bug fixes.

## 0.2.15 (2022-12-02)
* Special handling of `libstdcxx-ng` for compatibility with Julia's `libstdc++.so`.

## 0.2.14 (2022-11-11)
* Adds the `Current` backend, to use an existing Conda environment.

## 0.2.13 (2022-08-20)
* Adds offline mode (`JULIA_CONDAPKG_OFFLINE=yes`).
* Uses lock files to prevent two processes from updating the same environment concurrently.
