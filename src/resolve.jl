"""
This file defines `resolve()`, which ensures all dependencies are installed.
"""

# Helper function to check if a package is in the manifest.
function _manifest_has_package(env, pkgid)
    path_or_spec = @static if isdefined(Base, :manifest_uuid_path)
        Base.manifest_uuid_path(env, pkgid)
    else
        # Julia 1.13+: manifest_uuid_path was renamed to manifest_uuid_load_spec.
        # See: https://github.com/JuliaLang/julia/pull/60018
        Base.manifest_uuid_load_spec(env, pkgid)
    end

    !isnothing(path_or_spec) && !ismissing(path_or_spec)
end

function _resolve_top_env(load_path)
    top_env = ""
    for env in load_path
        proj = Base.env_project_file(env)
        is_condapkg = proj isa String && Base.project_file_name_uuid(proj, "").uuid == UUID
        depends_on_condapkg = _manifest_has_package(env, PKGID)
        if is_condapkg || depends_on_condapkg
            top_env = proj isa String ? dirname(proj) : env
            break
        end
    end
    top_env == "" &&
        error("no environment in the LOAD_PATH ($load_path) depends on CondaPkg")
    top_env
end

function _resolve_env_is_clean(conda_env, meta)
    conda_env == meta.conda_env || return false
    stat(conda_env).mtime ≤ meta.timestamp || return false
    isdir(conda_env) && return true
    (isempty(meta.packages) && isempty(meta.pip_packages)) && return true
    false
end

function issamefile(file1, file2)
    ok1 = ispath(file1)
    ok2 = ispath(file2)
    if !ok1 && !ok2
        # both files don't exist, which is the same in a sense
        return true
    elseif ok1 && ok2
        # both files exist, so check if they are the same
        return samefile(file1, file2)
    else
        # if one exists and the other doesn't, they are not the same
        return false
    end
end

function dedupepaths(paths)
    deduped = String[]
    for path in paths
        if !any(dpath -> issamefile(path, dpath), deduped)
            push!(deduped, path)
        end
    end
    return deduped
end

function issameloadpath(load_path1, load_path2)
    if length(load_path1) != length(load_path2)
        return false
    end
    for (p1, p2) in zip(load_path1, load_path2)
        if !issamefile(p1, p2)
            return false
        end
    end
    return true
end

function _resolve_can_skip_1(conda_env, load_path, meta_file)
    if !isdir(conda_env)
        @debug "conda env does not exist" conda_env
        return false
    end
    if !isfile(meta_file)
        @debug "meta file does not exist" meta_file
        return false
    end
    meta = open(read_meta, meta_file)
    if meta === nothing
        @debug "meta file was not readable" meta_file
        return false
    end
    if meta.version != VERSION
        @debug "meta version has changed" meta.version VERSION
        return false
    end
    if !issameloadpath(meta.load_path, load_path)
        @debug "load path has changed" meta.load_path load_path
        return false
    end
    if !issamefile(meta.conda_env, conda_env)
        @debug "conda env has changed" meta.conda_env conda_env
        return false
    end
    if meta.backend != backend()
        @debug "backend has changed" meta.backend backend()
        return false
    end
    for proj in meta.unresolved_path
        if isfile(proj) && !isnothing(Base.project_file_manifest_path(proj))
            @debug "environment has been resolved" proj
            return false
        end
    end
    timestamp = max(meta.timestamp, stat(meta_file).mtime)
    for env in [meta.load_path; meta.extra_path]
        dir = isfile(env) ? dirname(env) : isdir(env) ? env : continue
        if isdir(dir)
            if stat(dir).mtime > timestamp
                @debug "environment has changed" env dir timestamp
                return false
            else
                fn = joinpath(dir, "CondaPkg.toml")
                if isfile(fn) && stat(fn).mtime > timestamp
                    @debug "environment has changed" env fn timestamp
                    return false
                end
            end
        end
    end
    return true
end

_convert(::Type{T}, @nospecialize(x)) where {T} = convert(T, x)::T

# For each (V, B) in this list, if Julia has libstdc++ loaded at version at least V, then
# B is a compatible bound for libstdcxx-ng.
#
# This page describes the mapping between GCC versions and GLIBCXX_3.4.X versions, but
# the specifics of the table are often out of date and sometimes incorrect:
# https://gcc.gnu.org/onlinedocs/libstdc++/manual/abi.html
#
# Use the below file as the source of truth, but exclude unreleased versions of GCC:
# https://github.com/gcc-mirror/gcc/blob/master/libstdc%2B%2B-v3/config/abi/pre/gnu.ver
#
# The following page has the release timeline for GCC, where you can see which versions
# were released when:
# https://gcc.gnu.org/develop.html#timeline.
#
# Last updated: 2026-10-14
const _compatible_libstdcxx_ng_versions = [
    (v"3.4.36", ">=3.4,<=16.2"),
    (v"3.4.35", ">=3.4,<16.2"),
    (v"3.4.34", ">=3.4,<16.0"),
    (v"3.4.33", ">=3.4,<15.0"),
    (v"3.4.32", ">=3.4,<14.0"),
    (v"3.4.31", ">=3.4,<13.2"),
    (v"3.4.30", ">=3.4,<13.0"),
    (v"3.4.29", ">=3.4,<12.0"),
    (v"3.4.28", ">=3.4,<11.0"),
    (v"3.4.27", ">=3.4,<9.3"),
    (v"3.4.26", ">=3.4,<9.2"),
    (v"3.4.25", ">=3.4,<9.0"),
    (v"3.4.24", ">=3.4,<8.0"),
    (v"3.4.23", ">=3.4,<7.2"),
    (v"3.4.22", ">=3.4,<7.0"),
    (v"3.4.21", ">=3.4,<6.0"),
    (v"3.4.20", ">=3.4,<5.0"),
    (v"3.4.19", ">=3.4,<4.9"),
]

