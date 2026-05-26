-module(gakudan_otel_handlers).
-moduledoc """
`:telemetry` handlers that translate gakudan span events into
OpenTelemetry spans. Attached by `gakudan_otel:setup/0`.

Run and turn spans are kept in `gakudan_otel_registry` (ETS), keyed by
`{RunId}` and `{RunId, Turn}`, because a child span event fires in a
different process than its parent (turn workers are separate processes
from the run state machine) and OTel context does not cross process
boundaries on its own.

The leaf spans (`llm.request`, `tool.run`, `router.decide`) come from
`telemetry:span/3`, whose start and stop fire in the same process, so
they are matched with a per-process stack in the process dictionary.
""".

-export([attach/1, detach/1, handle/4]).

-include_lib("opentelemetry_api/include/opentelemetry.hrl").

-define(EVENTS, [
    [gakudan, run, start],
    [gakudan, run, stop],
    [gakudan, turn, start],
    [gakudan, turn, stop],
    [gakudan, llm, request, start],
    [gakudan, llm, request, stop],
    [gakudan, llm, request, exception],
    [gakudan, tool, run, start],
    [gakudan, tool, run, stop],
    [gakudan, tool, run, exception],
    [gakudan, router, decide, start],
    [gakudan, router, decide, stop],
    [gakudan, router, decide, exception]
]).

-define(STACK, '$gakudan_otel_span_stack').

-spec attach(term()) -> ok.
attach(HandlerId) ->
    case telemetry:attach_many(HandlerId, ?EVENTS, fun ?MODULE:handle/4, []) of
        ok -> ok;
        {error, already_exists} -> ok
    end.

-spec detach(term()) -> ok.
detach(HandlerId) ->
    _ = telemetry:detach(HandlerId),
    ok.

-spec handle(telemetry:event_name(), map(), map(), term()) -> ok.
%% --- run (root span) ---
handle([gakudan, run, start], _Measurements, Meta, _Config) ->
    #{run_id := RunId} = Meta,
    Attrs = #{
        ~"gakudan.run_id" => RunId,
        ~"gakudan.router" => to_bin(maps:get(router, Meta, undefined)),
        ~"gakudan.llm_backend" => to_bin(maps:get(llm_backend, Meta, undefined)),
        ~"gakudan.max_turns" => maps:get(max_turns, Meta, 0)
    },
    SpanCtx = start_span(otel_ctx:new(), ~"gakudan.run", Attrs),
    gakudan_otel_registry:store({RunId}, SpanCtx),
    ok;
handle([gakudan, run, stop], _Measurements, Meta, _Config) ->
    #{run_id := RunId} = Meta,
    case gakudan_otel_registry:take({RunId}) of
        {ok, SpanCtx} ->
            status_for_reason(SpanCtx, maps:get(reason, Meta, normal)),
            end_span(SpanCtx);
        error ->
            ok
    end,
    gakudan_otel_registry:erase_run(RunId),
    ok;
%% --- turn (child of run) ---
handle([gakudan, turn, start], _Measurements, Meta, _Config) ->
    #{run_id := RunId, agent_id := AgentId, turn := Turn} = Meta,
    Attrs = #{~"gakudan.agent_id" => to_bin(AgentId), ~"gakudan.turn" => Turn},
    SpanCtx = start_span(parent_ctx({RunId}), ~"gakudan.turn", Attrs),
    gakudan_otel_registry:store({RunId, Turn}, SpanCtx),
    ok;
handle([gakudan, turn, stop], _Measurements, Meta, _Config) ->
    #{run_id := RunId, turn := Turn} = Meta,
    case gakudan_otel_registry:take({RunId, Turn}) of
        {ok, SpanCtx} ->
            status_for_outcome(
                SpanCtx, maps:get(outcome, Meta, ok), maps:get(reason, Meta, undefined)
            ),
            end_span(SpanCtx);
        error ->
            ok
    end;
%% --- llm.request (child of turn; telemetry:span in the worker) ---
handle([gakudan, llm, request, start], _Measurements, Meta, _Config) ->
    #{run_id := RunId, turn := Turn} = Meta,
    Attrs = #{
        ~"gakudan.backend" => to_bin(maps:get(backend, Meta, undefined)),
        ~"gakudan.model" => to_bin(maps:get(model, Meta, undefined)),
        ~"gakudan.agent_id" => to_bin(maps:get(agent_id, Meta, undefined))
    },
    push(start_span(parent_ctx({RunId, Turn}), ~"gakudan.llm.request", Attrs));
handle([gakudan, llm, request, stop], Measurements, Meta, _Config) ->
    with_popped(fun(SpanCtx) ->
        otel_span:set_attributes(SpanCtx, #{
            ~"gakudan.tokens_in" => maps:get(tokens_in, Measurements, 0),
            ~"gakudan.tokens_out" => maps:get(tokens_out, Measurements, 0)
        }),
        status_for_outcome(SpanCtx, maps:get(outcome, Meta, ok), maps:get(reason, Meta, undefined)),
        end_span(SpanCtx)
    end);
