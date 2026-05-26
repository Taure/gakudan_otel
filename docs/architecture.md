# Architecture

`gakudan_otel` is a pure consumer of the `gakudan` telemetry surface. It adds
no dependency to gakudan core and holds no opinion about export - that is the
`opentelemetry` SDK's job.

## Process tree

```
gakudan_otel_sup
└── gakudan_otel_registry   (owns the ETS correlation table)
```

`gakudan_otel:setup/0` (called automatically on app start) attaches one
`telemetry` handler to the gakudan span events. `teardown/0` detaches it.

## Why a correlation table

The OpenTelemetry context that links a child span to its parent lives in the
process that opened the parent. gakudan runs turns in worker processes spawned
off the run state machine, so:

- the `gakudan.turn` span is opened in the state-machine process, but
- the `gakudan.llm.request` and `gakudan.tool.run` spans fire in the worker.

OTel context does not cross that boundary on its own. So run and turn span
contexts are stored in a public ETS table (`gakudan_otel_registry`):

- `{RunId}` -> run root span context
- `{RunId, Turn}` -> turn span context

A child span looks up its parent context by key and starts with an explicit
parent. `{RunId, Turn}` is the turn key (not `{RunId, AgentId}`) because a
fanout can run the same agent concurrently more than once; turn numbers are
unique within a run. This is why gakudan core stamps `turn` onto the
`llm.request` and `tool.run` span metadata.

## Matching start to stop

`run` and `turn` use `telemetry:execute/3` with explicit start and stop events;
they are matched by their ETS key. The leaf spans (`llm.request`, `tool.run`,
`router.decide`) come from `telemetry:span/3`, whose start and stop always fire
in the same process. They are matched with a per-process stack in the process
dictionary: push the span context on start, pop and end it on stop (or
exception). The stack also covers the (currently impossible) nested case for
free.

## Lifecycle and cleanup

On `[gakudan, run, stop]` the run span is ended and every entry for that run
(`{RunId}` and all `{RunId, _}` turn keys) is dropped from the table, so a
crashed turn that never emitted a stop cannot leak a row past the end of its
run.

## Non-goals

- No exporter, sampler, or batching. The host configures the `opentelemetry`
  SDK; without it, every span call is a no-op.
- No metrics. Aggregate counters and histograms are
  [`gakudan_metrics`](https://github.com/Taure/gakudan_metrics)'s job; this
  library is per-run traces only. They are parallel consumers of the same
  telemetry stream.