"""
    _loaded_libstdcxx_version()

Version of the libstdc++ loaded into Julia, or `nothing` if there isn't one.

Used instead of `Base.BinaryPlatforms.detect_libstdcxx_version`, which on Julia 1.13 returns
`nothing` once CompilerSupportLibraries_jll is loaded (JuliaLang/julia#63967).
"""
function _loaded_libstdcxx_version()
    paths = filter(contains("libstdc++"), Libdl.dllist())
    isempty(paths) && return nothing
    Libdl.dlopen(first(paths), Libdl.RTLD_NOLOAD) do handle
        for (version, _) in _compatible_libstdcxx_ng_versions
            symbol = "GLIBCXX_$version"
            if Libdl.dlsym(handle, symbol; throw_error = false) !== nothing
                return version
            end
        end
        return nothing
    end
end

"""
    _compatible_libstdcxx_ng_version()

Version of libstdcxx-ng compatible with the libstdc++ loaded into Julia.

Specifying the package "libstdcxx-ng" with version "<=julia" will replace the version with
this one. This should be used by anything which embeds Python into the Julia process - for
instance it is used by PythonCall.

Overridden by the `libstdcxx_ng_version` preference.
"""
_compatible_libstdcxx_ng_version() =
    _compatible_libstdcxx_version(getpref_libstdcxx_ng_version())

"""
    _compatible_libstdcxx_version()

Version of libstdcxx compatible with the libstdc++ loaded into Julia.

Specifying the package "libstdcxx" with version "<=julia" will replace the version with
this one. This should be used by anything which embeds Python into the Julia process - for
instance it is used by PythonCall.

Overridden by the `libstdcxx_version` preference.
"""
_compatible_libstdcxx_version() = _compatible_libstdcxx_version(getpref_libstdcxx_version())

function _compatible_libstdcxx_version(bound)
    if bound == "ignore"
        return nothing
    elseif bound != ""
        return bound
    end
    if !Sys.islinux()
        return nothing
    end
    loaded_libstdcxx_version = _loaded_libstdcxx_version()
    if loaded_libstdcxx_version === nothing
        return nothing
    end
    @debug "found libstdcxx $(loaded_libstdcxx_version)"
    for (version, bound) in _compatible_libstdcxx_ng_versions
        if loaded_libstdcxx_version ≥ version
            return bound
        end
    end
    return nothing
end

"""
    _compatible_openssl_version()

Find the version that aligns with the installed `OpenSSL_jll` version, if any.

See https://www.openssl.org/policies/releasestrat.html.

Overridden by the `openssl_version` preference.
"""
function _compatible_openssl_version()
    bound = getpref_openssl_version()
    if bound == "ignore"
        return nothing
    elseif bound != ""
        return bound
    end
    deps = Pkg.dependencies()
    uuid = Base.UUID("458c3c95-2e84-50aa-8efc-19380b2a3a95")
    dep = get(deps, uuid, nothing)
    if (dep === nothing) || (dep.name != "OpenSSL_jll")
        return nothing
    end
    version = dep.version
    if version === nothing
        return nothing
    end
    @debug "found OpenSSL_jll $version"
    if version.major >= 3
        # from v3, minor releases are ABI-compatible
        return ">=$(version.major), <$(version.major).$(version.minor+1)"
    else
        # before this, only patch releases are ABI-compatible
        return ">=$(version.major).$(version.minor), <$(version.major).$(version.minor).$(version.patch+1)"
    end
end

# Helper function to extract channels in a given order from a dict
function _extract_ordered_channels(
    order::Vector{String},
    channel_dict::Dict{String,ChannelSpec},
)
    result = ChannelSpec[]
    for name in order
        channel = pop!(channel_dict, name, nothing)
        if channel !== nothing
            push!(result, channel)
        end
    end
    result
end

function _resolve_order_channels!(channels::Vector{ChannelSpec}, order::Vector{String})
    # Convert channels to dict for easier manipulation - this automatically deduplicates
    channel_dict = Dict(c.name => c for c in channels)
    empty!(channels)

    # Hard-coded extra orderings
    extra_before = ["conda-forge", "anaconda", "pkgs/main"]
    extra_after = String[]

    # Find where "..." appears in order, if at all
    ellipsis_idx = findfirst(==("..."), order)

    # Split order into before/after ellipsis
    before = ellipsis_idx === nothing ? order : order[1:ellipsis_idx-1]
    after = ellipsis_idx === nothing ? String[] : order[ellipsis_idx+1:end]

    # 1. User-specified before
    before_channels = _extract_ordered_channels(before, channel_dict)

    # 2. User-specified after
    after_channels = _extract_ordered_channels(after, channel_dict)

    # 3. Extra before
    extra_before_channels = _extract_ordered_channels(extra_before, channel_dict)

    # 4. Extra after
    extra_after_channels = _extract_ordered_channels(extra_after, channel_dict)

    # 5. Remaining channels (if ellipsis present or no explicit order given)
    # Sort by name to ensure consistent ordering
    remaining_channels = sort!(collect(ChannelSpec, values(channel_dict)), by = c -> c.name)

    # Concatenate all the channels
    append!(channels, before_channels)
    append!(channels, extra_before_channels)
    append!(channels, remaining_channels)
    append!(channels, extra_after_channels)
    append!(channels, after_channels)

    channels
