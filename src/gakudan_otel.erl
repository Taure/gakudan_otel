-module(gakudan_otel).
-moduledoc """
OpenTelemetry span exporter for `gakudan`.

Translates the `gakudan` telemetry surface
(see [ADR 0001](https://github.com/Taure/gakudan/blob/main/docs/adr/0001-telemetry-events.md)
and [ADR 0008](https://github.com/Taure/gakudan/blob/main/docs/adr/0008-opentelemetry-spans.md))
into an OpenTelemetry span tree:

```
gakudan.run
├── gakudan.router.decide
├── gakudan.turn
│   ├── gakudan.llm.request
│   └── gakudan.tool.run
└── gakudan.turn ...
```

A fanout (parallel round) shows up as sibling `gakudan.turn` spans under
the same run with overlapping intervals.

This library depends only on `opentelemetry_api`. To actually record and
export spans, the host application must run the `opentelemetry` SDK and
configure an exporter; without it, span creation is a no-op.

Quickstart:

```erlang
{ok, _} = application:ensure_all_started(opentelemetry),
{ok, _} = application:ensure_all_started(gakudan_otel).
```

`gakudan_otel` attaches its telemetry handlers automatically on start
(disable with `{auto_setup, false}` and call `setup/0` yourself).
""".

-export([setup/0, teardown/0]).

-define(HANDLER_ID, gakudan_otel_handler).

-doc "Attach the telemetry handlers that build OTel spans. Idempotent.".
-spec setup() -> ok.
setup() ->
    gakudan_otel_handlers:attach(?HANDLER_ID).

-doc "Detach the telemetry handlers.".
-spec teardown() -> ok.
teardown() ->
    gakudan_otel_handlers:detach(?HANDLER_ID).
