# DCG deterministic policy-pack demo

This isolated rehearsal runs the same enum addition through three packaged DCG
policy packs. `baseline` returns PASS with a warning, `strict` returns FAIL, and
`relaxed` returns PASS without a warning. The deterministic policy engine makes
every decision; AI is disabled.

From the IEMS repository:

```bash
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
export PATH="$JAVA_HOME/bin:$PATH"
export DCG_HOME="/absolute/path/to/extracted/dcg-package"
export DCG_AI_ENABLED=false
export POLICY_EVIDENCE="$PWD/.dcg/rehearsals/policy-pack-$(date +%Y%m%d-%H%M%S)"

python3 scripts/dcg/policy_pack_demo.py \
  --dcg-home "$DCG_HOME" \
  --evidence "$POLICY_EVIDENCE"
```

Expected terminal output:

```text
baseline: PASS (warning)
strict: FAIL (breaking)
relaxed: PASS (ignored)
```

Show the retained proof:

```bash
jq '{result, aiEnabled, change, scenarios, history, packageUnchanged}' \
  "$POLICY_EVIDENCE/results.json"
```

The runner creates only a new private `policy-pack-*` evidence directory. It
records three rows in its own SQLite history, verifies the selected package is
unchanged, and starts no service or Rust model. Nothing needs to be stopped.
The schemas are deliberately identical across all scenarios; only
`metadata.yaml` selects a different pack from the same `policy-packs.json`.
