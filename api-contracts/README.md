# API contracts

JSON Schemas of the IEMS REST API, checked by DCG's Maven plugin in the `dcg` and `dcg-demo`
profiles (BACKWARD). The event contracts are in `contracts/`, the runtime guard's in
`runtime-contracts/`. These are kept apart from `contracts/` on purpose: `./demo.sh run`, the
DCG CLI act and DCG's contract registry use every folder of `contracts/`.

| Folder | What | Checked |
|---|---|---|
| `iems.scholarship.request/` | The `POST /api/scholarships` request body, written by hand. `v1.json` is the approved version, `candidate.json` the proposed one. | `validate` phase, `-Pdcg` and `-Pdcg-demo` |
| `iems.scholarship.dto/` | `v1.json`: the JSON Schema generated from `com.iems.model.dto.ScholarshipDto` (victools 4.38.0), committed as the approved base. Each `-Pdcg` build generates it again from the compiled class and checks it against this base, so a rename made only in Java fails the build too. | `process-classes` phase, `-Pdcg` |

`ScholarshipDto` is both the request and the response body of the scholarship endpoints, so the
generated schema also covers response-only fields (`id`, `status`, `studentName`, ...). That is
intended: a client reads those fields, and removing or renaming one breaks that client just as
surely as a request field.

After an approved change to `ScholarshipDto`, refresh the base:

    mvn -Pdcg -DskipTests process-classes
    cp target/generated-contracts/ScholarshipDto.json api-contracts/iems.scholarship.dto/v1.json
