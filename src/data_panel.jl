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
                cols[c][r] = v === nothing ? tok : v
            end
        end
    end
    return DataFrames.DataFrame([headers[c] => cols[c] for c in 1:ncols]...)
end

"""
    workbench_data_payload(state::DAGState, df::Union{Nothing, DataFrame}; shift_delta=0.5, alpha=0.05)

Run testable-implication falsification and certificate-gated `CausalTargeted`
LMTP estimation on `df` (when supplied), returning a JSON-serialisable payload.
"""
function workbench_data_payload(
    state::DAGState,
    df::Union{Nothing, DataFrames.DataFrame};
    shift_delta::Real = 0.5,
    alpha::Real = 0.05,
)
    df === nothing && return (;
        has_data = false,
        falsification = nothing,
        estimation = nothing,
        error = nothing,
    )
    try
        fals = state.semantics.graph_kind === :dag ?
            test_implications(state, df; alpha) :
            nothing
        est = estimate_from_workbench(state, df; shift_delta)
        _json_float(x) = (x === nothing || (x isa AbstractFloat && !isfinite(x))) ? nothing : x
        est_wire = (;
            status = string(est.status),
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
        return (; has_data = true, falsification = fals, estimation = est_wire, error = nothing)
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
paste, automated testable-implication falsification, and certificate-gated
`CausalTargeted.jl` LMTP estimation with positivity warnings.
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
                if haskey(cfg, "csv") && cfg["csv"] isa AbstractString && !isempty(strip(cfg["csv"]))
                    raw_csv = String(cfg["csv"])
                    if raw_csv != last_csv[]
                        data_ref[] = _parse_csv_text(raw_csv)
                        last_csv[] = raw_csv
                    end
                end
                payload_obs[] = Bonito.JSON.json(workbench_data_payload(studio.state, data_ref[]; shift_delta = δ, alpha = α))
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
