-module(gakudan_otel_sup).
-moduledoc false.

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{strategy => one_for_one, intensity => 5, period => 10},
    Children = [
        #{
            id => gakudan_otel_registry,
            start => {gakudan_otel_registry, start_link, []},
            type => worker
        }
    ],
    {ok, {SupFlags, Children}}.
