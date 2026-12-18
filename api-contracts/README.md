# API contracts

JSON Schemas of the IEMS REST API, checked by DCG's Maven plugin in the `dcg` and `dcg-demo`
profiles (BACKWARD). The event contracts are in `contracts/`, the runtime guard's in
`runtime-contracts/`. These are kept apart from `contracts/` on purpose: `./demo.sh run`, the
DCG CLI act and DCG's contract registry use every folder of `contracts/`.

| Folder | What | Checked |
|---|---|---|
| `iems.scholarship.request/` | The `POST /api/scholarships` request body, written by hand. `v1.json` is the approved version, `candidate.json` the proposed one. | `validate` phase, `-Pdcg` and `-Pdcg-demo` |
| `iems.scholarship.dto/` | The JSON Schema generated from `com.iems.model.dto.ScholarshipDto` (victools 4.38.0). `v1.json` was the first approved base; `v2.json` (checked now) adds the `required` rules. Each `-Pdcg` build generates it again from the compiled class and checks it, so a rename made only in Java fails the build too. | `process-classes` phase, `-Pdcg` |

`ScholarshipDto` is both the request and the response body of the scholarship endpoints, so the
generated schema also covers response-only fields (`id`, `status`, `studentName`, ...). That is
intended: a client reads those fields, and removing or renaming one breaks that client just as
surely as a request field.

## Every API class has an approved schema

Each class that crosses the REST API (a `@RequestBody` or what a controller returns) has an
approved JSON Schema, generated from the Java class by victools 4.38.0 (Jackson module, Jakarta
validation module with `NOT_NULLABLE_FIELD_IS_REQUIRED` and `INCLUDE_PATTERN_EXPRESSIONS`, so
`@NotNull`/`@NotBlank` become `required`):

| Folder | Class | Used by |
|---|---|---|
| `iems.scholarship.dto/` | `ScholarshipDto` | `/api/scholarships` request + response |
| `iems.dto.StudentDto/` | `StudentDto` | `/api/students` request + response |
| `iems.dto.SchoolDto/` | `SchoolDto` | `/api/schools` request + response |
| `iems.dto.SchoolResponseDTO/` | `SchoolResponseDTO` | `/api/schools/city|state|district|search|code` responses |
| `iems.dto.AccessibilityReportDto/` | `AccessibilityReportDto` | `/api/accessibility` request + response |
| `iems.dto.AuthRequest/` | `AuthRequest` | `POST /api/auth/login` request |
| `iems.dto.AuthResponse/` | `AuthResponse` | `/api/auth/login`, `/refresh-token` responses |
| `iems.dto.RegisterRequest/` | `RegisterRequest` | `POST /api/auth/register` request |
| `iems.dto.UserDto/` | `UserDto` | `POST /api/auth/register` response (and inside `AuthResponse`) |
| `iems.dto.NotificationDto/` | `NotificationDto` (record) | `/api/notifications` responses |

Not schema contracts: the generic envelope `ApiResponse<T>` (its `data` is the DTO above),
Spring's `Page<T>`, `Map<String, Object>` statistics, scalars, and the DCG webhook's raw
`JsonNode`. `PageResponse` and `SchoolRequestDTO` are not used by any controller.
`src/test/java/com/iems/contracts/ApiContractCoverageTest.java` fails the build when a class
crosses the API without an approved schema (for example a new DTO, or an entity returned
directly).

Each `-Pdcg` build generates the ten schemas again from the compiled classes
(`target/generated-contracts/<Class>.json`) and checks each against its approved version
(`process-classes` phase, one `check-compat` execution per class in the `dcg` profile of `pom.xml`;
ScholarshipDto against `iems.scholarship.dto/v2.json`). On a pull request CI reads the approved
versions from the target branch (`-Ddcg.baseline.dir`, a `git archive` of `origin/main`), not from
the PR branch.

## Approved versions are immutable

`<folder>/v<N>.json` is an approved version. Once it is on `main` it is never modified, renamed or
deleted: the CI job "Approved schemas are immutable"
(`scripts/ci/check-approved-schemas-immutable.sh`) fails such a PR. An approved change to a
contract is a **new** file `v<N+1>.json`, and everything in `api-contracts/`, `contracts/`,
`runtime-contracts/`, `pom.xml` and `.github/` needs the owner's review (`.github/CODEOWNERS`).
`candidate.json` (a proposed version) and `metadata.yaml` may change.

`iems.scholarship.dto/v2.json` only adds `required: [amountRequested, scholarshipName, studentId]`
to v1: the `@NotBlank`/`@NotNull` rules that `@Valid` already enforced on `POST`/`PUT
/api/scholarships` (a request without them was already rejected with HTTP 400). v1 was generated
without the validation option, so it did not record them. v2 is not an API change.

## Adding or changing an approved schema

    mvn -Pdcg -DskipTests process-classes
    cp target/generated-contracts/<Class>.json api-contracts/<folder>/v<N+1>.json

Open a PR with only the new schema file; the owner approves it. The check that uses it
(`pom.xml`, dcg profile) moves to the new version in a later PR, because CI reads approved
schemas from `main`, not from the PR branch.
