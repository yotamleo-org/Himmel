# luna-vitals connectors — Google Health API (alpha)

Opt-in connector that pulls wearable vitals from the **Google Health API**
(`health.googleapis.com/v4`, the Fitbit-Web-API successor) into the luna-vitals
series pipeline (`50-Vitals/` → luna-correlate). **Inert until configured** — it
does nothing without `GOOGLE_HEALTH_*` set in `.env` and a cadence armed.

**Setup / config:** [`docs/luna/google-health-connector-setup.md`](../../../docs/luna/google-health-connector-setup.md).

## Layout

`google-health.ts` is the CLI (`pull`, `auth-url`, `auth-exchange`) and
`pull-cadence.sh` the scheduled-pull wrapper (it stops at the review artifact).
`map/table.ts` (`MAPPINGS`) is the source of truth for which API data type feeds
which series; `SCHEMA.md` records the verified payload shapes, the mapping and
the tiebreaks. The rest of the directory splits by job (`map/`, `auth/`,
`fetch/`), with PHI-free fixtures in `__fixtures__/`.

## Status
Alpha. Single-operator Testing-mode OAuth (refresh token ~7-day expiry → re-consent
reminder via exit 75). The 3 rollup-only types and `nutrition-log`/ECG/food are
scaffolded-or-excluded (see `SCHEMA.md`). Vitals are PHI — keep tokens in `.env`
only; the connector never prints secrets.