end

function _resolve_map_channels!(
    channels::Vector{ChannelSpec},
    packages::Dict{String,Dict{String,PkgSpec}},
    mapping::Dict{String,String},
)
    isempty(mapping) && return channels

    # Apply mapping to each global channel in-place
    for i in eachindex(channels)
        if haskey(mapping, channels[i].name)
            channels[i] = ChannelSpec(mapping[channels[i].name])
        end
    end

    # Apply mapping to package-specific channels
    for (name, pkgs) in packages
        for (fn, spec) in pkgs
            if !isempty(spec.channel) && haskey(mapping, spec.channel)
                pkgs[fn] = PkgSpec(spec, channel = mapping[spec.channel])
            end
        end
    end
end

function _resolve_check_allowed_channels(
    io::IO,
    packages,
    channels,
    allowed_channels::Union{Nothing,Set{String}},
    dry_run::Bool = false,
)
    allowed_channels === nothing && return true

    # Check package-specific channels
    for (name, pkgs) in packages
        for (fn, spec) in pkgs
            if !isempty(spec.channel) && spec.channel ∉ allowed_channels
                if dry_run
                    return false
                end
                error(
                    "Package '$name' in $fn requires channel '$(spec.channel)' which is not in allowed channels list",
                )
            end
        end
    end

    # Check global channels
    disallowed = filter(c -> c.name ∉ allowed_channels, channels)
    if !isempty(disallowed)
        if dry_run
            return false
        end
        error(
            "The following channels are not in the allowed list: $(join(map(c->c.name, disallowed), ", "))",
        )
    end

    return true
end

function _resolve_find_dependencies(io, load_path)
    packages = Dict{String,Dict{String,PkgSpec}}() # name -> depsfile -> spec
    channels = ChannelSpec[]
    pip_packages = Dict{String,Dict{String,PipPkgSpec}}() # name -> depsfile -> spec
    extra_path = String[]
    unresolved_path = String[]
    parsed = Set{String}()
    dev_parsed = Set{String}()
    orig_project = Pkg.project().path
    function process_file(fn; env = nothing, dev = false)
        isfile(fn) || return
        if dev
            fn in dev_parsed && return
        else
            fn in parsed && return
        end
        push!(parsed, fn)
        dev && push!(dev_parsed, fn)
        if env !== nothing && env ∉ load_path && env ∉ extra_path
            push!(extra_path, env)
        end
        _log(io, "Found $(dev ? "dev " : "")dependencies: $fn")
        pkgs, chans, pippkgs = read_parsed_deps(fn; dev)
        for pkg in pkgs
            if pkg.name == "libstdcxx-ng" && pkg.version == "<=julia"
                version = _compatible_libstdcxx_ng_version()
                version === nothing && continue
                pkg = PkgSpec(pkg; version)
            end
            if pkg.name == "libstdcxx" && pkg.version == "<=julia"
                version = _compatible_libstdcxx_version()
                version === nothing && continue
                pkg = PkgSpec(pkg; version)
            end
            if pkg.name == "openssl" && pkg.version == "<=julia"
                version = _compatible_openssl_version()
                version === nothing && continue
                pkg = PkgSpec(pkg; version)
            end
            get!(Dict{String,PkgSpec}, packages, pkg.name)[fn] = pkg
        end
        if isempty(chans)
            push!(channels, ChannelSpec("conda-forge"))
        else
            append!(channels, chans)
        end
        for pkg in pippkgs
            get!(Dict{String,PipPkgSpec}, pip_packages, pkg.name)[fn] = pkg
        end
    end
    function process_env(env; dev = false)
        dir = isfile(env) ? dirname(env) : isdir(env) ? env : return
        process_file(joinpath(dir, "CondaPkg.toml"); env, dev)
    end
    function process_proj(proj)
        process_env(proj.path; dev = proj.ispackage)
    end
    function process_dep(dep)
        process_env(dep.source, dev = dep.is_tracking_path)
    end
    try
        for proj in dedupepaths(load_path)
            Pkg.activate(proj; io = devnull)
            project = Pkg.project()
            process_proj(project)

            if !isfile(project.path) ||
               isnothing(Base.project_file_manifest_path(project.path))
                push!(unresolved_path, project.path)
            else
                foreach(process_dep, values(Pkg.dependencies()))
            end
        end
    finally
        Pkg.activate(orig_project; io = devnull)
    end
    if isempty(channels)
        push!(channels, ChannelSpec("conda-forge"))
    end
    (packages, channels, pip_packages, extra_path, unresolved_path)
end

# Recognise numeric bounds which prove that every alternative is below GCC 15.
# Unknown Conda match syntax is left to the solver rather than guessed at.
function _resolve_excludes_libstdcxx15(version)
    all(split(version, '|')) do alternative
        any(split(alternative, ',')) do constraint
            m = match(r"^\s*(<=|<|==|=)?\s*([0-9]+(?:\.[0-9]+)*)(\.\*)?\s*$", constraint)
            m === nothing && return false
            op, number, wildcard = m.captures
            v = try
                VersionNumber(number)
            catch
                return false
            end
            if op == "<" && wildcard === nothing
                return v <= v"15"
            elseif op in ("<=", "==", "=", nothing)
                return v < v"15"
            end
            return false
        end
    end
end

