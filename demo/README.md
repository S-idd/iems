# Demo stack: IEMS + DCG + AI model

**Start here:** [`./demo.sh`](../demo.sh) at the repo root wraps everything below
(`./demo.sh up`, `./demo.sh check`, ...). See [Demo in 3 commands](../README.md#demo-in-3-commands).
The rest of this page is what it does under the hood.

`demo/compose.yaml` runs three services on one machine (macOS ARM64 or Linux/WSL2 amd64):

| Service | Image (override) | Host port | Role |
|---|---|---|---|
| `iems` | `ghcr.io/s-idd/iems:main` (`IEMS_IMAGE`) | 127.0.0.1:8080 | IEMS, profile `db-demo,db-sqlite`, SQLite on the `iems_data` volume |
| `dcg` | `ghcr.io/s-idd/dcg-contract-service:main` (`DCG_IMAGE`) | 127.0.0.1:8090 | DCG contract-service, authoritative PASS/FAIL, SQLite on `dcg_data` |
| `dcgaimodel` | `ghcr.io/s-idd/dcgaimodel:main` (`DCGAIMODEL_IMAGE`) | none | Advisory shadow inference, internal network only |
| `demo-init` | same as `iems` | none | One-shot: fixes volume ownership and adds IEMS `contracts/` to DCG's contracts volume |

## Run

```bash
demo/init-env.sh                                  # once: demo/.env with random secrets (mode 600)
docker compose -f demo/compose.yaml up -d --wait
curl -fsS http://127.0.0.1:8080/actuator/health
curl -fsS http://127.0.0.1:8090/actuator/health
docker compose -f demo/compose.yaml down -v       # removes containers, networks and volumes
```

`./demo.sh` uses the digests pinned in `demo/images.env` (see "Updating the demo images" in the
top-level README); a plain `docker compose` as above uses the `:main` tags unless you export the
variables. All three images are public on GHCR. To try a local build of one of them instead, set its
variable, for example:

```bash
docker build -t dcgaimodel:local ../dcgaimodel    # path to your dcgaimodel checkout
export DCGAIMODEL_IMAGE=dcgaimodel:local
```

The dcgaimodel image has no curl; its healthcheck is the binary's own `dcgaimodel healthcheck`
(GET http://127.0.0.1:8080/health/ready). A local image needs that subcommand too.

## A compatibility check through the DCG API

DCG credentials are `DCG_APP_USERNAME` / `DCG_APP_PASSWORD` in `demo/.env`. Register the
compatible candidate as `v2`, then check it against `v1`:

```bash
set -a; . demo/.env; set +a
jq -n --slurpfile s scripts/dcg/fixtures/compatible.json '{version:"v2", schema:$s[0]}' |
  curl -fsS -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
    -X POST http://127.0.0.1:8090/contracts/iems.enrollment/versions --data @-
curl -fsS -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  -X POST http://127.0.0.1:8090/checks \
  --data '{"contractId":"iems.enrollment","baseVersion":"v1","candidateVersion":"v2","mode":"BACKWARD","commitSha":"demo","triggeredBy":"demo"}'
# then GET /checks/<runId>
docker compose -f demo/compose.yaml logs dcg | grep event=shadow_inference
```

`event=shadow_inference_prediction` with three `seed_predictions` means the model answered.
With the model stopped, the check still passes and DCG logs `event=shadow_inference_call_failed`
(`failure_stage=TIMEOUT` or `CONNECTION_REFUSED`): the model is advisory and fails open. When the model
answers with an error instead (`failure_stage=HTTP_ERROR`), the line also carries `error_code=...`,
which `./demo.sh status` shows next to `failure_stage`.

## Notes

- Secrets: `demo/.env` is git-ignored and never printed by `init-env.sh`. `docker compose config`
  and `docker inspect` do show them, so do not paste their output anywhere.
- Contract versions registered through the API live in the `dcg_contracts` volume, not in this
  repo. `down -v` resets them.
- No flow in `scripts/dcg/` needs Postgres, so the stack has no Postgres service.
- One stack per machine: every clone uses the compose project `iems-demo`, so a second clone (or
  a regenerated `demo/.env`) would reuse the first one's volumes, where IEMS keeps the admin
  password from its first start. `demo.sh` labels the `iems` and `dcg` containers, and writes into
  a new `iems_data` volume, a fingerprint of `demo/.env`'s credentials (truncated SHA-256, not a
  secret). `up`, `run` and `check` stop with exit code 8 when it differs from this clone's
  `demo/.env`; the fix is `./demo.sh reset --yes && ./demo.sh up`. They (and `status`) also warn
  when the containers were started from another directory. A volume made before this check has no
  fingerprint: `demo.sh` warns that it cannot verify it.
