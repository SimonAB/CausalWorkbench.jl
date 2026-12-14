@testset "Dynamic causal model panel" begin
    if isdefined(CausalDynamics, :dscm_example) && isdefined(CausalDynamics, :derive_do_formula)
        model = CausalDynamics.dscm_example()
        query = CausalDynamics.PathEffectQuery(outcome=:P, intervention=:I)
        s = DynamicWorkbenchSession(model;query,julia_code="using CausalDynamics; model=dscm_example()")
        payload = dynamic_model_payload(s)
        @test payload.views["process"].kind == "process"
        @test length(payload.views["process"].nodes) == length(model.names)
        dynamic_model_command!(s,:search)
        @test dynamic_model_command!(s,:replay) !== nothing
        @test dynamic_model_payload(s).evidence_status in ("certified","conditional","unverified","contradicted")
        dynamic_model_command!(s,:update;partition=[0.0,last(model.tspan)/2,last(model.tspan)])
        @test dynamic_model_payload(s).stale
        @test_throws ArgumentError dynamic_model_command!(s,:replay)
        html = export_dynamic_widget(s)
        @test occursin("mountDynamicPanel",html)
        @test occursin("cw-dynamic-static",html)
        @test occursin("Compare paths",html)
        @test occursin("Saved derivation",html)
        @test occursin("New numerical execution",html)
        @test !occursin("https://cdn",html)
        @test dynamic_model_panel(s) isa Function
    end
end

if isdefined(CausalDynamics, :derive_do_formula)
    @testset "Conditional Workbench export and replay" begin
        code = """
        using CausalDynamics
        model = DynamicSCM([PathMechanism(:A; diffusion=(W=1.,)),
            PathMechanism(:B; parents=[:A], drift=(t,h,p)->h(:A), diffusion=(V=1.,))], (0,2))
        """
        sandbox = Module()
        model = Base.include_string(sandbox, code)
        query = PathEffectQuery(outcome=:B, intervention=:A)
        s = DynamicWorkbenchSession(model; query, julia_code=code,
            partition=[0,1,2], observation_times=[0,1,2])
        @test dynamic_model_command!(s,:search).evidence_status == "conditional"
        @test_throws ArgumentError dynamic_model_command!(s,:assume;index=1,justification="",source="")
        @test dynamic_model_command!(s,:assume;index=1,justification="Stipulated law",source="Fixture").stale
        @test_throws ArgumentError dynamic_model_command!(s,:replay)
        new = dynamic_model_command!(s,:search)
        @test new.evidence_status == "conditional"
        @test first(s.proof.certificate.obligations).state == :assumed
        payload = Base.invokelatest(dynamic_model_command!,s,:simulate;interventions=(do_pin(:A,1.),))
        @test length(payload.views) == 3
        @test only(payload.intervention["pins"]) == Dict("variable"=>"A","value"=>1.0)
        dynamic_model_command!(s,:rule;rule=3)
        checked = dynamic_model_payload(s)
        @test !checked.rule_check["passed"]
        @test checked.evidence_status == "conditional"
        @test checked.proof["formula"]["given"] == ["A"]
        @test all(==(1.), first(s.simulation.alternative.values))
        @test occursin("Download Julia",export_dynamic_widget(s))
        exported = Module()
        Base.include_string(exported,payload.julia_code)
        @test certificate_status(exported.certificate) == :conditional
        @test exported.alternative.values[2,:] == s.simulation.alternative.values[2]
        @test dynamic_model_command!(s,:update;model).stale
        @test isempty(s.obligations)
    end
end