# The **bundled-or-separate** libpython build marker means that an embedding package
# needs Python's shared library, whether bundled with Python or installed separately.
# conda-forge split it into libpython for Python 3.15; backports to older Python
# versions depend on libpython automatically, while older builds still bundle it.
# The new Linux libpython builds require libstdcxx >=15, which can conflict with
# the <=julia runtime bound. In that case, drop only marked requirements and cap
# Python below 3.15 (including prereleases), letting the solver find an older build.
# Ordinary libpython requirements remain mandatory and may still cause a conflict.
#
# Require an explicit conda-forge channel on marked libpython requirements, since
# that package name may have a different meaning elsewhere. Published Python
# builds from anaconda and pkgs/main bundle the shared library, so remove marked
# requirements when Python explicitly selects either provider, without a version
# cap. Reject conflicting/unknown Python providers. Otherwise pin unset Python
# channels to conda-forge so the solver cannot choose different packaging.
# Run after <=julia expansion but before channel mapping, so mirrors work too.
# On macOS retain libpython; on Windows it is empty and Python provides the DLL.
function _resolve_libpython!(packages; linux = Sys.islinux())
    python = get(packages, "python", Dict{String,PkgSpec}())
    libpython = get(packages, "libpython", Dict{String,PkgSpec}())
    marked = filter(p -> p.second.build == "**bundled-or-separate**", collect(libpython))
    for (fn, pkg) in marked
        pkg.channel == "conda-forge" || error(
            "libpython build **bundled-or-separate** requires an explicit conda-forge channel ($fn)",
        )
    end
    if !isempty(marked)
        isempty(python) && error("libpython build **bundled-or-separate** requires a python dependency")
        python_channels = unique([p.channel for p in values(python) if !isempty(p.channel)])
        length(python_channels) <= 1 || error("multiple channels specified for package 'python'")
        channel = isempty(python_channels) ? "conda-forge" : only(python_channels)
        if channel in ("anaconda", "pkgs/main")
            for (fn, _) in marked
                delete!(libpython, fn)
            end
            isempty(libpython) && delete!(packages, "libpython")
            return packages
        end
        channel == "conda-forge" || error(
            "libpython build **bundled-or-separate** requires python from conda-forge, anaconda or pkgs/main",
        )
        fallback = linux && any(("libstdcxx", "libstdcxx-ng")) do name
            pkgs = get(packages, name, Dict{String,PkgSpec}())
            specs = collect(values(pkgs))
            all(p -> p.channel in ("", "conda-forge"), specs) &&
                !isempty(specs) && _resolve_excludes_libstdcxx15(
                    reduce(_resolve_merge_versions, (p.version for p in specs)),
                )
        end
        for (fn, pkg) in marked
            if fallback
                delete!(libpython, fn)
            else
                libpython[fn] = PkgSpec(pkg; build = "")
            end
        end
        isempty(libpython) && delete!(packages, "libpython")
        # Keep file-sourced Python specs intact for diagnostics. A separate internal
        # requirement pins the provider and, when needed, caps the version; ordinary
        # dependency merging intersects it with all user/package requirements.
        python["<internal:libpython>"] = PkgSpec(
            "python";
            channel = "conda-forge",
            version = fallback ? "<3.15.0a0" : "",
        )
    end
    return packages
end

# **cpython** is a provider-independent request for CPython rather than PyPy.
# Translate it to conda-forge's build glob; anaconda and pkgs/main already provide
# CPython without a build selector. Prefer explicit Python channels over the
# ordered environment channels when choosing a provider for an unset channel.
# Run before channel mapping because these build conventions belong to the
# original providers, even when their packages are fetched through mirrors.
function _resolve_python!(packages, channels)
    python = get(packages, "python", Dict{String,PkgSpec}())
    any(pkg.build == "**cpython**" for pkg in values(python)) || return packages
    supported_channels = ("conda-forge", "anaconda", "pkgs/main")
    candidate_channels = String[pkg.channel for pkg in values(python)]
    append!(candidate_channels, (c.name for c in channels))
    filter!(c -> c in supported_channels, candidate_channels)
    isempty(candidate_channels) && error(
        "can currently only install cpython from conda-forge, anaconda or pkgs/main channel",
    )
    for (fn, pkg) in python
        pkg.build == "**cpython**" || continue
        channel = isempty(pkg.channel) ? first(candidate_channels) : pkg.channel
        channel in supported_channels || error(
            "can currently only install cpython from conda-forge, anaconda or pkgs/main channel",
        )
        build = channel == "conda-forge" ? "*cp*" : "" # "cpython" or "cp313"
        python[fn] = PkgSpec(pkg; channel, build)
    end
    return packages
end

function _resolve_merge_packages(packages, channels)
    specs = PkgSpec[]
    for (name, pkgs) in packages
        @assert length(pkgs) > 0
        # now merge packages with the same name
        version = ""
        channel = ""
        build = ""
        for (fn, pkg) in pkgs
            @assert pkg.name == name
            if pkg.version != ""
                if version == ""
                    version = pkg.version
                else
                    version = _resolve_merge_versions(version, pkg.version)
                end
            end
            if pkg.channel != ""
                if channel == ""
                    channel = pkg.channel
                elseif channel != pkg.channel
                    error("multiple channels specified for package '$name'")
                end
            end
            if pkg.build != ""
                if build == ""
                    build = pkg.build
                elseif build != pkg.build
                    error("multiple builds specified for package '$name'")
                end
            end
        end
        push!(specs, PkgSpec(name, version = version, channel = channel, build = build))
    end
    sort!(specs, by = x -> x.name)
