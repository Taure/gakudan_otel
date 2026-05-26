# Changelog

All notable changes to gakudan_otel are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and gakudan_otel uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Initial release. A `:telemetry` handler that translates the gakudan span
  surface into an OpenTelemetry span tree:
  `gakudan.run` > `gakudan.turn` > `gakudan.llm.request` / `gakudan.tool.run`,
  with `gakudan.router.decide` under the run. Fanouts render as sibling turn
  spans.
- Cross-process span parenting via an ETS correlation table
  (`gakudan_otel_registry`) keyed by `{RunId}` and `{RunId, Turn}`, so spans
  emitted in turn-worker processes nest under the turn opened by the run state
  machine.
- Depends only on `opentelemetry_api`; span creation is a no-op until the host
  runs the `opentelemetry` SDK with an exporter.
