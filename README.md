# gakudan_otel

[![CI](https://github.com/Taure/gakudan_otel/actions/workflows/ci.yml/badge.svg)](https://github.com/Taure/gakudan_otel/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/Taure/gakudan_otel)](https://github.com/Taure/gakudan_otel/blob/main/LICENSE)
[![Erlang](https://img.shields.io/badge/erlang-29%2B-blue)](https://github.com/Taure/gakudan_otel/blob/main/.tool-versions)

OpenTelemetry span exporter for [`gakudan`](https://github.com/Taure/gakudan).

Translates the gakudan telemetry surface ([ADR 0001](https://github.com/Taure/gakudan/blob/main/docs/adr/0001-telemetry-events.md),
[ADR 0008](https://github.com/Taure/gakudan/blob/main/docs/adr/0008-opentelemetry-spans.md))
into a per-run OpenTelemetry span tree, so a single agent run shows up as one
trace in Jaeger, Tempo, Honeycomb, Grafana, or any OTLP backend.

## Span tree

```
gakudan.run
├── gakudan.router.decide
├── gakudan.turn
│   ├── gakudan.llm.request
│   └── gakudan.tool.run
└── gakudan.turn ...
```

A fanout (parallel round) appears as sibling `gakudan.turn` spans under the same
run, with overlapping intervals - parallelism is visible at a glance.

## Quickstart

`gakudan_otel` depends only on `opentelemetry_api`. To record and export spans,
the host runs the `opentelemetry` SDK and configures an exporter; without it,
span creation is a no-op (zero overhead, safe to leave attached).

```erlang
{ok, _} = application:ensure_all_started(opentelemetry),
{ok, _} = application:ensure_all_started(gakudan_otel).
```

Handlers attach automatically on start. Disable with
`{auto_setup, false}` and call `gakudan_otel:setup/0` yourself.

## Attributes

| Span | Attributes |
| --- | --- |
| `gakudan.run` | `gakudan.run_id`, `gakudan.router`, `gakudan.llm_backend`, `gakudan.max_turns` |
| `gakudan.turn` | `gakudan.agent_id`, `gakudan.turn` |
| `gakudan.llm.request` | `gakudan.backend`, `gakudan.model`, `gakudan.agent_id`, `gakudan.tokens_in`, `gakudan.tokens_out` |
| `gakudan.tool.run` | `gakudan.tool`, `gakudan.agent_id` |
| `gakudan.router.decide` | `gakudan.router`, `gakudan.decision` |

A failed turn, an llm/tool error outcome, or a crashed run sets the span status
to error.

## How it works

See [docs/architecture.md](docs/architecture.md). In short: run and turn spans
are held in an ETS table keyed by `{RunId}` and `{RunId, Turn}` so a child span
(which fires in a different process than its parent) can find its parent's
context; the leaf spans are matched start-to-stop with a per-process stack.
