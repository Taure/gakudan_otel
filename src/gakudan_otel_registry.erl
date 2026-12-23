-module(gakudan_otel_registry).
-moduledoc """
Owns the ETS table that correlates gakudan run/turn identifiers to live
OpenTelemetry span contexts, so a child span event (which fires in a
different process than its parent) can find its parent's context.

Keys:
- `{RunId}` -> the run root span context
- `{RunId, Turn}` -> a turn span context

The table is public; handlers read and write it directly off the hot
path. This gen_server exists only to own the table.
""".

-behaviour(gen_server).

-include_lib("opentelemetry_api/include/opentelemetry.hrl").

-export([start_link/0, store/2, lookup/1, take/1, erase_run/1]).
-export([init/1, handle_call/3, handle_cast/2]).

-define(TAB, gakudan_otel_spans).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec store(term(), opentelemetry:span_ctx()) -> ok.
store(Key, SpanCtx) ->
    true = ets:insert(?TAB, {Key, SpanCtx}),
    ok.

-spec lookup(term()) -> {ok, opentelemetry:span_ctx()} | error.
lookup(Key) ->
    case ets:lookup(?TAB, Key) of
        [{_, #span_ctx{} = SpanCtx}] -> {ok, SpanCtx};
        [] -> error
    end.

-spec take(term()) -> {ok, opentelemetry:span_ctx()} | error.
take(Key) ->
    case ets:take(?TAB, Key) of
        [{_, #span_ctx{} = SpanCtx}] -> {ok, SpanCtx};
        [] -> error
    end.

-doc "Drop the root entry and every turn entry for a finished run.".
-spec erase_run(binary()) -> ok.
erase_run(RunId) ->
    true = ets:match_delete(?TAB, {{RunId, '_'}, '_'}),
    true = ets:delete(?TAB, {RunId}),
    ok.

init([]) ->
    _ = ets:new(?TAB, [
        named_table, public, set, {read_concurrency, true}, {write_concurrency, true}
    ]),
    {ok, #{}}.

handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.
