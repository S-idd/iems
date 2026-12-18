# =============================
# DCG artifacts
# =============================
# IEMS depends on com.ideas.contracts:contract-validation-spring-boot-starter, which is
# not published to a remote Maven repository yet. Pass the locally installed DCG
# artifacts (after `mvn install` in data-contract-governance) as a named build context:
#
#   docker build --build-context dcg-m2=$HOME/.m2/repository/com/ideas -t iems:day01 .
#
# The image is built WITH DCG (mvn package -Pdcg): the starter's runtime guard is in the jar and
# contract-maven-plugin checks contracts/ and api-contracts/ during the build. Install both
# contract-validation-spring-boot-starter and contract-maven-plugin into that repository.
# Without it this stage is empty and dependency resolution fails.
FROM scratch AS dcg-m2

# =============================
# Build stage
# =============================
FROM maven:3.9.9-eclipse-temurin-21 AS build

# Maven repository inside the image layers (no cache mount), so buildx caches it, including
# in the GitHub Actions cache (cache-to: type=gha,mode=max).
ENV MAVEN_REPO=/opt/maven-repo

COPY --from=dcg-m2 / ${MAVEN_REPO}/com/ideas/

WORKDIR /app

# Step 1: resolve every dependency and plugin from pom.xml alone (same pattern as DCG's
# Dockerfiles). This runs the same `package` as step 2 against two throwaway classes (one main,
# one test), so the compiler loads its annotation processors (Lombok, MapStruct) and the
# Spring Boot repackage goal runs for real. dependency:go-offline is not enough: it ignores
# dependencyManagement for transitive versions and does not resolve annotationProcessorPaths.
# Transient Maven Central failures (HTTP 429) are retried 3 times with 15 s / 45 s back-off.
# This layer is reused until pom.xml or the DCG artifacts change, so step 2 downloads nothing.
# MAVEN_MIRROR_URL: where `central` resolves from. Default: Google's Maven Central mirror, which
# does not rate-limit shared CI runners the way repo.maven.apache.org does (HTTP 429). Build with
# --build-arg MAVEN_MIRROR_URL= to resolve from Maven Central directly. Same as DCG's Dockerfiles.
ARG MAVEN_MIRROR_URL=https://maven-central.storage-download.googleapis.com/maven2/
COPY scripts/ci/write-maven-settings.sh /usr/local/bin/write-maven-settings.sh
ENV MAVEN_SETTINGS=/opt/maven-settings.xml
COPY pom.xml .
# The dcg profile's contract checks run in step 1 as well (the plugin must resolve), so they need
# the contracts. Step 1 has no real classes: the DTO schema is generated from the throwaway class
# and the DTO check compares the committed base with itself. Step 2 runs every check for real.
COPY contracts ./contracts
COPY api-contracts ./api-contracts
RUN set -eux; \
    sh /usr/local/bin/write-maven-settings.sh "$MAVEN_MIRROR_URL" "$MAVEN_SETTINGS"; \
    mkdir -p src/main/java/dcgresolve src/test/java/dcgresolve; \
    printf 'package dcgresolve;\npublic class Resolve { public static void main(String[] a) {} }\n' \
      > src/main/java/dcgresolve/Resolve.java; \
    printf 'package dcgresolve;\nclass ResolveTest {}\n' > src/test/java/dcgresolve/ResolveTest.java; \
    for attempt in 1 2 3; do \
      mvn \
        --batch-mode \
        --settings "$MAVEN_SETTINGS" \
        -Dmaven.repo.local="$MAVEN_REPO" \
        -Dmaven.wagon.http.retryHandler.count=5 \
        -Dmaven.wagon.http.retryHandler.requestSentEnabled=true \
        -Daether.connector.http.retryHandler.count=5 \
        -DskipTests \
        -Pdcg \
        -Ddcg.dto.class=dcgresolve.Resolve \
        -Ddcg.dto.candidate=/app/api-contracts/iems.scholarship.dto/v1.json \
        package \
        && break; \
      if [ "$attempt" -eq 3 ]; then \
        echo "Maven dependency resolution failed after ${attempt} attempts"; \
        exit 1; \
      fi; \
      if [ "$attempt" -eq 1 ]; then wait_seconds=15; else wait_seconds=45; fi; \
      echo "Retrying Maven dependency resolution (attempt $((attempt + 1)) of 3) in ${wait_seconds}s after transient failure..."; \
      sleep "$wait_seconds"; \
    done; \
    rm -rf src target

# Step 2: copy the sources and package offline, with DCG (-Pdcg).
COPY src ./src
RUN mvn --batch-mode --offline --settings "$MAVEN_SETTINGS" -Dmaven.repo.local="$MAVEN_REPO" -DskipTests -Pdcg package

# =============================
# Runtime stage
# =============================
FROM eclipse-temurin:21-jre-jammy

# Install tools used for debugging and the HEALTHCHECK (curl)
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl wget netcat-openbsd \
    && rm -rf /var/lib/apt/lists/*

# Create app user
RUN groupadd -r iems && useradd -r -g iems iems

WORKDIR /app

# Copy built jar
COPY --from=build /app/target/*.jar app.jar

# Prepare log folder
RUN mkdir -p /app/logs && chown -R iems:iems /app

USER iems

# Expose ports
EXPOSE 8080 5005

# Health check
HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD curl -f http://localhost:8080/actuator/health || exit 1

# JVM options for containerized environment
ENV JAVA_OPTS="-Xmx512m -Xms256m -XX:+UseContainerSupport -XX:MaxRAMPercentage=80.0"

# Run the application
ENTRYPOINT ["sh", "-c", "java $JAVA_OPTS -jar app.jar"]
