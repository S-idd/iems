# Gradle build gate demo

This rehearsal runs the official DCG Gradle plugin twice. The compatible proposal makes the Gradle build pass. The breaking proposal makes the build fail while retaining a JSON evidence report. AI is disabled, evidence stays under `.dcg/rehearsals`, and the normal IEMS database is not used.

```bash
cd /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
export GRADLE_EVIDENCE="$PWD/.dcg/rehearsals/gradle-gate-$(date +%Y%m%d-%H%M%S)"
python3 scripts/dcg/gradle_gate_demo.py --evidence "$GRADLE_EVIDENCE"
jq '{result, integration, gradleVersion, aiEnabled, scenarios}' "$GRADLE_EVIDENCE/results.json"
```

Expected result: the runner exits `0`, prints a compatible `PASS`, and identifies the breaking Gradle failure as expected. Both reports remain private and disposable. Remove only this rehearsal with `rm -rf "$GRADLE_EVIDENCE"` after the presentation.
