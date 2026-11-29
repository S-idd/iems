# =============================
# DCG artifacts
# =============================
# IEMS depends on com.ideas.contracts:contract-validation-spring-boot-starter, which is
# not published to a remote Maven repository yet. Pass the locally installed DCG
# artifacts (after `mvn install` in data-contract-governance) as a named build context:
#
#   docker build --build-context dcg-m2=$HOME/.m2/repository/com/ideas -t iems:day01 .
#
# Without it this stage is empty and dependency resolution fails.
FROM scratch AS dcg-m2

# =============================
# Build stage
# =============================
FROM maven:3.9.9-eclipse-temurin-21 AS build

COPY --from=dcg-m2 / /root/.m2/repository/com/ideas/

WORKDIR /app

# Copy pom.xml and download dependencies first (caching)
COPY pom.xml .
RUN mvn dependency:go-offline -B

# Copy source code and build
COPY src ./src
RUN mvn clean package -DskipTests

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
