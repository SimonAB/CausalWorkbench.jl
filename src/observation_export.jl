# SPDX-License-Identifier: MIT

const _OBS_PUBLIC_STRIP_KEYS = Set([
    "ids",
    "subject_ids",
    "subject_id",
    "rows",
    "data",
    "records",
    "raw",
    "raw_csv",
    "raw_data",
    "csv",
    "csv_text",
    "table",
    "influence",
    "influences",
    "contributions",
    "subject_contributions",
    "ic",
    "path",
    "filepath",
    "file_path",
    "source_path",
    "csv_path",
    "filename",
    "file",
])

struct _ObsOmitValue end
const _OBS_OMIT = _ObsOmitValue()

function _looks_like_observation_path(s::AbstractString)
    st = strip(s)
    isempty(st) && return false
    is_url = occursin(r"^https?://"i, st)
    if !is_url
        (startswith(st, "/") || startswith(st, "~/") || startswith(st, "~\\")) && return true
        occursin(r"^[A-Za-z]:[\\/]", st) && return true
        occursin(r"(?:^|[\s\"'`(=])(?:/|~/)[^\s\"'`)]+/[^\s\"'`)]*"i, st) && return true
    end
    occursin(r"\.(csv|tsv|parquet|feather|arrow|xlsx|rds|rda|jld2)\b"i, st) && return true
    return false
end

function _sanitise_observation_probabilities(p)
    p === nothing && return nothing
    if p isa NamedTuple && hasproperty(p, :values) && p.values isa AbstractMatrix
        ranges = [collect(Float64, extrema(col)) for col in eachcol(p.values)]
        return (;
            source = string(p.source),
            ranges = _sanitise_observation_value(ranges),
        )
    elseif p isa AbstractDict
        vals = get(p, "values", get(p, :values, nothing))
        src = get(p, "source", get(p, :source, nothing))
        if vals isa AbstractMatrix
            ranges = [collect(Float64, extrema(col)) for col in eachcol(vals)]
            return Dict{String, Any}(
                "source" => src === nothing ? nothing : string(src),
                "ranges" => _sanitise_observation_value(ranges),
            )
        end
        out = Dict{String, Any}()
        for (k, v) in p
            ks = lowercase(string(k))
            (ks == "values" || ks in _OBS_PUBLIC_STRIP_KEYS) && continue
            sv = _sanitise_observation_value(v)
            sv === _OBS_OMIT && continue
            out[string(k)] = sv
        end
        return out
    elseif p isa NamedTuple
        pairs_out = Pair{Symbol, Any}[]
        for (k, v) in pairs(p)
            ks = lowercase(string(k))
            (ks == "values" || ks in _OBS_PUBLIC_STRIP_KEYS) && continue
            sv = _sanitise_observation_value(v)
            sv === _OBS_OMIT && continue
            push!(pairs_out, Symbol(k) => sv)
        end
        return (; pairs_out...)
    end
    return _sanitise_observation_value(p)
end

function _summarise_eligibility_entries(entries)
    entries === nothing && return Any[]
    out = Any[]
    for entry in entries
        mask_raw = hasproperty(entry, :mask) ? entry.mask :
            (entry isa AbstractDict ? get(entry, "mask", get(entry, :mask, Any[])) : Any[])
        mask_vec = [collect(Bool, m) for m in mask_raw]
        obs_counts = if hasproperty(entry, :observed) && entry.observed isa AbstractMatrix
            vec(sum(entry.observed; dims = 1))
        elseif hasproperty(entry, :observed_counts)
            collect(Int, entry.observed_counts)
        elseif entry isa AbstractDict && haskey(entry, "observed_counts")
            collect(Int, entry["observed_counts"])
        elseif entry isa AbstractDict && haskey(entry, :observed_counts)
            collect(Int, entry[:observed_counts])
        else
            nothing
        end
        ref_counts = if hasproperty(entry, :reference) && entry.reference isa AbstractMatrix
            vec(sum(entry.reference; dims = 1))
        elseif hasproperty(entry, :reference_counts)
            collect(Int, entry.reference_counts)
        elseif entry isa AbstractDict && haskey(entry, "reference_counts")
            collect(Int, entry["reference_counts"])
        elseif entry isa AbstractDict && haskey(entry, :reference_counts)
            collect(Int, entry[:reference_counts])
        else
            nothing
        end
        push!(out, (; mask = mask_vec, observed_counts = obs_counts, reference_counts = ref_counts))
    end
    return out
end

function _sanitise_observation_eligibility(e)
    e === nothing && return nothing
    if e isa NamedTuple && hasproperty(e, :observed) && e.observed isa AbstractMatrix
        return (;
            subjects = size(e.observed, 1),
            observed_counts = vec(sum(e.observed; dims = 1)),
            filtered = _summarise_eligibility_entries(hasproperty(e, :filtered) ? e.filtered : nothing),
            missing_exact = _summarise_eligibility_entries(hasproperty(e, :missing_exact) ? e.missing_exact : nothing),
        )
    elseif e isa AbstractDict
        obs = get(e, "observed", get(e, :observed, nothing))
        if obs isa AbstractMatrix
            return Dict{String, Any}(
                "subjects" => size(obs, 1),
                "observed_counts" => vec(sum(obs; dims = 1)),
                "filtered" => _summarise_eligibility_entries(get(e, "filtered", get(e, :filtered, nothing))),
                "missing_exact" => _summarise_eligibility_entries(get(e, "missing_exact", get(e, :missing_exact, nothing))),
            )
        end
    end
    return _sanitise_observation_value(e)
