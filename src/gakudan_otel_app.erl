-module(gakudan_otel_app).
-moduledoc false.

-behaviour(application).

-export([start/2, stop/1]).

start(_Type, _Args) ->
    {ok, Sup} = gakudan_otel_sup:start_link(),
    case application:get_env(gakudan_otel, auto_setup, true) of
        true -> ok = gakudan_otel:setup();
        false -> ok
    end,
    {ok, Sup}.

stop(_State) ->
    _ = gakudan_otel:teardown(),
    ok.
