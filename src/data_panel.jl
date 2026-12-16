# SPDX-License-Identifier: MIT

function _parse_csv_text(raw::AbstractString; text_column = nothing, min_rows = 4)
    lines = filter(l -> !isempty(strip(l)), split(replace(raw, "\r\n" => "\n"), '\n'))
    length(lines) > min_rows || throw(ArgumentError("CSV must contain a header row and at least $min_rows data rows."))
    headers = [Symbol(strip(h)) for h in split(lines[1], ',')]
    allunique(headers) || throw(ArgumentError("CSV header columns must be unique."))
    ncols = length(headers)
    cols = [Vector{Any}(undef, length(lines) - 1) for _ in 1:ncols]
    for (r, line) in enumerate(lines[2:end])
        fields = split(line, ',')
        length(fields) == ncols || throw(ArgumentError("CSV row $r has $(length(fields)) fields, expected $ncols."))
        for c in 1:ncols
            tok = strip(fields[c])
            if isempty(tok) || lowercase(tok) in ("na", "missing", "null")
                cols[c][r] = missing
            elseif headers[c] == text_column
                cols[c][r] = String(tok)
            else
                v = tryparse(Float64, tok)
                cols[c][r] = v === nothing ? String(tok) : v
            end
        end
    end
    # Narrow homogeneous columns after parsing. The mediation model chooses
    # its finite-support likelihood from the column type, not individual rows.
    return DataFrames.DataFrame([headers[c] => map(identity, cols[c]) for c in 1:ncols]; copycols = false)
end

"""
    workbench_data_payload(state::DAGState, df::Union{Nothing, DataFrame}; shift_delta=0.5, alpha=0.05, estimator=:lmtp_grid, ...)

Run testable-implication falsification and certificate-gated estimation on `df` (when supplied), returning a JSON-serialisable payload.
"""
function workbench_data_payload(
    state::DAGState,
    df::Union{Nothing, DataFrames.DataFrame};
    shift_delta::Real = 0.5,
    alpha::Real = 0.05,
    estimator::Symbol = :lmtp_grid,
    instrument::Union{Nothing, Symbol} = nothing,
    mediator::Union{Nothing, Symbol} = nothing,
    nce::Union{Nothing, Symbol} = nothing,
    nco::Union{Nothing, Symbol} = nothing,
    treat_val = 1,
    control_val = 0,
)
    df === nothing && return (;
        has_data = false,
        falsification = nothing,
        estimation = nothing,
        error = nothing,
    )
    try
        alpha isa Bool && throw(ArgumentError("alpha must be numeric, not Bool."))
        0 < alpha < 1 || throw(ArgumentError("alpha must lie in (0, 1), got $alpha."))
        _json_float(x) = (x isa AbstractFloat && !isfinite(x)) ? nothing : x
        falsification_error = nothing
        fals = if state.semantics.graph_kind === :dag
            try
                result = test_implications(state, df; alpha)
                tests = [map(_json_float, row) for row in result.tests]
                merge(result, (; tests))
            catch err
                err isa ArgumentError && estimator === :mediation || rethrow()
                falsification_error = sprint(showerror, err)
                nothing
            end
        end
        est = estimate_from_workbench(
            state, df; shift_delta, estimator, instrument, mediator, nce, nco,
            treat_val, control_val,
        )
        inference_status = get(est, :inference_status, nothing)
        est_wire = (;
            status = string(est.status),
            estimator = string(est.estimator),
            _workbench_uncertainty(est)...,
            inference_status = isnothing(inference_status) ? nothing : string(inference_status),
            nde = _json_float(get(est, :nde, nothing)),
            nie = _json_float(get(est, :nie, nothing)),
            te = _json_float(get(est, :te, nothing)),
            reason = est.reason,
            strategy = string(est.strategy),
            missing_nodes = est.missing_nodes,
            adjustment_cols = string.(est.adjustment_cols),
            shift_delta = est.shift_delta,
            estimate = _json_float(est.estimate),
            se = _json_float(est.se),
            ci_low = _json_float(est.ci_low),
            ci_high = _json_float(est.ci_high),
            relative_ess = _json_float(est.relative_ess),
            positivity_warning = est.positivity_warning,
            code = est.code,
        )
        return (; has_data = true, falsification = fals, falsification_error, estimation = est_wire, error = nothing)
    catch err
        err isa ArgumentError || rethrow()
        return (;
            has_data = true,
            falsification = nothing,
            estimation = nothing,
            error = sprint(showerror, err),
        )
    end
end

"""
    data_panel(initial_data=nothing)

Return a `DAGMakie` studio side-panel constructor rendering CSV data upload /
automated testable-implication falsification, and certificate-gated estimation.
"""
function data_panel(initial_data::Union{Nothing, DataFrames.DataFrame} = nothing)
    script = Bonito.JSCode([Bonito.JSString(read(joinpath(WORKBENCH_ASSETS, "data_panel.js"), String))])
    return function (session, studio, commands, responses)
        data_ref = Ref{Union{Nothing, DataFrames.DataFrame}}(initial_data)
        last_csv = Ref("")
        last_sem_rev = Ref(studio.state.semantic_revision)
        req_obs = Observable(Bonito.JSON.json(Dict("shift_delta" => 0.5, "alpha" => 0.05)))
        payload_obs = Observable(Bonito.JSON.json(workbench_data_payload(studio.state, data_ref[])))

        refresh() = begin
            last_sem_rev[] = studio.state.semantic_revision
            try
                cfg = Bonito.JSON.parse(req_obs[])
                δ = _parse_float_field(get(cfg, "shift_delta", 0.5), "shift_delta")
                α = _parse_float_field(get(cfg, "alpha", 0.05), "alpha")
                estimator_name = get(cfg, "estimator", "lmtp_grid")
                estimator_name isa AbstractString || throw(ArgumentError("estimator must be a string."))
                estimator = Symbol(estimator_name)
                function optional_node(k)
                    value = get(cfg, k, "")
                    value isa AbstractString || throw(ArgumentError("$k must be a node name."))
                    return isempty(strip(value)) ? nothing : Symbol(strip(value))
                end
                instrument = optional_node("instrument")
                mediator = optional_node("mediator")
                nce = optional_node("nce")
                nco = optional_node("nco")
                treat_val = _parse_float_field(get(cfg, "treat_val", 1), "treat_val")
                control_val = _parse_float_field(get(cfg, "control_val", 0), "control_val")
                if haskey(cfg, "csv") && cfg["csv"] isa AbstractString && !isempty(strip(cfg["csv"]))
                    raw_csv = String(cfg["csv"])
                    if raw_csv != last_csv[]
                        data_ref[] = _parse_csv_text(raw_csv)
                        last_csv[] = raw_csv
                    end
                end
                payload_obs[] = Bonito.JSON.json(workbench_data_payload(
                    studio.state, data_ref[]; shift_delta = δ, alpha = α, estimator,
                    instrument, mediator, nce, nco, treat_val, control_val,
                ))
            catch err
                err isa ArgumentError || rethrow()
                payload_obs[] = Bonito.JSON.json((;
                    has_data = data_ref[] !== nothing, falsification = nothing, estimation = nothing,
                    error = sprint(showerror, err),
                ))
            end
        end

        on(session, req_obs) do _
            refresh()
        end
        on(session, responses) do _
            studio.state.semantic_revision == last_sem_rev[] && return
            refresh()
        end
        host = DOM.div()
        Bonito.onload(session, host, js"""
            (element) => {
                $(script)
                mountDataPanel(element, $(req_obs), $(payload_obs));
            }
        """)
        return host
    end
end