end

function _resolve_merge_versions(v1, v2)
    parts1 = split(v1, "|")
    parts2 = split(v2, "|")
    parts = ["$(strip(part1)), $(strip(part2))" for part1 in parts1 for part2 in parts2]
    join(parts, " | ")
end

function abspathurl(args...)
    path = abspath(args...)
    if Sys.iswindows()
        path = replace(path, '\\' => '/')
        @assert !startswith(path, "/") # TODO: handle \\machine\... paths
        path = "/$path"
    else
        @assert startswith(path, "/")
    end
    return "file://$path"
end

# Inverse of abspathurl: convert a file:// URL (as produced by abspathurl) back to a local path
function pathfromurl(url::AbstractString)
    startswith(url, "file://") || error("not a file:// url: $url")
    # strip the "file://" prefix
    path = url[8:end]
    if Sys.iswindows()
        # abspathurl on Windows prepends a leading "/" before "C:/...".
        startswith(path, "/") || error("not supported")
        path = path[2:end]
        path = replace(path, '/' => '\\')
    end
    return path
end

function _resolve_merge_pip_packages(packages)
    specs = PipPkgSpec[]
    for (name, pkgs) in packages
        @assert length(pkgs) > 0
        versions = String[]
        urls = String[]
        binary = ""
        extras = String[]
        editable = false
        for (fn, pkg) in pkgs
            @assert pkg.name == name
            if startswith(pkg.version, "@")
                url = strip(pkg.version[2:end])
                if startswith(url, ".")
                    url = abspathurl(dirname(fn), url)
                end
                push!(urls, url)
            elseif pkg.version != ""
                push!(versions, pkg.version)
            end
            if pkg.binary != ""
                if binary in ("", pkg.binary)
                    binary = pkg.binary
                else
                    error(
                        "$(binary)-binary and $(pkg.binary)-binary both specified for pip package '$name'",
                    )
                end
            end
            append!(extras, pkg.extras)
            editable |= pkg.editable
        end
        sort!(unique!(urls))
        sort!(unique!(versions))
        sort!(unique!(extras))
        if isempty(urls)
            version = join(versions, ",")
        elseif isempty(versions)
            length(urls) == 1 || error(
                "multiple direct references ('@ ...') given for pip package '$name': $urls (from $pkgs)",
            )
            version = "@ $(urls[1])"
        else
            error(
                "direct references ('@ ...') and version specifiers both given for pip package '$name'",
            )
        end
        push!(
            specs,
            PipPkgSpec(
                name,
                version = version,
                binary = binary,
                extras = extras,
                editable = editable,
            ),
        )
    end
    sort!(specs, by = x -> x.name)
end

function _resolve_diff(old_specs, new_specs)
    # group by package name
    old_dict = Dict{String,Set{PkgSpec}}()
    for spec in old_specs
        push!(get!(Set{PkgSpec}, old_dict, spec.name), spec)
    end
    new_dict = Dict{String,Set{PkgSpec}}()
    for spec in new_specs
        push!(get!(Set{PkgSpec}, new_dict, spec.name), spec)
    end
    # find changes
    removed = collect(String, setdiff(keys(old_dict), keys(new_dict)))
    added = collect(String, setdiff(keys(new_dict), keys(old_dict)))
    changed = String[
        k for k in intersect(keys(old_dict), keys(new_dict)) if old_dict[k] != new_dict[k]
    ]
    # don't remove pip, this avoids some flip-flopping when removing pip packages
    filter!(x -> x != "pip", removed)
    return (removed, changed, added)
end

function _resolve_pip_diff(old_specs, new_specs)
    # make dicts
    old_dict = Dict{String,PipPkgSpec}(spec.name => spec for spec in old_specs)
    new_dict = Dict{String,PipPkgSpec}(spec.name => spec for spec in new_specs)
    # find changes
    removed = collect(String, setdiff(keys(old_dict), keys(new_dict)))
    added = collect(String, setdiff(keys(new_dict), keys(old_dict)))
    changed = String[
        k for k in intersect(keys(old_dict), keys(new_dict)) if old_dict[k] != new_dict[k]
    ]
    return (removed, changed, added)
end

function _verbosity_flags(n = getpref_verbosity())
    n < 0 ? ["-" * "q"^(-n)] : n > 0 ? ["-" * "v"^n] : String[]
end

function _resolve_conda_remove_all(io, conda_env)
    vrb = _verbosity_flags()
    cmd = conda_cmd(`remove $vrb -y -p $conda_env --all`, io = io)
    flags = append!(["-y", "--all"], vrb)
    _run(io, cmd, "Removing environment", flags = flags)
    nothing
end

function _resolve_conda_install(io, conda_env, specs, channels; create = false)
    (length(specs) == 0 && !create) && return  # installing 0 packages is invalid
    args = String[]
    for spec in specs
        push!(args, specstr(spec))
    end
    for channel in channels
        push!(args, "-c", specstr(channel))
    end

    # Set channel priority
    priority = getpref_channel_priority()
    if priority == "disabled"
        pushfirst!(args, "--no-channel-priority")
    elseif priority == "strict"
        pushfirst!(args, "--strict-channel-priority")
    else
        @assert priority == "flexible"
        # flexible is the default, no flag needed
    end

    vrb = _verbosity_flags()
    cmd = conda_cmd(
        `$(create ? "create" : "install") $vrb -y -p $conda_env --override-channels $args`,
        io = io,
    )
    flags = append!(
        ["-y", "--override-channels", "--no-channel-priority", "--strict-channel-priority"],
        vrb,
    )
    _run(io, cmd, create ? "Creating environment" : "Installing packages", flags = flags)
    nothing
