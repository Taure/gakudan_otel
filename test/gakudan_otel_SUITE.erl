-module(gakudan_otel_SUITE).
-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("opentelemetry_api/include/opentelemetry.hrl").
-include_lib("opentelemetry/include/otel_span.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([
    builds_span_tree/1,
    llm_span_parented_across_processes/1,
    error_outcome_sets_span_status/1
]).

-define(COLLECTOR, gakudan_otel_test_collector).

all() ->
    [
        builds_span_tree,
        llm_span_parented_across_processes,
        error_outcome_sets_span_status
    ].

init_per_suite(Config) ->
    Collector = spawn(fun() -> collector_loop([]) end),
    register(?COLLECTOR, Collector),
    _ = application:load(opentelemetry),
    ok = application:set_env(opentelemetry, processors, [
        {otel_simple_processor, #{exporter => {otel_exporter_pid, Collector}}}
    ]),
    ok = application:set_env(opentelemetry, sampler, always_on),
    {ok, _} = application:ensure_all_started(opentelemetry),
    {ok, _} = application:ensure_all_started(gakudan_otel),
    Config.

end_per_suite(_Config) ->
    ?COLLECTOR ! stop,
    _ = application:stop(gakudan_otel),
    _ = application:stop(opentelemetry),
    ok.

init_per_testcase(_Case, Config) ->
    ?COLLECTOR ! reset,
    Config.

end_per_testcase(_Case, _Config) ->
    ok.

builds_span_tree(_Config) ->
    RunId = ~"run-tree",
    emit_run_start(RunId),
    emit_turn_start(RunId, agent_a, 1),
    emit_llm(RunId, 1, agent_a, ok),
    emit_tool(RunId, 1, agent_a),
    emit_turn_stop(RunId, agent_a, 1, ok),
    emit_run_stop(RunId, normal),

    Spans = take_spans(),
    Run = one(~"gakudan.run", Spans),
    Turn = one(~"gakudan.turn", Spans),
    Llm = one(~"gakudan.llm.request", Spans),
    Tool = one(~"gakudan.tool.run", Spans),

    ?assertEqual(undefined, Run#span.parent_span_id),
    ?assertEqual(Run#span.span_id, Turn#span.parent_span_id),
    ?assertEqual(Turn#span.span_id, Llm#span.parent_span_id),
    ?assertEqual(Turn#span.span_id, Tool#span.parent_span_id),
    ?assertEqual(Run#span.trace_id, Turn#span.trace_id),
    ?assertEqual(Run#span.trace_id, Llm#span.trace_id),
    ?assertEqual(Run#span.trace_id, Tool#span.trace_id).

llm_span_parented_across_processes(_Config) ->
    RunId = ~"run-xproc",
    emit_run_start(RunId),
    emit_turn_start(RunId, agent_a, 1),
    %% The turn span was created in this process; emit the llm span from a
    %% different process. Parenting must still hold, via the ETS registry.
    {Pid, Ref} = spawn_monitor(fun() -> emit_llm(RunId, 1, agent_a, ok) end),
    receive
        {'DOWN', Ref, process, Pid, _} -> ok
    after 5000 -> ct:fail(worker_timeout)
    end,
    emit_turn_stop(RunId, agent_a, 1, ok),
    emit_run_stop(RunId, normal),

    Spans = take_spans(),
    Turn = one(~"gakudan.turn", Spans),
    Llm = one(~"gakudan.llm.request", Spans),
    ?assertEqual(Turn#span.span_id, Llm#span.parent_span_id),
    ?assertEqual(Turn#span.trace_id, Llm#span.trace_id).

error_outcome_sets_span_status(_Config) ->
    RunId = ~"run-err",
    emit_run_start(RunId),
    emit_turn_start(RunId, agent_a, 1),
    emit_llm(RunId, 1, agent_a, {error, boom}),
    emit_turn_stop(RunId, agent_a, 1, ok),
    emit_run_stop(RunId, normal),

    Spans = take_spans(),
    Llm = one(~"gakudan.llm.request", Spans),
    ?assertMatch(#status{code = ?OTEL_STATUS_ERROR}, Llm#span.status).

%% --- event emitters (mirror the gakudan telemetry surface) ---

emit_run_start(RunId) ->
    telemetry:execute(
        [gakudan, run, start],
        #{system_time => erlang:system_time()},
        #{
            run_id => RunId,
            agents => [agent_a],
            router => gakudan_router_round_robin,
            llm_backend => gakudan_llm_stub,
            max_turns => 4
        }
    ).

emit_run_stop(RunId, Reason) ->
    telemetry:execute(
        [gakudan, run, stop],
        #{duration => 1, turns => 1},
        #{run_id => RunId, reason => Reason}
    ).

emit_turn_start(RunId, AgentId, Turn) ->
    telemetry:execute(
        [gakudan, turn, start],
        #{system_time => erlang:system_time()},
        #{run_id => RunId, agent_id => AgentId, turn => Turn}
    ).

emit_turn_stop(RunId, AgentId, Turn, Outcome) ->
    telemetry:execute(
        [gakudan, turn, stop],
        #{duration => 1},
        #{run_id => RunId, agent_id => AgentId, turn => Turn, outcome => Outcome}
    ).

emit_llm(RunId, Turn, AgentId, Outcome) ->
    Meta = #{
        run_id => RunId,
        turn => Turn,
        agent_id => AgentId,
        backend => gakudan_llm_stub,
        model => ~"stub"
    },
    telemetry:execute([gakudan, llm, request, start], #{system_time => erlang:system_time()}, Meta),
    StopMeta =
        case Outcome of
            ok -> Meta#{outcome => ok};
            {error, Reason} -> Meta#{outcome => error, reason => Reason}
        end,
    telemetry:execute(
        [gakudan, llm, request, stop],
        #{duration => 1, tokens_in => 10, tokens_out => 20},
        StopMeta
    ).

emit_tool(RunId, Turn, AgentId) ->
    Meta = #{run_id => RunId, turn => Turn, agent_id => AgentId, tool => ~"echo_tool"},
    telemetry:execute([gakudan, tool, run, start], #{system_time => erlang:system_time()}, Meta),
    telemetry:execute([gakudan, tool, run, stop], #{duration => 1}, Meta#{outcome => ok}).

%% --- span collection ---

collector_loop(Acc) ->
    receive
        {span, Span} ->
            collector_loop([Span | Acc]);
        reset ->
            collector_loop([]);
        {take, From} ->
            From ! {spans, lists:reverse(Acc)},
            collector_loop(Acc);
        stop ->
            ok
    end.

take_spans() ->
    ?COLLECTOR ! {take, self()},
    receive
        {spans, Spans} -> Spans
    after 2000 -> []
    end.

one(Name, Spans) ->
    case [S || S <- Spans, S#span.name =:= Name] of
        [Span] -> Span;
        Other -> ct:fail({expected_exactly_one_span, Name, length(Other)})
    end.