handle([gakudan, llm, request, exception], _Measurements, _Meta, _Config) ->
    end_exception();
%% --- tool.run (child of turn; telemetry:span in the worker) ---
handle([gakudan, tool, run, start], _Measurements, Meta, _Config) ->
    #{run_id := RunId, turn := Turn} = Meta,
    Attrs = #{
        ~"gakudan.tool" => to_bin(maps:get(tool, Meta, undefined)),
        ~"gakudan.agent_id" => to_bin(maps:get(agent_id, Meta, undefined))
    },
    push(start_span(parent_ctx({RunId, Turn}), ~"gakudan.tool.run", Attrs));
handle([gakudan, tool, run, stop], _Measurements, Meta, _Config) ->
    with_popped(fun(SpanCtx) ->
        status_for_outcome(SpanCtx, maps:get(outcome, Meta, ok), maps:get(reason, Meta, undefined)),
        end_span(SpanCtx)
    end);
handle([gakudan, tool, run, exception], _Measurements, _Meta, _Config) ->
    end_exception();
%% --- router.decide (child of run; telemetry:span in the state machine) ---
handle([gakudan, router, decide, start], _Measurements, Meta, _Config) ->
    #{run_id := RunId} = Meta,
    Attrs = #{~"gakudan.router" => to_bin(maps:get(router, Meta, undefined))},
    push(start_span(parent_ctx({RunId}), ~"gakudan.router.decide", Attrs));
handle([gakudan, router, decide, stop], _Measurements, Meta, _Config) ->
    with_popped(fun(SpanCtx) ->
        otel_span:set_attributes(SpanCtx, #{
            ~"gakudan.decision" => decision(maps:get(decision, Meta, undefined))
        }),
        end_span(SpanCtx)
    end);
handle([gakudan, router, decide, exception], _Measurements, _Meta, _Config) ->
    end_exception();
handle(_Event, _Measurements, _Meta, _Config) ->
    ok.

%% --- span helpers ---

start_span(ParentCtx, Name, Attrs) ->
    Tracer = opentelemetry:get_tracer(gakudan),
    SpanCtx = otel_tracer:start_span(ParentCtx, Tracer, Name, #{}),
    _ = otel_span:set_attributes(SpanCtx, Attrs),
    SpanCtx.

parent_ctx(Key) ->
    case gakudan_otel_registry:lookup(Key) of
        {ok, ParentSpanCtx} -> otel_tracer:set_current_span(otel_ctx:new(), ParentSpanCtx);
        error -> otel_ctx:new()
    end.

end_span(SpanCtx) ->
    _ = otel_span:end_span(SpanCtx),
    ok.

status_for_outcome(_SpanCtx, ok, _Reason) ->
    ok;
status_for_outcome(SpanCtx, _Failed, Reason) ->
    _ = otel_span:set_status(SpanCtx, ?OTEL_STATUS_ERROR, to_bin(Reason)),
    ok.

status_for_reason(_SpanCtx, normal) ->
    ok;
status_for_reason(_SpanCtx, shutdown) ->
    ok;
status_for_reason(_SpanCtx, {shutdown, _}) ->
    ok;
status_for_reason(SpanCtx, _Crash) ->
    _ = otel_span:set_status(SpanCtx, ?OTEL_STATUS_ERROR, ~"crash"),
    ok.

%% --- process-local span stack (matches telemetry:span start/stop) ---

push(SpanCtx) ->
    erlang:put(?STACK, [SpanCtx | stack()]),
    ok.

with_popped(Fun) ->
    case stack() of
        [SpanCtx | Rest] ->
            erlang:put(?STACK, Rest),
            _ = Fun(SpanCtx),
            ok;
        [] ->
            ok
    end.

end_exception() ->
    with_popped(fun(SpanCtx) ->
        _ = otel_span:set_status(SpanCtx, ?OTEL_STATUS_ERROR, ~"exception"),
        end_span(SpanCtx)
    end).

stack() ->
    case erlang:get(?STACK) of
        undefined -> [];
        Stack -> Stack
    end.

decision({next, _}) -> ~"next";
decision({fanout, _}) -> ~"fanout";
decision(done) -> ~"done";
decision(_) -> ~"unknown".

to_bin(undefined) -> ~"";
to_bin(A) when is_atom(A) -> atom_to_binary(A);
to_bin(B) when is_binary(B) -> B;
to_bin(I) when is_integer(I) -> integer_to_binary(I);
to_bin(Term) -> iolist_to_binary(io_lib:format("~p", [Term])).