end

function _resolve_conda_remove(io, conda_env, pkgs)
    vrb = _verbosity_flags()
    cmd = conda_cmd(`remove $vrb -y -p $conda_env $pkgs`, io = io)
    flags = append!(["-y"], vrb)
    _run(io, cmd, "Removing packages", flags = flags)
    nothing
end

function _pip_cmd(backend::Symbol)
    if backend == :uv
        uv = which("uv")
        uv === nothing && error("uv not installed")
        return `$uv pip`
    else
        @assert backend == :pip
        pip = which("pip")
        pip === nothing && error("pip not installed")
        return `$pip`
    end
end

function _resolve_pip_install(io, pip_specs, load_path, backend)
    args = String[]
    for spec in pip_specs
        if spec.binary == "only"
            push!(args, "--only-binary", spec.name)
        elseif spec.binary == "no"
            push!(args, "--no-binary", spec.name)
        end
        if spec.editable
            # remove the @ from the beginning of the path.
            url = replace(spec.version, r"@\s*" => "")
            if !isempty(spec.extras)
                url *= "[" * join(spec.extras, ",") * "]"
            end
            push!(args, "--editable", url)
        end
    end
    for spec in pip_specs
        if !spec.editable
            push!(args, specstr(spec))
        end
    end
    vrb = _verbosity_flags()
    flags = vrb
    old_load_path = STATE.load_path
    try
        STATE.resolved = true
        STATE.load_path = load_path
        withenv() do
            pip = _pip_cmd(backend)
            cmd = `$pip install $vrb $args`
            _run(io, cmd, "Installing Pip packages", flags = flags)
        end
    finally
        STATE.resolved = false
        STATE.load_path = old_load_path
    end
    nothing
end

function _resolve_pip_remove(io, pkgs, load_path, backend)
    vrb = _verbosity_flags()
    flags = append!(["-y"], vrb)
    old_load_path = STATE.load_path
    try
        STATE.resolved = true
        STATE.load_path = load_path
        withenv() do
            pip = _pip_cmd(backend)
            if backend == :uv
                cmd = `$pip uninstall $vrb $pkgs`
            else
                cmd = `$pip uninstall -y $vrb $pkgs`
            end
            _run(io, cmd, "Removing Pip packages", flags = flags)
        end
    finally
        STATE.resolved = false
        STATE.load_path = old_load_path
    end
    nothing
end

function _log(printfunc::Function, io::IO, args...; label = "CondaPkg", opts...)
    printstyled(io, lpad(label, 12), " ", color = :green, bold = true)
    printfunc(io, args...; opts...)
    println(io)
    flush(io)
end

function _log(io::IO, args...; opts...)
    _log(printstyled, io, args...; opts...)
end

function _cmdlines(cmd, flags)
    lines = String[]
    isarg = false
    for x in cmd.exec
        if isarg
            lines[end] *= " $x"
            isarg = false
        else
            push!(lines, x)
            isarg = length(lines) > 1 && startswith(x, "-") && x ∉ flags
        end
    end
    lines
end

function _logblock(io::IO, lines; kw...)
    lines = collect(String, lines)
    for (i, line) in enumerate(lines)
        pre = i == length(lines) ? "└ " : "│ "
        _log(io, label = "") do io
            print(io, pre)
            printstyled(io, line; kw...)
        end
    end
end

function _run(io::IO, cmd::Cmd, args...; flags = String[])
    _log(io, args...)
    if getpref_verbosity() ≥ 0
        lines = _cmdlines(cmd, flags)
        _logblock(io, lines, color = :light_black)
    end
    run(cmd)
end