end

function _should_strip_obs_key(k, v)
    ks = lowercase(string(k))
    ks in _OBS_PUBLIC_STRIP_KEYS && return true
    occursin("subject_id", ks) && return true
    # `subjects` is an aggregate count when Integer (e.g. diagnostics.checks.subjects),
    # and a list of subject records/IDs when non-Integer.
    ks == "subjects" && !(v isa Integer) && return true
    return false
end

function _sanitise_observation_value(x)
    x === nothing && return nothing
    x isa Missing && return nothing
    x isa DataFrames.AbstractDataFrame && return _OBS_OMIT
    x isa BitMatrix && return _OBS_OMIT
    x isa BitVector && return collect(Bool, x)
    x isa NodeID && return _looks_like_observation_path(x.value) ? _OBS_OMIT : x.value
    x isa Symbol && return _looks_like_observation_path(string(x)) ? _OBS_OMIT : string(x)
    if x isa AbstractString
        return _looks_like_observation_path(x) ? _OBS_OMIT : String(x)
    elseif x isa AbstractFloat
        return isfinite(x) ? Float64(x) : nothing
    elseif x isa Bool || x isa Integer
        return x
    elseif x isa Real
        fx = Float64(x)
        return isfinite(fx) ? fx : nothing
    elseif x isa CausalDynamics.ObservationMask
        n = size(x.observed, 1)
        rec = vec(sum(x.observed; dims = 1))
        return (;
            columns = string.(x.columns),
            time_indexed = x.time_indexed,
            subjects = n,
            recorded = rec,
            observation_rates = n > 0 ? rec ./ n : Float64[],
        )
    elseif x isa AbstractMatrix
        rows = Any[]
        for row in eachrow(x)
            r = Any[]
            for item in row
                sv = _sanitise_observation_value(item)
                push!(r, sv === _OBS_OMIT ? nothing : sv)
            end
            push!(rows, r)
        end
        return rows
    elseif x isa AbstractVector || x isa Tuple
        out = Any[]
        for item in x
            sv = _sanitise_observation_value(item)
            sv === _OBS_OMIT && continue
            push!(out, sv)
        end
        return out
    elseif x isa NamedTuple
        pairs_out = Pair{Symbol, Any}[]
        for (k, v) in pairs(x)
            _should_strip_obs_key(k, v) && continue
            ks = lowercase(string(k))
            sv = if ks == "probabilities"
                _sanitise_observation_probabilities(v)
            elseif ks == "eligibility"
                _sanitise_observation_eligibility(v)
            else
                _sanitise_observation_value(v)
            end
            sv === _OBS_OMIT && continue
            push!(pairs_out, Symbol(k) => sv)
        end
        return (; pairs_out...)
    elseif x isa AbstractDict
        use_sym = x isa AbstractDict{Symbol}
        out = use_sym ? Dict{Symbol, Any}() : Dict{String, Any}()
        for (k, v) in x
            _should_strip_obs_key(k, v) && continue
            ks = lowercase(string(k))
            sv = if ks == "probabilities"
                _sanitise_observation_probabilities(v)
            elseif ks == "eligibility"
                _sanitise_observation_eligibility(v)
            else
                _sanitise_observation_value(v)
            end
            sv === _OBS_OMIT && continue
            out[use_sym ? Symbol(k) : string(k)] = sv
        end
        return out
    end
    return _sanitise_json(x)
end

"""
    _sanitise_observation_public_payload(payload)

Recursively strip raw subject records, subject identifiers (`subjects`, `ids`,
`subject_ids`, `rows`, `data`), individual influence/contribution arrays (`ic`,
`influence`, `influences`, `contributions`, `subject_contributions`),
subject-level probability/eligibility matrices, and filesystem path strings
from an observation payload before embedding in static widgets or returning over
MCP.
"""
function _sanitise_observation_public_payload(payload)
    res = _sanitise_observation_value(payload)
    return res === _OBS_OMIT ? nothing : res
end

function _package_version_string(mod::Module)
    v = try
        pkgversion(mod)
    catch
        nothing
    end
    return v === nothing ? "unknown" : string(v)
end

function _observation_package_versions()
    return (;
        CausalWorkbench = _package_version_string(CausalWorkbench),
        CausalDynamics = _package_version_string(CausalDynamics),
        CausalTargeted = _package_version_string(CausalTargeted),
    )
end

_is_observation_binding(x) = x isa NamedTuple &&
    hasproperty(x, :data) && hasproperty(x, :mask) && hasproperty(x, :times) &&
    hasproperty(x, :outcomes) && hasproperty(x, :node_map)

