# Security

## Reporting a vulnerability

Open a private security advisory on GitHub or email the maintainer.

## Dependency audit ignores

`gakudan_otel` runs `rebar3 audit` against the GitHub Advisory Database on
every CI run. No advisories are skipped: telemetry and opentelemetry_api
clear every advisory known for the locked versions.
