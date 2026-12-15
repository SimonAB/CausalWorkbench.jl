# SPDX-License-Identifier: MIT

_observation_number(x) = x isa Real && isfinite(Float64(x))

_is_pair_transition_target(target) =
    isdefined(CausalTargeted, :VisitPairTransition) &&
    target isa CausalTargeted.VisitPairTransition

_is_conditional_acquisition_target(target) =
    isdefined(CausalTargeted, :ConditionalAcquisition) &&
    target isa CausalTargeted.ConditionalAcquisition

function _observation_column(data, column::Symbol)
    hasproperty(data, column) || throw(ArgumentError("Column :$column is absent from the observation table."))
    return data[!, column]
end

function _require_observation_predictor(data, column, role, time)
    all(_observation_number, _observation_column(data, column)) ||
        throw(ArgumentError("$role column :$column at model time $time must be fully observed and finite numeric."))
end

function _validate_observation_spec(data, spec)
    T = length(spec.times)
    observation = spec.observation
    if observation isa CausalTargeted.KnownObservation
        probabilities = observation.probabilities
        if probabilities isa AbstractMatrix
            size(probabilities) == (DataFrames.nrow(data), T) ||
                throw(ArgumentError("Known probabilities need one row per subject and one column per visit."))
        else
            length(probabilities) == T ||
                throw(ArgumentError("Supply one known probability column per visit."))
        end
        for (j, time) in pairs(spec.times)
            values, label = if probabilities isa AbstractMatrix
                view(probabilities, :, j), "Known probabilities"
            else
                column = probabilities[j]
                _observation_column(data, column), "Known probabilities in :$column"
            end
            if j in spec.structurally_observed
                all(p -> _observation_number(p) && isone(p), values) ||
                    throw(ArgumentError("$label at model time $time must equal one for a visit recorded by design."))
            else
                all(p -> _observation_number(p) && 0 < p < 1, values) ||
                    throw(ArgumentError("$label at model time $time must lie strictly between zero and one."))
            end
        end
    elseif observation isa CausalTargeted.LogisticObservation
        length(observation.histories) == T ||
            throw(ArgumentError("Supply one history per visit."))
        for (j, time) in pairs(spec.times)
            j in spec.structurally_observed && continue
            for column in observation.histories[j]
                column in view(spec.outcomes, j:T) &&
                    throw(ArgumentError("History column :$column at model time $time contains a current or future outcome."))
                _require_observation_predictor(data, column, "History", time)
            end
        end
    end

    target = spec.target
    if target isa CausalTargeted.LongitudinalLinearModel
        length(target.designs) == T && allequal(length.(target.designs)) ||
            throw(ArgumentError("Supply one equally sized design per visit."))
        for (time, columns) in zip(spec.times, target.designs), column in columns
            _require_observation_predictor(data, column, "Design", time)
        end
    elseif target isa CausalTargeted.PairwiseSlope
        for column in target.covariates
            all(_observation_number, _observation_column(data, column)) ||
                throw(ArgumentError("Subject covariate :$column must be fully observed and finite numeric."))
        end
    end
    return nothing
end