function _observation_mapping_summary(binding)
    outcomes_set = Set(binding.outcomes)
    predictions_set = Set(binding.predictions)
    entries = NamedTuple[]
    for ((node, t), col) in sort!(collect(binding.node_map); by = p -> (first(p)[2], first(p)[1].value))
        role = if col in outcomes_set
            "outcome"
        elseif col in predictions_set
            "prediction"
        else
            "auxiliary"
        end
        push!(entries, (; node = node.value, time = Float64(t), column = string(col), role))
    end
    indicators = [
        (; time = Float64(t), column = string(col))
        for (t, col) in sort!(collect(binding.indicators); by = first)
    ]
    return (;
        id_column = string(binding.id),
        outcomes = string.(binding.outcomes),
        predictions = string.(binding.predictions),
        structurally_observed = collect(Int, binding.structurally_observed),
        indicators,
        node_map = entries,
    )
end

function _observation_mask_summary(binding)
    obs = binding.mask.observed
    n = size(obs, 1)
    rec = vec(sum(obs; dims = 1))
    return (;
        subjects = n,
        columns = string.(binding.mask.columns),
        recorded = rec,
        observation_rates = n > 0 ? rec ./ n : Float64[],
        time_indexed = binding.mask.time_indexed,
        structurally_observed = collect(Int, binding.structurally_observed),
        visit_sets = binding.visit_sets,
    )
end

function _observation_estimate_labels(spec)
    spec === nothing && return String[]
    target = spec.target
    if target isa CausalTargeted.VisitMeans
        return [_estimate_name(spec, j) for j in eachindex(spec.times)]
    elseif target isa CausalTargeted.VisitMeanChange
        return [_estimate_name(spec, 1)]
    elseif target isa CausalTargeted.LongitudinalLinearModel
        n_coef = isempty(target.designs) ? 1 : length(first(target.designs)) + 1
        return [_estimate_name(spec, j) for j in 1:n_coef]
    elseif target isa CausalTargeted.PairwiseSlope
        n_coef = length(target.covariates) + 1
        return [_estimate_name(spec, j) for j in 1:n_coef]
    end
    return String[]
end

function _annotate_observation_julia_code(
    code::Union{Nothing, AbstractString},
    times,
    assumptions,
    seed,
    method,
    level,
    correction,
    pkg_versions,
)
    code === nothing && return nothing
    body = strip(String(code))
    isempty(body) && return ""
    lines = String[
        "# Package versions: CausalWorkbench $(pkg_versions.CausalWorkbench), CausalDynamics $(pkg_versions.CausalDynamics), CausalTargeted $(pkg_versions.CausalTargeted)",
        "# Requested method: $(repr(Symbol(method))) | level = $(repr(Float64(level))) | correction = $(repr(Symbol(correction)))" *
        (seed === nothing ? "" : " | seed = $(repr(seed))"),
    ]
    if times !== nothing && !isempty(times)
        push!(lines, "# Model times: $(repr(collect(Float64, times)))")
    end
    if assumptions !== nothing && !isempty(assumptions)
        push!(lines, "# Declared assumptions:")
        for a in assumptions
            a isa AbstractString || continue
            push!(lines, "#   - " * replace(a, '\n' => ' '))
        end
    end
    return join(lines, "\n") * "\n" * body * "\n"
end

function _sc_get(sc, key::Symbol, default = nothing)
    if sc isa NamedTuple
        return hasproperty(sc, key) ? getproperty(sc, key) : default
    elseif sc isa AbstractDict
        return get(sc, key, get(sc, string(key), default))
    end
    return default
end