function resolve(;
    force::Bool = false,
    io::IO = stderr,
    interactive::Bool = false,
    dry_run::Bool = false,
)
    # if frozen, do nothing
    STATE.frozen && return
    # if backend is Null, assume resolved
    back = backend()
    if back === :Null
        @debug "using the null backend"
        interactive && _log(io, "Using the Null backend, nothing to do")
        STATE.resolved = true
        return
    end
    # skip resolving if already resolved and LOAD_PATH unchanged
    # this is a very fast check which avoids touching the file system
    load_path = Base.load_path()
    if !force && STATE.resolved && STATE.load_path == load_path
        @debug "already resolved (fast path)"
        interactive && _log(io, "Dependencies already up to date (resolved)")
        return
    end
    STATE.resolved = false
    STATE.load_path = load_path
    # find the topmost env in the load_path which depends on CondaPkg
    top_env = _resolve_top_env(load_path)
    STATE.meta_dir = meta_dir = joinpath(top_env, ".CondaPkg")
    conda_env = getpref_env()
    if back === :Current
        conda_env = get(ENV, "CONDA_PREFIX", "")
        conda_env != "" || error(
            "CondaPkg is using the Current backend, but you are not in a Conda environment",
        )
        shared = true
    elseif conda_env == ""
        if back in CONDA_BACKENDS
            conda_env = joinpath(meta_dir, "env")
        elseif back in PIXI_BACKENDS
            conda_env = joinpath(meta_dir, ".pixi", "envs", "default")
        else
            error("this is a bug")
        end
        shared = false
    elseif !(back in CONDA_BACKENDS)
        error("cannot set env preference with $back backend")
    elseif startswith(conda_env, "@")
        conda_env_name = conda_env[2:end]
        conda_env_name == "" && error("shared env name cannot be empty")
        any(c -> c in ('\\', '/', '@', '#'), conda_env_name) &&
            error("shared env name cannot include special characters")
        conda_env = joinpath(Base.DEPOT_PATH[1], "conda_environments", conda_env_name)
        shared = true
    else
        if !isabspath(conda_env)
            conda_env = joinpath(dirname(Base.active_project()), conda_env)
        end
        occursin(".CondaPkg", conda_env) &&
            error("shared env must not be an existing .CondaPkg, select another directory")
        shared = true
    end
    STATE.conda_env = conda_env
    STATE.shared = shared
    meta_file = joinpath(meta_dir, "meta")
    lock_file = joinpath(meta_dir, "lock")
    # grap a file lock so only one process can resolve this environment at a time
    mkpath(meta_dir)
    lock = try
        Pidfile.mkpidlock(lock_file; wait = false)
    catch
        @info "CondaPkg: Waiting for lock to be freed. You may delete this file if no other process is resolving." lock_file
        Pidfile.mkpidlock(lock_file; wait = true)
    end
    try
        # skip resolving if nothing has changed since the metadata was updated
        if !force && _resolve_can_skip_1(conda_env, load_path, meta_file)
            @debug "already resolved"
            STATE.resolved = true
            interactive && _log(io, "Dependencies already up to date")
            return
        end
        # find all dependencies
        (packages, channels, pip_packages, extra_path, unresolved_path) =
            _resolve_find_dependencies(io, load_path)

        # validate channels against allowed list
        if !_resolve_check_allowed_channels(
            io,
            packages,
            channels,
            getpref_allowed_channels(),
            dry_run,
        )
            dry_run && return
        end

        # order channels according to preferences
        _resolve_order_channels!(channels, getpref_channel_order())

        # Interpret provider conventions before mapping channels to mirrors.
        _resolve_libpython!(packages)
        _resolve_python!(packages, channels)

        # apply channel mapping
        _resolve_map_channels!(channels, packages, getpref_channel_mapping())

        # install pip if there are pip packages to install
        pip_backend = getpref_pip_backend()
        if !isempty(pip_packages)
            if pip_backend == :pip
                if !haskey(packages, "pip")
                    if !any(c.name in ("conda-forge", "anaconda") for c in channels)
                        push!(channels, ChannelSpec("conda-forge"))
                    end
                end
                get!(Dict{String,PkgSpec}, packages, "pip")["<internal>"] =
                    PkgSpec("pip", version = ">=22.0.0")
            else
                @assert pip_backend == :uv
                if !haskey(packages, "uv")
                    if !any(c.name in ("conda-forge",) for c in channels)
                        push!(channels, ChannelSpec("conda-forge"))
                    end
                end
                get!(Dict{String,PkgSpec}, packages, "uv")["<internal>"] =
                    PkgSpec("uv", version = ">=0.4")
                if !haskey(packages, "python")
                    # uv will not detect the conda environment if python is not installed
                    get!(Dict{String,PkgSpec}, packages, "python")["<internal>"] =
                        PkgSpec("python")
                end
            end
        end
        # merge dependencies
        specs = _resolve_merge_packages(packages, channels)
        # merge pip dependencies
        pip_specs = _resolve_merge_pip_packages(pip_packages)
        # find what has changed
        meta = isfile(meta_file) ? open(read_meta, meta_file) : nothing
        if meta === nothing
            removed_pkgs = String[]
            changed_pkgs = String[]
            added_pkgs = unique!(String[x.name for x in specs])
            removed_pip_pkgs = String[]
            changed_pip_pkgs = String[]
            added_pip_pkgs = unique!(String[x.name for x in pip_specs])
        else
            removed_pkgs, changed_pkgs, added_pkgs = _resolve_diff(meta.packages, specs)
            removed_pip_pkgs, changed_pip_pkgs, added_pip_pkgs =
                _resolve_pip_diff(meta.pip_packages, pip_specs)
        end
        changes = sort([
            (i > 3 ? "$pkg (pip)" : pkg, mod1(i, 3)) for (i, pkgs) in enumerate([
                added_pkgs,
                changed_pkgs,
                removed_pkgs,
                added_pip_pkgs,
                changed_pip_pkgs,
                removed_pip_pkgs,
            ]) for pkg in pkgs
        ])
        dry_run |= getpref_offline()
        if !isempty(changes)
            _log(
                io,
                dry_run ? "Offline mode, these changes are not resolved" :
                "Resolving changes",
            )
            for (pkg, i) in changes
                char = i == 1 ? "+" : i == 2 ? "~" : "-"
                color = i == 1 ? :green : i == 2 ? :yellow : :red
                _log(io, char, " ", pkg, label = "", color = color)
            end
        end
        if back in CONDA_BACKENDS
            # install/uninstall packages
            if !force && meta !== nothing && _resolve_env_is_clean(conda_env, meta)
                # the state is sufficiently clean that we can modify the existing conda environment
                changed = false
                if !isempty(removed_pip_pkgs) && !shared
                    dry_run && return
                    changed = true
                    _resolve_pip_remove(io, removed_pip_pkgs, load_path, pip_backend)
                end
                if !isempty(removed_pkgs) && !shared
                    dry_run && return
                    changed = true
                    _resolve_conda_remove(io, conda_env, removed_pkgs)
                end
                if !isempty(specs) && (
                    !isempty(added_pkgs) ||
                    !isempty(changed_pkgs) ||
                    (meta.channels != channels) ||
                    changed
                )
                    dry_run && return
                    changed = true
                    _resolve_conda_install(io, conda_env, specs, channels)
                end
                if !isempty(pip_specs) &&
                   (!isempty(added_pip_pkgs) || !isempty(changed_pip_pkgs) || changed)
                    dry_run && return
                    changed = true
                    _resolve_pip_install(io, pip_specs, load_path, pip_backend)
                end
                changed || _log(io, "Dependencies already up to date")
            else
                # the state is too dirty, recreate the conda environment from scratch
                dry_run && return
                # remove environment
                mkpath(meta_dir)
                create = true
                if isdir(conda_env)
                    if shared
                        create = false
                    else
                        _resolve_conda_remove_all(io, conda_env)
                    end
                end
                # create conda environment
                _resolve_conda_install(io, conda_env, specs, channels; create = create)
                # install pip packages
                isempty(pip_specs) ||
                    _resolve_pip_install(io, pip_specs, load_path, pip_backend)
            end
        elseif back in PIXI_BACKENDS
            dry_run && return
            cd(meta_dir) do
                # remove existing files that might confuse pixi
                Base.rm(joinpath(meta_dir, "pixi.toml"), force = true)
                Base.rm(joinpath(meta_dir, "pyproject.toml"), force = true)
                force && Base.rm(joinpath(meta_dir, "pixi.lock"), force = true)
                # write .pixi/config.toml
                configtomlpath = joinpath(meta_dir, ".pixi", "config.toml")
                configtoml = Dict{String,Any}()
                configtomlstr = sprint(TOML.print, configtoml)
                mkpath(dirname(configtomlpath))
                write(configtomlpath, configtomlstr)
                # initialise pixi
                vrb = getpref_verbosity()
                vrb_flags = _verbosity_flags(vrb)
                _run(
                    io,
                    pixi_cmd(`init $vrb_flags --format pixi $meta_dir`),
                    "Initialising pixi",
                    flags = vrb_flags,
                )
                pixitomlpath = joinpath(meta_dir, "pixi.toml")
                _run(
                    io,
                    pixi_cmd(`workspace platform add $vrb_flags --manifest-path $pixitomlpath --auto-detect`),
                    "Detecting platform",
                    flags = [vrb_flags; "--auto-detect"],
                )
                # load pixi.toml
                pixitoml = open(TOML.parse, pixitomlpath)
                # new pixi.toml
                channel_priority = getpref_channel_priority()
                if channel_priority == "flexible"
                    channel_priority = "strict"
                end
                # earlier versions of `pixi init` (pixi < v0.43.0) created
                # [project] instead of [workspace]
                pixiworkspacekey = haskey(pixitoml, "project") ? "project" : "workspace"
                pixiworkspace = pixitoml[pixiworkspacekey]
                pixitoml = Dict{String,Any}(
                    pixiworkspacekey => Dict{String,Any}(
                        "name" => ".CondaPkg",
                        "description" => "automatically generated by CondaPkg.jl",
                        "platforms" => pixiworkspace["platforms"][1:1],
                        "channels" => String[specstr(channel) for channel in channels],
                        "channel-priority" => channel_priority,
                    ),
                    "dependencies" =>
                        Dict{String,Any}(spec.name => pixispec(spec) for spec in specs),
                )
                if !isempty(pip_specs)
                    pixitoml["pypi-dependencies"] =
                        Dict{String,Any}(spec.name => pixispec(spec) for spec in pip_specs)
                end
                pixipypinobinary = String[]
                pixipypinobuild = String[]
                for spec in pip_specs
                    if spec.binary == "no"
                        push!(pixipypinobinary, spec.name)
                    elseif spec.binary == "only"
                        push!(pixipypinobuild, spec.name)
                    elseif spec.binary != ""
                        error("this is a bug")
                    end
                end
                if !isempty(pixipypinobinary)
                    get!(Dict{String,Any}, pixitoml, "pypi-options")["no-binary"] = pixipypinobinary
                end
                if !isempty(pixipypinobuild)
                    get!(Dict{String,Any}, pixitoml, "pypi-options")["no-build"] = pixipypinobuild
                end
                pixitomlstr = sprint(TOML.print, pixitoml)
                write(pixitomlpath, pixitomlstr)
                _log(io, "Wrote $pixitomlpath")
                if vrb ≥ 0
                    _logblock(io, eachline(pixitomlpath), color = :light_black)
                end
                if force
                    _run(
                        io,
                        pixi_cmd(`update $vrb_flags --manifest-path $pixitomlpath`),
                        "Updating packages",
                        flags = vrb_flags,
                    )
                end
                _run(
                    io,
                    pixi_cmd(`install $vrb_flags --manifest-path $pixitomlpath`),
                    "Installing packages",
                    flags = vrb_flags,
                )
            end
        else
            error("this is a bug")
        end
        # save metadata
        meta = Meta(
            timestamp = time(),
            conda_env = conda_env,
            load_path = load_path,
            extra_path = extra_path,
            unresolved_path = unresolved_path,
            version = VERSION,
            backend = back,
            packages = specs,
            channels = channels,
            pip_packages = pip_specs,
        )
        open(io -> write_meta(io, meta), meta_file, "w")
        # all done
        STATE.resolved = true
        return
    finally
        close(lock)
    end
end

function is_resolved()
    resolve(io = devnull, dry_run = true)
    STATE.resolved
end

function update()
    resolve(force = true, interactive = true)
end