function _bind_observation_view(df, spec; id, node_map, times, outcomes, predictions,
        indicators, structurally_observed)
    times = collect(Float64, times)
    outcomes = collect(Symbol, outcomes)
    predictions = collect(Symbol, predictions)
    structural = collect(Int, structurally_observed)
    T = length(times)
    T > 0 && all(isfinite, times) && all(>(0), diff(times)) ||
        throw(ArgumentError("Supply strictly increasing finite model times."))
    length(outcomes) == T && allunique(outcomes) ||
        throw(ArgumentError("Supply a separate outcome column for each model time."))
    (isempty(predictions) || length(predictions) == T) && isdisjoint(outcomes, predictions) ||
        throw(ArgumentError("Supply either no predictions or prediction columns distinct from the outcomes at every model time."))
    allunique(structural) && all(j -> 1 <= j <= T, structural) ||
        throw(ArgumentError("Visits recorded by design must be unique, one-based positions in the time vector."))

    data = copy(df)
    id = Symbol(id)
    ids = copy(_observation_column(data, id))
    isempty(ids) && throw(ArgumentError("Supply at least one subject."))
    for subject in ids
        if ismissing(subject) || subject === nothing ||
                (subject isa AbstractString && isempty(strip(subject))) ||
                (subject isa Number && !isfinite(subject))
            throw(ArgumentError("Subject ID column :$id must contain finite, nonblank IDs."))
        end
    end
    allunique(ids) || throw(ArgumentError("Subject ID column :$id must contain a unique ID on each row."))

    mapping = Dict{Tuple{NodeID,Float64},Symbol}()
    auxiliary = empty(mapping)
    required = Set(zip(times, outcomes))
    union!(required, zip(times, predictions))
    mapped = Set{Tuple{Float64,Symbol}}()
    for (key, column) in node_map
        key isa Tuple && length(key) == 2 ||
            throw(ArgumentError("Each node map key must be a (NodeID, model_time) pair."))
        node, time = key
        time isa Real && time in times ||
            throw(ArgumentError("Node $node uses undeclared model time $time."))
        position = (node isa NodeID ? node : NodeID(string(node)), Float64(time))
        haskey(mapping, position) &&
            throw(ArgumentError("Node $node has more than one mapping at model time $time."))
        column = Symbol(column)
        values = _observation_column(data, column)
        mapping[position] = column
        role = (Float64(time), column)
        if column in outcomes || column in predictions
            role in required ||
                throw(ArgumentError("Column :$column is mapped at model time $time but declared at another visit."))
            role in mapped &&
                throw(ArgumentError("Column :$column at model time $time is assigned to more than one node."))
            push!(mapped, role)
        else
            all(x -> ismissing(x) || _observation_number(x), values) ||
                throw(ArgumentError("Auxiliary column :$column at model time $time must contain finite numeric values or missing."))
            auxiliary[position] = column
        end
    end
    for (columns, label) in ((outcomes, "Outcome"), (predictions, "Prediction"))
        for (time, column) in zip(times, columns)
            (time, column) in mapped ||
                throw(ArgumentError("$label column :$column needs a node mapping at model time $time."))
        end
    end
    for (time, column) in zip(times, predictions)
        _require_observation_predictor(data, column, "Prediction", time)
    end

    outcome_data = Dict(column => _observation_column(data, column) for column in outcomes)
    for (time, column) in zip(times, outcomes)
        all(x -> ismissing(x) || _observation_number(x), outcome_data[column]) ||
            throw(ArgumentError("Outcome column :$column at model time $time must contain finite numeric values or missing."))
    end
    mask = CausalDynamics.observation_mask(outcome_data; columns = outcomes, time_indexed = true)

    indicator_columns = Dict{Float64,Symbol}()
    for (time, column) in indicators
        time isa Real && time in times ||
            throw(ArgumentError("Indicator :$column uses undeclared model time $time."))
        indicator_columns[Float64(time)] = Symbol(column)
    end
    disagreements = String[]
    for (j, time) in pairs(times)
        column = outcomes[j]
        recorded = view(mask.observed, :, j)
        if haskey(indicator_columns, time)
            indicator = indicator_columns[time]
            values = _observation_column(data, indicator)
            all(x -> x isa Real && (iszero(x) || isone(x)), values) ||
                throw(ArgumentError("Indicator :$indicator at model time $time must contain only zero or one."))
            n_disagree = count(pair -> isone(first(pair)) != last(pair), zip(values, recorded))
            n_disagree == 0 ||
                push!(disagreements, "indicator :$indicator disagrees with outcome :$column at model time $time in $n_disagree row(s)")
        end
        if j in structural && !all(recorded)
            push!(disagreements, "outcome :$column at model time $time has missing records at a visit recorded by design")
        end
    end
    isempty(disagreements) || throw(ArgumentError(join(disagreements, "\n")))

    spec === nothing || _validate_observation_spec(data, spec)
    visit_sets = spec === nothing ? nothing : spec.visit_sets
    estimation_available = spec !== nothing && isdefined(CausalTargeted, :run_longitudinal_ppi)
    estimation_message = if estimation_available
        nothing
    elseif !isdefined(CausalTargeted, :LongitudinalPPISpec) || !isdefined(CausalTargeted, :run_longitudinal_ppi)
        "Estimation requires a compatible CausalTargeted checkout with longitudinal PPI support."
    else
        "Estimation requires a CausalTargeted.LongitudinalPPISpec."
    end
    return (; data, spec, id, ids, node_map = mapping, auxiliary, times, outcomes, predictions,
        indicators = indicator_columns, structurally_observed = structural, mask, visit_sets,
        estimation_available, estimation_message)
end

"""
    bind_observations(df, spec; id, node_map, indicators=Dict())
    bind_observations(df; id, node_map, times, outcomes, predictions=Symbol[],
        structurally_observed=Int[], indicators=Dict())

Bind a wide observation table with one row per subject. `id` names the unique
subject identifier. Supply a dictionary `(NodeID, model_time) => column` for
every outcome and declared prediction, and for any auxiliary measurements to
display. A prediction can use an analysis-only node identifier. Optional
`indicators` map model times to binary indicator columns checked against the
outcome records. `structurally_observed` contains one-based visit positions.

Pass a `CausalTargeted.LongitudinalPPISpec` to declare the target, ordered times,
recording model, visit sets and prediction provenance. The keyword-only form
supports the record view with older CausalTargeted versions and leaves
estimation unavailable. The binding contains a copy of the table, subject
IDs in row order, visit metadata and a time-indexed
`CausalDynamics.ObservationMask`. It preserves missing outcome values and
keeps every subject. Binding checks the declared inputs without fitting a
recording model or testing assumptions for inference.
"""
function bind_observations(df::DataFrames.AbstractDataFrame, spec; id, node_map,
        indicators = Dict())
    isdefined(CausalTargeted, :LongitudinalPPISpec) &&
        spec isa CausalTargeted.LongitudinalPPISpec ||
        throw(ArgumentError("Use a CausalTargeted.LongitudinalPPISpec or provide explicit visit metadata via keywords."))
    spec = deepcopy(spec)
    return _bind_observation_view(df, spec; id, node_map, indicators, spec.times,
        spec.outcomes, spec.predictions, spec.structurally_observed)
end

function bind_observations(df::DataFrames.AbstractDataFrame; id, node_map, times,
        outcomes, predictions = Symbol[], structurally_observed = Int[], indicators = Dict())
    return _bind_observation_view(df, nothing; id, node_map, times, outcomes,
        predictions, structurally_observed, indicators)
end