function _normalise_observation_scenario(
    item,
    idx::Int;
    default_method::Symbol,
    default_level::Real,
    default_correction::Symbol,
    default_experimental::Bool,
    default_conditional_means,
    default_seed::Union{Nothing, Int},
    pkg_versions,
)
    label = nothing
    raw_sc = item
    if item isa Pair
        label = string(first(item))
        raw_sc = last(item)
    end

    if _is_observation_binding(raw_sc)
        sc_name = something(label, "Scenario $idx")
        binding = raw_sc
        sc_method = default_method
        sc_level = Float64(default_level)
        sc_correction = default_correction
        sc_experimental = default_experimental
        sc_cmeans = collect(Symbol, default_conditional_means)
        sc_seed = default_seed
        raw_payload = observation_payload(
            binding;
            method = sc_method,
            level = sc_level,
            correction = sc_correction,
            experimental = sc_experimental,
            conditional_means = sc_cmeans,
        )
        design_summary = nothing
        raw_code = nothing
        explicit_times = nothing
        explicit_mappings = nothing
        explicit_mask_summary = nothing
        explicit_assumptions = nothing
        extra = Dict{String, Any}()
    elseif raw_sc isa NamedTuple || raw_sc isa AbstractDict
        raw_name = _sc_get(raw_sc, :name, _sc_get(raw_sc, :label, nothing))
        sc_name = label !== nothing ? label : (raw_name === nothing ? "Scenario $idx" : string(raw_name))
        binding = _sc_get(raw_sc, :binding, nothing)
        sc_method = Symbol(string(_sc_get(raw_sc, :method, default_method)))
        sc_level = Float64(_sc_get(raw_sc, :level, default_level))
        sc_correction = Symbol(string(_sc_get(raw_sc, :correction, default_correction)))
        sc_experimental = Bool(_sc_get(raw_sc, :experimental, default_experimental))
        raw_cmeans = _sc_get(raw_sc, :conditional_means, default_conditional_means)
        sc_cmeans = Symbol[Symbol(string(c)) for c in raw_cmeans]
        raw_seed = _sc_get(raw_sc, :seed, default_seed)
        sc_seed = raw_seed === nothing ? nothing : Int(raw_seed)
        raw_payload = _sc_get(raw_sc, :payload, nothing)
        if raw_payload === nothing && binding !== nothing && _is_observation_binding(binding)
            raw_payload = observation_payload(
                binding;
                method = sc_method,
                level = sc_level,
                correction = sc_correction,
                experimental = sc_experimental,
                conditional_means = sc_cmeans,
            )
        end
        design_summary = _sc_get(raw_sc, :design_summary, nothing)
        raw_code = _sc_get(raw_sc, :julia_code, nothing)
        explicit_times = _sc_get(raw_sc, :times, nothing)
        explicit_mappings = _sc_get(raw_sc, :mappings, _sc_get(raw_sc, :node_map, nothing))
        explicit_mask_summary = _sc_get(raw_sc, :mask_summary, nothing)
        explicit_assumptions = _sc_get(raw_sc, :assumptions, nothing)

        reserved = Set([
            "name", "label", "binding", "payload", "design_summary", "julia_code",
            "method", "level", "correction", "experimental", "conditional_means",
            "seed", "times", "mappings", "node_map", "mask_summary", "assumptions",
            "method_codes",
        ])
        extra = Dict{String, Any}()
        if raw_sc isa NamedTuple
            for (k, v) in pairs(raw_sc)
                ks = string(k)
                ks in reserved && continue
                extra[ks] = v
            end
        else
            for (k, v) in raw_sc
                ks = string(k)
                ks in reserved && continue
                extra[ks] = v
            end
        end
    else
        throw(ArgumentError("Each observation scenario must be a binding, a (label => binding) pair, or a scenario NamedTuple/Dict."))
    end

    payload = _sanitise_observation_public_payload(raw_payload)
    times = if explicit_times !== nothing
        collect(Float64, explicit_times)
    elseif binding !== nothing && _is_observation_binding(binding)
        collect(Float64, binding.times)
    else
        Float64[]
    end
    mappings = if explicit_mappings !== nothing
        explicit_mappings
    elseif binding !== nothing && _is_observation_binding(binding)
        _observation_mapping_summary(binding)
    else
        nothing
    end
    mask_summary = if explicit_mask_summary !== nothing
        explicit_mask_summary
    elseif binding !== nothing && _is_observation_binding(binding)
        _observation_mask_summary(binding)
    elseif payload !== nothing && hasproperty(payload, :diagnostics) && payload.diagnostics !== nothing &&
            hasproperty(payload.diagnostics, :checks)
        payload.diagnostics.checks
    elseif payload isa AbstractDict && haskey(payload, "diagnostics")
        get(payload["diagnostics"], "checks", nothing)
    else
        nothing
    end

    assumptions = if explicit_assumptions !== nothing
        _sanitise_observation_public_payload(explicit_assumptions)
    elseif payload isa NamedTuple && hasproperty(payload, :diagnostics) &&
            payload.diagnostics isa NamedTuple && hasproperty(payload.diagnostics, :declared_assumptions)
        payload.diagnostics.declared_assumptions
    elseif payload isa AbstractDict && haskey(payload, "diagnostics")
        get(payload["diagnostics"], "declared_assumptions", String[])
    else
        String[]
    end
    assumptions === nothing && (assumptions = String[])

    estimate_labels = if binding !== nothing && _is_observation_binding(binding) && binding.spec !== nothing
        _observation_estimate_labels(binding.spec)
    else
        String[]
    end

    if raw_code === nothing && binding !== nothing && _is_observation_binding(binding) && binding.spec !== nothing
        raw_code = try
            to_observation_julia_code(
                binding;
                method = sc_method,
                level = sc_level,
                correction = sc_correction,
                experimental = sc_experimental,
                conditional_means = sc_cmeans,
            )
        catch err
            err isa ArgumentError ? nothing : rethrow()
        end
    end
    julia_code = _annotate_observation_julia_code(
        raw_code, times, assumptions, sc_seed, sc_method, sc_level, sc_correction, pkg_versions,
    )

    method_codes = Dict{String, String}()
    existing_codes = (raw_sc isa NamedTuple || raw_sc isa AbstractDict) ? _sc_get(raw_sc, :method_codes, nothing) : nothing
    if existing_codes isa AbstractDict || existing_codes isa NamedTuple
        iterable = existing_codes isa NamedTuple ? pairs(existing_codes) : existing_codes
        for (mk, mv) in iterable
            mv === nothing && continue
            annotated = _annotate_observation_julia_code(
                string(mv), times, assumptions, sc_seed, Symbol(string(mk)), sc_level, sc_correction, pkg_versions,
            )
            annotated !== nothing && (method_codes[string(mk)] = annotated)
        end
    elseif binding !== nothing && _is_observation_binding(binding) && binding.spec !== nothing
        comp_keys = if payload isa NamedTuple && hasproperty(payload, :comparisons) && payload.comparisons isa NamedTuple
            Symbol.(keys(payload.comparisons))
        elseif payload isa AbstractDict && haskey(payload, "comparisons") && payload["comparisons"] isa AbstractDict
            Symbol.(collect(keys(payload["comparisons"])))
        else
            Symbol[sc_method]
        end
        for mk in comp_keys
            mcode = try
                to_observation_julia_code(
                    binding;
                    method = mk,
                    level = sc_level,
                    correction = sc_correction,
                    experimental = sc_experimental,
                    conditional_means = sc_cmeans,
                )
            catch err
                err isa ArgumentError ? nothing : rethrow()
            end
            if mcode !== nothing
                method_codes[string(mk)] = _annotate_observation_julia_code(
                    mcode, times, assumptions, sc_seed, mk, sc_level, sc_correction, pkg_versions,
                )
            end
        end
    end

    available_methods = String[]
    if payload isa NamedTuple && hasproperty(payload, :comparisons) && payload.comparisons isa NamedTuple
        for mk in keys(payload.comparisons)
            push!(available_methods, string(mk))
        end
    elseif payload isa AbstractDict && haskey(payload, "comparisons") && payload["comparisons"] isa AbstractDict
        for mk in keys(payload["comparisons"])
            push!(available_methods, string(mk))
        end
    end
    isempty(available_methods) && push!(available_methods, string(sc_method))

    out = Dict{String, Any}(
        "name" => sc_name,
        "method" => string(sc_method),
        "level" => sc_level,
        "correction" => string(sc_correction),
        "seed" => sc_seed,
        "times" => times,
        "mappings" => mappings,
        "mask_summary" => mask_summary,
        "assumptions" => assumptions,
        "design_summary" => design_summary,
        "estimate_labels" => estimate_labels,
        "available_methods" => available_methods,
        "payload" => payload,
        "julia_code" => julia_code,
        "method_codes" => method_codes,
    )
    for (k, v) in extra
        out[k] = v
    end
    return _sanitise_observation_public_payload(out)
end

function _normalise_observation_scenarios(scenarios; kwargs...)
    items = if _is_observation_binding(scenarios) || scenarios isa Pair
        Any[scenarios]
    elseif scenarios isa AbstractDict
        Any[k => v for (k, v) in scenarios]
    elseif scenarios isa AbstractVector || scenarios isa Tuple
        collect(Any, scenarios)
    else
        throw(ArgumentError("scenarios must be a binding, a Dict, or a non-empty collection of observation scenarios."))
    end
    isempty(items) && throw(ArgumentError("scenarios must contain at least one observation scenario."))
    return [
        _normalise_observation_scenario(item, idx; kwargs...)
        for (idx, item) in enumerate(items)
    ]
end

"""
    export_observation_widget(scenarios;
        title="Observation Process & Measurement Design",
        seed=nothing, method=:wov, level=0.95, correction=:none,
        experimental=false, conditional_means=Symbol[]) -> String

Build a self-contained, zero-server HTML/JS Quarto widget embedding precomputed
aggregate observation estimates, support diagnostics, mask summaries, model
times, column mappings, package versions, and reproducible Julia code.

`scenarios` may be a single `bind_observations` result, a vector or dictionary
of `(label => binding)` pairs, or a vector/dictionary of precomputed scenario
`NamedTuple`s/`Dict`s. Raw subject records, subject identifiers, individual
influence contributions, subject-level probability/eligibility matrices, and
filesystem paths are strictly stripped prior to JSON embedding. Controls that
require a live Julia session (CSV upload, custom recording-model runs) are
rendered explicitly disabled.
"""
function export_observation_widget(
    scenarios;
    title::AbstractString = "Observation Process & Measurement Design",
    seed::Union{Nothing, Int} = nothing,
    method::Symbol = :wov,
    level::Real = 0.95,
    correction::Symbol = :none,
    experimental::Bool = false,
    conditional_means = Symbol[],
)
    0 < level < 1 || throw(ArgumentError("Choose a level strictly between zero and one."))
    correction in (:none, :df, :md) || throw(ArgumentError("Unknown uncertainty correction $correction."))
    pkg_versions = _observation_package_versions()
    norm_scenarios = _normalise_observation_scenarios(
        scenarios;
        default_method = method,
        default_level = level,
        default_correction = correction,
        default_experimental = experimental,
        default_conditional_means = conditional_means,
        default_seed = seed,
        pkg_versions,
    )
    bundle = _sanitise_observation_public_payload((;
        title = String(title),
        seed,
        requested_method = string(method),
        level = Float64(level),
        correction = string(correction),
        package_versions = pkg_versions,
        scenarios = norm_scenarios,
    ))
    json_str = _escape_script_json(Bonito.JSON.json(bundle))
    safe_title = replace(String(title), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;")
    widget_id = "cw-obs-q-" * string(hash((title, seed, method, length(norm_scenarios), json_str)), base = 16)

    scen_options = join([
        "<option value=\"$(i - 1)\">" *
        replace(string(get(sc, "name", "Scenario $i")), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;") *
        "</option>"
        for (i, sc) in enumerate(norm_scenarios)
    ], "")

    return """
<div id="$(widget_id)" class="cw-quarto-observation-widget" style="border:1px solid #b6c2ce;border-radius:8px;padding:14px 16px;background:#fff;color:#24303d;font:14px/1.45 system-ui,sans-serif;max-width:920px;margin:1rem auto;">
  <div style="display:flex;justify-content:space-between;align-items:baseline;flex-wrap:wrap;gap:8px;margin-bottom:8px;">
    <strong style="font-size:15px;color:#1f3a52;">$(safe_title)</strong>
    <span data-role="pkg-meta" style="font-size:12px;color:#5b6978;">Offline precomputed widget · CausalWorkbench.jl v$(pkg_versions.CausalWorkbench) · CausalDynamics.jl v$(pkg_versions.CausalDynamics) · CausalTargeted.jl v$(pkg_versions.CausalTargeted)</span>
  </div>
  <div style="display:flex;flex-wrap:wrap;gap:12px;align-items:center;padding:8px 10px;background:#f8fafc;border:1px solid #d5dde5;border-radius:6px;margin-bottom:10px;">
    <label style="display:inline-flex;align-items:center;gap:6px;font-weight:600;color:#1f3a52;">
      <span>Scenario</span>
      <select data-role="scenario-select" style="padding:4px 8px;border:1px solid #b6c2ce;border-radius:4px;background:#fff;color:#24303d;">$(scen_options)</select>
    </label>
    <label style="display:inline-flex;align-items:center;gap:6px;font-weight:600;color:#1f3a52;">
      <span>Method</span>
      <select data-role="method-select" style="padding:4px 8px;border:1px solid #b6c2ce;border-radius:4px;background:#fff;color:#24303d;"></select>
    </label>
    <span data-role="seed-badge" style="font-size:12px;color:#5b6978;margin-left:auto;"></span>
  </div>
  <div data-role="live-only-controls" style="display:flex;flex-wrap:wrap;gap:8px;align-items:center;padding:6px 10px;background:#f1f5f9;border:1px dashed #b6c2ce;border-radius:6px;margin-bottom:10px;font-size:12px;color:#475569;">
    <span style="font-weight:600;">Live-session actions (disabled offline):</span>
    <button type="button" data-role="import-csv-btn" disabled="disabled" title="Import CSV requires a live Julia session" style="padding:4px 8px;border:1px solid #cbd5e1;border-radius:4px;background:#e2e8f0;color:#64748b;cursor:not-allowed;">Import CSV (requires live Julia session)</button>
    <button type="button" data-role="custom-model-btn" disabled="disabled" title="Running a custom recording model requires a live Julia session" style="padding:4px 8px;border:1px solid #cbd5e1;border-radius:4px;background:#e2e8f0;color:#64748b;cursor:not-allowed;">Run custom recording model (requires live Julia session)</button>
  </div>
  <div data-role="schema-summary" style="margin:8px 0;padding:8px 10px;border-radius:6px;background:#f8fafc;border:1px solid #d5dde5;font-size:13px;"></div>
  <div data-role="estimates-box" style="margin:10px 0;"></div>
  <div data-role="benchmarks-box" style="margin:8px 0;font-size:13px;"></div>
  <div data-role="diagnostics-box" style="margin:10px 0;padding:10px 12px;border-radius:6px;background:#f8fafc;border-left:3px solid #356183;font-size:13px;"></div>
  <details style="margin-top:8px;">
    <summary style="cursor:pointer;font-weight:600;color:#1f3a52;">Reproducible Julia code</summary>
    <pre data-role="julia-code" style="margin:6px 0 0;padding:8px;background:#f8fafc;border:1px solid #d5dde5;border-radius:6px;overflow:auto;font-size:12px;"></pre>
  </details>
</div>
<script>
(function(){
  const root = document.getElementById("$(widget_id)");
  if (!root) return;
  const data = $(json_str);
  const METHOD_LABELS = {
    wov: "WOV",
    va_ppi_f: "VA-PPI-F",
    va_ppi_m: "VA-PPI-M",
    dr_va_ppi_f: "Experimental DR-VA-PPI-F",
    dr_va_ppi_m: "Experimental DR-VA-PPI-M"
  };

  const scenSelect = root.querySelector('[data-role="scenario-select"]');
  const methodSelect = root.querySelector('[data-role="method-select"]');
  const seedBadge = root.querySelector('[data-role="seed-badge"]');
  const schemaBox = root.querySelector('[data-role="schema-summary"]');
  const estBox = root.querySelector('[data-role="estimates-box"]');
  const benchBox = root.querySelector('[data-role="benchmarks-box"]');
  const diagBox = root.querySelector('[data-role="diagnostics-box"]');
  const codeEl = root.querySelector('[data-role="julia-code"]');

  const fmt = (v, d = 4) => (v === null || v === undefined || Number.isNaN(Number(v))) ? "—" : Number(v).toFixed(d);
  const el = (tag, text, style) => {
    const node = document.createElement(tag);
    if (text !== undefined && text !== null) node.textContent = String(text);
    if (style) node.style.cssText = style;
    return node;
  };

  function populateMethods(sc) {
    methodSelect.replaceChildren();
    const methods = sc.available_methods && sc.available_methods.length ? sc.available_methods : [sc.method || data.requested_method || "wov"];
    for (const m of methods) {
      const opt = document.createElement("option");
      opt.value = m;
      opt.textContent = METHOD_LABELS[m] || m;
      methodSelect.append(opt);
    }
    if (sc.method && methods.includes(sc.method)) methodSelect.value = sc.method;
  }

  function renderSchema(sc) {
    schemaBox.replaceChildren();
    const bits = [];
    if (Array.isArray(sc.times) && sc.times.length) bits.push("Model times: [" + sc.times.join(", ") + "]");
    const ms = sc.mask_summary;
    if (ms) {
      if (ms.subjects !== undefined) bits.push("Subjects: " + ms.subjects);
      if (Array.isArray(ms.recorded) && ms.recorded.length) bits.push("Recorded counts: [" + ms.recorded.join(", ") + "]");
    }
    if (sc.mappings && Array.isArray(sc.mappings.node_map) && sc.mappings.node_map.length) {
      const mapText = sc.mappings.node_map.map(m => m.node + "@t=" + m.time + "->" + m.column + " (" + m.role + ")").join(", ");
      bits.push("Mappings: " + mapText);
    }
    schemaBox.append(el("div", bits.length ? bits.join(" · ") : "Precomputed aggregate scenario summary."));
    if (sc.design_summary && typeof sc.design_summary === "object") {
      const dsParts = Object.entries(sc.design_summary).map(([k, v]) => k + ": " + (typeof v === "object" ? JSON.stringify(v) : String(v)));
      if (dsParts.length) schemaBox.append(el("div", "Design: " + dsParts.join(" · "), "margin-top:4px;color:#475569;"));
    }
  }

  function renderEstimates(sc, methodKey) {
    estBox.replaceChildren();
    const payload = sc.payload || {};
    const comps = payload.comparisons || {};
    const entry = comps[methodKey];
    if (!entry) {
      estBox.append(el("p", "No precomputed output for method " + methodKey + ".", "color:#64748b;"));
      return;
    }
    if (entry.error || !entry.result) {
      const box = el("div", undefined, "padding:8px 10px;border:1px solid #fecaca;background:#fef2f2;border-radius:6px;color:#991b1b;");
      box.append(el("strong", (METHOD_LABELS[methodKey] || methodKey) + " unavailable: "));
      box.append(document.createTextNode(entry.error || "No estimate returned."));
      if (entry.remedy) box.append(el("div", "Remedy: " + entry.remedy, "margin-top:4px;color:#7f1d1d;"));
      estBox.append(box);
      return;
    }

    const fit = entry.result;
    const ests = Array.isArray(fit.estimate) ? fit.estimate : [fit.estimate];
    const ses = Array.isArray(fit.se) ? fit.se : [];
    const lows = Array.isArray(fit.ci_lower) ? fit.ci_lower : [];
    const highs = Array.isArray(fit.ci_upper) ? fit.ci_upper : [];
    const diag = fit.diagnostics || {};
    const support = Array.isArray(diag.support) ? diag.support : [];
    const labels = Array.isArray(sc.estimate_labels) ? sc.estimate_labels : [];

    const table = document.createElement("table");
    table.style.cssText = "width:100%;border-collapse:collapse;font-size:13px;";
    const thead = document.createElement("thead");
    const hrow = document.createElement("tr");
    for (const h of ["Parameter", "Estimate", "SE", "Interval", "Contributing n", "ESS", "Max weight"]) {
      hrow.append(el("th", h, "text-align:left;padding:6px 8px;border-bottom:2px solid #cbd5e1;color:#1f3a52;"));
    }
    thead.append(hrow);
    table.append(thead);

    const tbody = document.createElement("tbody");
    const sameSupportLen = support.length === ests.length;
    for (let i = 0; i < ests.length; i++) {
      const tr = document.createElement("tr");
      const sup = sameSupportLen ? support[i] : null;
      const cells = [
        labels[i] || ("Parameter " + (i + 1)),
        fmt(ests[i]),
        fmt(ses[i]),
        "[" + fmt(lows[i]) + ", " + fmt(highs[i]) + "]",
        sup && sup.contributing !== undefined ? String(sup.contributing) : "—",
        sup ? fmt(sup.effective_n, 1) : "—",
        sup ? fmt(sup.maximum_weight, 2) : "—"
      ];
      for (const c of cells) tr.append(el("td", c, "padding:5px 8px;border-bottom:1px solid #e2e8f0;"));
      tbody.append(tr);
    }
    table.append(tbody);
    estBox.append(table);

    if (!sameSupportLen && support.length) {
      const supBits = support.map((s, j) => "Set " + (j + 1) + ": n=" + s.contributing + ", ESS=" + fmt(s.effective_n, 1) + ", max w=" + fmt(s.maximum_weight, 2));
      estBox.append(el("div", "Visit-set support — " + supBits.join(" | "), "margin-top:6px;font-size:12px;color:#475569;"));
    }
    if (diag.rank !== undefined) {
      const rankLine = "Contrast rank: " + diag.rank + (Array.isArray(diag.null_columns) && diag.null_columns.length ? " (redundant columns: " + diag.null_columns.join(", ") + ")" : "");
      estBox.append(el("div", rankLine, "margin-top:4px;font-size:12px;color:#475569;"));
    }
  }

  function renderBenchmarks(sc) {
    benchBox.replaceChildren();
    const bm = (sc.payload && sc.payload.benchmarks) || null;
    if (!bm) return;
    const parts = [];
    if (bm.complete_case) {
      const cc = bm.complete_case;
      parts.push("Complete cases (n=" + (cc.contributing ?? 0) + "): " + (cc.error ? cc.error : (Array.isArray(cc.estimate) ? cc.estimate.map(v => fmt(v)).join(", ") : fmt(cc.estimate))));
    }
    if (bm.naive_substitution) {
      const ns = bm.naive_substitution;
      parts.push("Naive substitution (n=" + (ns.contributing ?? 0) + "): " + (ns.error ? ns.error : (Array.isArray(ns.estimate) ? ns.estimate.map(v => fmt(v)).join(", ") : fmt(ns.estimate))));
    }
    if (parts.length) benchBox.append(el("div", "Descriptive benchmarks — " + parts.join(" · "), "color:#475569;"));
  }

  function renderDiagnostics(sc) {
    diagBox.replaceChildren();
    const diag = (sc.payload && sc.payload.diagnostics) || {};
    const assumptions = (Array.isArray(diag.declared_assumptions) && diag.declared_assumptions.length) ? diag.declared_assumptions : (sc.assumptions || []);
    const unresolved = Array.isArray(diag.unresolved_questions) ? diag.unresolved_questions : [];
    const checkItems = [];
    const checks = diag.checks;
    if (checks && typeof checks === "object") {
      if (checks.subjects !== undefined) checkItems.push("Subjects: " + checks.subjects + (Array.isArray(checks.recorded) ? "; recorded per visit: [" + checks.recorded.join(", ") + "]" : "") + ".");
      if (Array.isArray(checks.observation_rates)) checkItems.push("Observation rates: [" + checks.observation_rates.map(r => fmt(r, 3)).join(", ") + "].");
      for (const k of ["probability_error", "probability_remedy", "mask_error", "mask_remedy"]) {
        if (checks[k]) checkItems.push(String(checks[k]));
      }
    }
    const probs = sc.payload && sc.payload.probabilities;
    if (probs && Array.isArray(probs.ranges)) {
      checkItems.push("Recording probability ranges (" + (probs.source || "model") + "): " + probs.ranges.map(r => "[" + fmt(r[0], 3) + ", " + fmt(r[1], 3) + "]").join(", ") + ".");
    }

    const addSection = (heading, items, fallback) => {
      diagBox.append(el("h4", heading, "margin:6px 0 4px;font-size:13px;color:#1f3a52;"));
      const ul = document.createElement("ul");
      ul.style.cssText = "margin:0 0 4px 18px;padding:0;";
      const list = items.length ? items : [fallback];
      for (const item of list) ul.append(el("li", item));
      diagBox.append(ul);
    };
    addSection("Declared assumptions", assumptions, "No assumptions declared.");
    addSection("Checks on these records", checkItems, "Aggregate record checks unavailable.");
    addSection("Unresolved questions", unresolved, "Verify sequential MAR and positivity on domain grounds.");
  }

  function renderScenario() {
    const idx = parseInt(scenSelect.value || "0", 10);
    const sc = (data.scenarios && data.scenarios[idx]) || {};
    populateMethods(sc);
    const scSeed = sc.seed !== null && sc.seed !== undefined ? sc.seed : data.seed;
    seedBadge.textContent = (scSeed !== null && scSeed !== undefined ? "seed = " + scSeed + " · " : "") + "descriptive target";
    renderSchema(sc);
    renderMethodView(sc);
    renderBenchmarks(sc);
    renderDiagnostics(sc);
  }

  function renderMethodView(sc) {
    const m = methodSelect.value || sc.method || data.requested_method || "wov";
    renderEstimates(sc, m);
    const codes = sc.method_codes || {};
    codeEl.textContent = codes[m] || sc.julia_code || "# Julia source unavailable for this precomputed summary.";
  }

  scenSelect.addEventListener("change", renderScenario);
  methodSelect.addEventListener("change", () => {
    const idx = parseInt(scenSelect.value || "0", 10);
    renderMethodView((data.scenarios && data.scenarios[idx]) || {});
  });
  renderScenario();
})();
</script>
"""
end

"""
    write_observation_widget(path::AbstractString, scenarios; kwargs...) -> String

Write the self-contained zero-server Quarto observation widget HTML produced by
[`export_observation_widget`](@ref) to `path` and return `String(path)`.
"""
function write_observation_widget(path::AbstractString, scenarios; kwargs...)
    html = export_observation_widget(scenarios; kwargs...)
    write(path, html)
    return String(path)
end
